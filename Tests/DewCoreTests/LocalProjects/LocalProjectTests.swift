import Darwin
@testable import DewCore
import XCTest

/// "This page's project": which process and folder serve a local page, what Dew reads there (and doesn't, in folders
/// macOS guards), the command it offers, what it remembers, and the names it gives.
final class LocalProjectTests: XCTestCase {
  // MARK: Fakes

  struct Proc {
    var name: String
    var args: [String]
    var cwd: String?
    var parent: pid_t = 1
  }

  struct FakeTable: ListeningTable {
    var procs: [pid_t: Proc]
    var sockets: [PortListener]
    /// `lsof` timed out.
    var unreadable = false
    func listeners(port: Int) -> [PortListener]? { unreadable ? nil : sockets.filter { $0.port == port } }
    func allListeners() -> [PortListener] { sockets }
    func name(_ pid: pid_t) -> String? { procs[pid]?.name }
    func arguments(_ pid: pid_t) -> [String] { procs[pid]?.args ?? [] }
    func workingFolder(_ pid: pid_t) -> URL? { procs[pid]?.cwd.map { URL(fileURLWithPath: $0, isDirectory: true) } }
    func parent(_ pid: pid_t) -> pid_t? { procs[pid]?.parent }
    func startTime(_ pid: pid_t) -> UInt64? { procs[pid] == nil ? nil : UInt64(pid) * 1000 }
  }

  /// Files by path; every path asked about is recorded (the guarded-folder rule: nothing may be touched).
  final class FakeFiles: ProjectFiles, @unchecked Sendable {
    var files: [String: String]
    var dirs: Set<String>
    private(set) var touched: [String] = []
    /// Folders listed (the listing that makes macOS ask), and those macOS refuses (Don't Allow).
    private(set) var listed: [String] = []
    var refusing: Set<String> = []
    init(_ files: [String: String], dirs: Set<String> = []) { self.files = files; self.dirs = dirs }
    func contents(_ url: URL) -> Data? { touched.append(url.path); return files[url.path].map { Data($0.utf8) } }
    func exists(_ url: URL) -> Bool { touched.append(url.path); return files[url.path] != nil || dirs.contains(url.path) }
    func refused(_ folder: URL) -> Bool { listed.append(folder.path); return refusing.contains(folder.path) }
  }

  let code = "/Users/dev/code"

  // MARK: Who serves a port

  func testServingAnswers() {
    let site = "\(code)/storefront"
    let vite = ["node", "\(site)/node_modules/.bin/vite", "--port", "5173"]
    let bunDev = Proc(name: "bun", args: ["bun", "run", "dev"], cwd: site, parent: 50)
    struct Row { var label: String; var table: FakeTable; var port: Int; var expect: (ServingAnswer) -> Bool }
    let rows: [Row] = [
      Row(label: "vite under bun run dev",
          table: FakeTable(procs: [100: Proc(name: "node", args: vite, cwd: site, parent: 90), 90: bunDev, 50: Proc(name: "zsh", args: ["-zsh"], cwd: site)],
                           sockets: [PortListener(pid: 100, address: "*:5173")]),
          port: 5173, expect: {
            guard case .served(let s) = $0 else { return false }
            return s.pid == 100 && s.tool == "vite" && s.script == "bun run dev" && s.allInterfaces && s.folder.path == site
          }),
      Row(label: "a reloader's parent and child are one server",
          table: FakeTable(procs: [200: Proc(name: "Python", args: ["python3", "-m", "uvicorn", "app:app", "--reload"], cwd: site),
                                   201: Proc(name: "Python", args: ["python3", "-c", "spawn"], cwd: "/tmp", parent: 200)],
                           sockets: [PortListener(pid: 200, address: "127.0.0.1:8000"), PortListener(pid: 201, address: "127.0.0.1:8000")]),
          port: 8000, expect: {
            guard case .served(let s) = $0 else { return false }
            return s.pid == 200 && s.tool == "python3 -m uvicorn" && !s.allInterfaces
          }),
      Row(label: "unrelated processes",
          table: FakeTable(procs: [1: Proc(name: "node", args: [], cwd: "\(code)/a"), 2: Proc(name: "node", args: [], cwd: "\(code)/b")],
                           sockets: [PortListener(pid: 1, address: "127.0.0.1:3000"), PortListener(pid: 2, address: "[::1]:3000")]),
          port: 3000, expect: { $0 == .cantTell(.several) }),
      Row(label: "a proxy", table: FakeTable(procs: [3: Proc(name: "nginx", args: ["nginx"], cwd: "/")], sockets: [PortListener(pid: 3, address: "*:80")]),
          port: 80, expect: { $0 == .cantTell(.forwarded("nginx")) }),
      Row(label: "AirPlay on 5000",
          table: FakeTable(procs: [4: Proc(name: "ControlCenter", args: [], cwd: "/")], sockets: [PortListener(pid: 4, address: "*:5000")]),
          port: 5000, expect: { $0 == .cantTell(.airPlay) }),
      Row(label: "run from the home folder",
          table: FakeTable(procs: [5: Proc(name: "python3", args: ["python3", "-m", "http.server"], cwd: NSHomeDirectory())],
                           sockets: [PortListener(pid: 5, address: "*:8000")]),
          port: 8000, expect: { $0 == .cantTell(.noProjectFolder("python3 -m http.server")) }),
      Row(label: "a folder Dew can't see",
          table: FakeTable(procs: [6: Proc(name: "ruby", args: ["ruby"], cwd: nil)], sockets: [PortListener(pid: 6, address: "*:3000")]),
          port: 3000, expect: { $0 == .cantTell(.hiddenFolder("ruby")) }),
      Row(label: "nothing listening", table: FakeTable(procs: [:], sockets: []), port: 4321, expect: { $0 == .nothing }),
      Row(label: "a workspace root's script isn't the app folder's command",
          table: FakeTable(procs: [300: Proc(name: "node", args: vite, cwd: "\(site)/apps/web", parent: 290),
                                   290: Proc(name: "node", args: ["node", "/opt/pnpm/pnpm.cjs", "run", "dev"], cwd: site)],
                           sockets: [PortListener(pid: 300, address: "127.0.0.1:5173")]),
          port: 5173, expect: {
            guard case .served(let s) = $0 else { return false }
            return s.script == nil && s.ownCommand == "npx vite --port 5173"
          }),
    ]
    for row in rows {
      let answer = ServingProcesses.serving(port: row.port, table: row.table)
      XCTAssertTrue(row.expect(answer), "\(row.label): \(answer)")
    }
  }

  func testCommandsLeaveSecretsOut() {
    let runs: [([String], String?)] = [
      (["node", "/usr/local/lib/node_modules/npm/bin/npm-cli.js", "run", "dev"], "npm run dev"),
      (["pnpm", "dev"], "pnpm run dev"),
      (["yarn", "start", "--port", "3000"], "yarn run start --port 3000"),
      (["bun", "run", "dev", "--token", "abc123"], "bun run dev --token …"),
      (["npm", "start"], "npm start"),
      (["npm", "install"], nil),
      (["pnpm", "exec", "vite"], nil),
      (["bun", "./server.ts"], nil),
    ]
    for (args, expected) in runs { XCTAssertEqual(ServingProcesses.packageManagerRun(args), expected, "\(args)") }

    let folder = URL(fileURLWithPath: "\(code)/site")
    XCTAssertEqual(ServingProcesses.ownCommand(["/opt/homebrew/bin/python3", "-m", "http.server", "8000"], folder: folder),
                   "python3 -m http.server 8000")
    XCTAssertEqual(ServingProcesses.ownCommand(["/Library/Developer/CommandLineTools/Library/Frameworks/Python3.framework/Versions/3.9/Resources/Python.app/Contents/MacOS/Python",
                                                "-m", "http.server"], folder: folder), "python3 -m http.server", "macOS's own Python")
    XCTAssertEqual(ServingProcesses.toolName(["/Library/Developer/CommandLineTools/Library/Frameworks/Python3.framework/Versions/3.9/Resources/Python.app/Contents/MacOS/Python",
                                              "-m", "http.server"], fallback: "Python"), "python3 -m http.server")
    XCTAssertEqual(ServingProcesses.ownCommand(["node", "\(code)/site/node_modules/.bin/vite", "--port", "5173"], folder: folder),
                   "npx vite --port 5173")
    XCTAssertEqual(ServingProcesses.ownCommand(["ruby", "\(code)/site/bin/rails", "server", "--api-key=s3cret", "DATABASE_PASSWORD=x"], folder: folder),
                   "ruby ./bin/rails server --api-key=… DATABASE_PASSWORD=…")
    // Shown, copied and remembered: one line a shell reads back as it was, with secrets in values left out too.
    let lines: [([String], String)] = [
      (["python3", "-m", "http.server", "--directory", "my site"], "python3 -m http.server --directory 'my site'"),
      (["node", "server.js", "--database-url", "postgres://app:hunter2@db/x"], "node server.js --database-url postgres://…@db/x"),
      (["node", "server.js", "--upstream=https://user:pw@api.example.org/v1"], "node server.js --upstream=https://…@api.example.org/v1"),
      (["./serve", "-H", "Authorization: Bearer abc123"], "serve -H 'Authorization: …'"),
      (["./serve", "--header", "X-Upstream: Bearer abc123"], "serve --header 'X-Upstream: Bearer …'"),
      (["python3", "-m", "http.server", "8000\nrm -rf ~"], "python3 -m http.server '8000 rm -rf ~'"),
      (["./serve", "--name=it's"], "serve '--name=it'\\''s'"),
      (["node", "server.js", "--config", "\(NSHomeDirectory())/Library/Application Support/site/dev.json"],
       "node server.js --config ~/'Library/Application Support/site/dev.json'"),
    ]
    for (args, expected) in lines { XCTAssertEqual(ServingProcesses.ownCommand(args, folder: folder), expected, "\(args)") }
    XCTAssertEqual(ServingProcesses.packageManagerRun(["pnpm", "run", "dev", "--", "--host", "a b"]), "pnpm run dev -- --host 'a b'")

    // The script that started it wins; a Node tool run directly gives way to the project's dev script.
    let project = LocalProject(folder: folder, name: "site", devScript: "bun run dev")
    func server(script: String?, own: String?) -> ServingProcess {
      ServingProcess(pid: 1, startTime: 0, tool: "x", folder: folder, script: script, ownCommand: own, allInterfaces: false)
    }
    XCTAssertEqual(server(script: "pnpm run dev", own: "npx vite").command(project: project), "pnpm run dev")
    XCTAssertEqual(server(script: nil, own: "npx vite").command(project: project), "bun run dev")
    XCTAssertEqual(server(script: nil, own: "python3 -m http.server").command(project: project), "python3 -m http.server")
    XCTAssertEqual(server(script: nil, own: nil).command(project: nil), nil)
  }

  // MARK: The project's files

  func testReadsTheProject() {
    let root = "\(code)/shop"
    let app = "\(root)/apps/web"
    let files = FakeFiles([
      "\(app)/package.json": #"{"name": "storefront", "homepage": "https://shop.example.org", "scripts": {"dev": "vite", "build": "vite build"}}"#,
      "\(root)/bun.lock": "",
      "\(root)/.git/HEAD": "ref: refs/heads/cart-drawer\n",
      "\(root)/.git/config": "[core]\n\tbare = false\n[remote \"origin\"]\n\turl = https://dev:ghp_secret@github.com/northwind/storefront.git\n",
    ])
    let project = ProjectReader.read(URL(fileURLWithPath: app), files: files)
    XCTAssertEqual(project.name, "storefront")
    XCTAssertEqual(project.devScript, "bun run dev", "the workspace's lockfile, above the app")
    XCTAssertEqual(project.branch, "cart-drawer")
    XCTAssertEqual(project.root?.path, root)
    XCTAssertEqual(project.repository?.absoluteString, "https://github.com/northwind/storefront", "credentials never kept")
    XCTAssertEqual(project.homepage?.absoluteString, "https://shop.example.org")
    XCTAssertEqual(project.pullRequestsForBranch?.host(), "github.com")

    // A worktree: its own HEAD, the main checkout's config; a local homepage isn't a site.
    let tree = "\(code)/shop-wt"
    let worktree = FakeFiles([
      "\(tree)/package.json": #"{"homepage": "http://localhost:3000"}"#,
      "\(tree)/.git": "gitdir: \(root)/.git/worktrees/shop-wt\n",
      "\(root)/.git/worktrees/shop-wt/HEAD": "0123456789abcdef0123456789abcdef01234567\n",
      "\(root)/.git/worktrees/shop-wt/commondir": "../..\n",
      "\(root)/.git/config": "[remote \"origin\"]\n\turl = git@gitlab.com:team/shop.git\n",
    ])
    let other = ProjectReader.read(URL(fileURLWithPath: tree), files: worktree)
    XCTAssertEqual(other.name, "shop-wt", "no package name: the folder's")
    XCTAssertEqual(other.branch, "detached 0123456")
    XCTAssertEqual(other.repository?.absoluteString, "https://gitlab.com/team/shop")
    XCTAssertNil(other.homepage)
    XCTAssertNil(other.pullRequestsForBranch)
  }

  /// Privacy: a folder in Documents (or Desktop, Downloads, iCloud Drive) isn't touched until the person lets Dew read it,
  /// so macOS's "access files in your Documents folder" never comes up by itself. Git isn't run there either.
  /// A card's first read of a guarded folder ends when its address's look settles, whatever it found: only a folder read
  /// or refused opens its card again, and nothing is left to open a card later.
  func testAGuardedFirstReadEndsWhenItsLookSettles() {
    let folder = URL(fileURLWithPath: "\(NSHomeDirectory())/Documents/shop")
    let tab = UUID()
    func found(guarded: String?) -> LocalProjectState {
      .found(LocalProjectFound(project: LocalProject(folder: folder, name: "shop"), tool: "vite", command: nil,
                               allInterfaces: false, changed: nil, guardedPlace: guarded, manual: false))
    }
    var reads = GuardedFirstReads()
    reads.begin(folder: folder.path, tab: tab, address: "localhost:5173")
    XCTAssertNil(reads.settled(address: "localhost:3000", state: found(guarded: nil)), "another address")
    XCTAssertTrue(reads.isAsking(folder.path), "its read goes on")
    let reopen = reads.settled(address: "localhost:5173", state: found(guarded: nil))
    XCTAssertEqual(reopen?.tab, tab, "read: its card opens again")
    XCTAssertFalse(reads.isAsking(folder.path))

    // The server stopped during the prompt, the process table didn't answer, or a look that still found it unread: the
    // read is over, with no card to open.
    let remembered = RememberedProject(folder: folder.path, name: "shop", tool: "vite", command: nil, seen: Date())
    for state in [LocalProjectState.notRunning(remembered), nil, found(guarded: "Documents")] {
      reads.begin(folder: folder.path, tab: tab, address: "localhost:5173")
      XCTAssertNil(reads.settled(address: "localhost:5173", state: state), "\(String(describing: state))")
      XCTAssertFalse(reads.isAsking(folder.path), "\(String(describing: state)): over")
    }

    // One that never settles goes after a while.
    reads.begin(folder: folder.path, tab: tab, address: "localhost:5173", at: Date().addingTimeInterval(-GuardedFirstReads.expireAfter - 1))
    XCTAssertEqual(reads.expire(), [folder.path])
    XCTAssertFalse(reads.isAsking(folder.path))
  }

  func testGuardedFoldersAreNotTouchedUntilAllowed() {
    let home = NSHomeDirectory()
    XCTAssertEqual(GuardedFolders.place(of: URL(fileURLWithPath: "\(home)/Documents/site")), "Documents")
    XCTAssertEqual(GuardedFolders.place(of: URL(fileURLWithPath: "\(home)/Desktop")), "Desktop")
    XCTAssertEqual(GuardedFolders.place(of: URL(fileURLWithPath: "\(home)/Library/Mobile Documents/com~apple~CloudDocs/x")), "iCloud Drive")
    XCTAssertEqual(GuardedFolders.place(of: URL(fileURLWithPath: "/Volumes/Work/site")), "another disk")
    XCTAssertNil(GuardedFolders.place(of: URL(fileURLWithPath: "\(home)/code/site")))
    XCTAssertNil(GuardedFolders.place(of: URL(fileURLWithPath: "\(home)/DocumentsArchive/site")))

    let site = "\(home)/Documents/site"
    let table = FakeTable(procs: [7: Proc(name: "node", args: ["node", "\(site)/node_modules/.bin/vite"], cwd: site)],
                          sockets: [PortListener(pid: 7, address: "127.0.0.1:5173")])
    let files = FakeFiles(["\(site)/package.json": #"{"name": "storefront", "scripts": {"dev": "vite"}}"#,
                           "\(site)/.git/HEAD": "ref: refs/heads/main\n"])
    var gitRuns: [URL] = []
    let address = LocalAddress(host: "localhost", port: 5173)
    let before = LocalProjectLook.find(address, manual: nil, mayRead: [], table: table, files: files, changedCount: { gitRuns.append($0); return 2 })
    guard case .found(let found)? = before else { return XCTFail("\(String(describing: before))") }
    XCTAssertEqual(files.touched, [], "nothing in Documents read")
    XCTAssertEqual(files.listed, [], "not even listed: macOS doesn't ask on a page's load")
    XCTAssertEqual(gitRuns, [], "git not run there")
    XCTAssertEqual(found.guardedPlace, "Documents")
    XCTAssertEqual(found.project.name, "site", "the folder's name, from the process (no read)")
    XCTAssertEqual(found.command, "npx vite", "from the process only")
    XCTAssertFalse(found.project.filesRead)

    let after = LocalProjectLook.find(address, manual: nil, mayRead: [site], table: table, files: files, changedCount: { gitRuns.append($0); return 2 })
    guard case .found(let read)? = after else { return XCTFail("\(String(describing: after))") }
    XCTAssertEqual(read.project.name, "storefront")
    XCTAssertEqual(read.command, "npm run dev")
    XCTAssertNil(read.guardedPlace)
    XCTAssertNil(read.refusedPlace)
    XCTAssertEqual(read.changed, 2)
    XCTAssertEqual(files.listed, [site], "listed once it may be read: that's when macOS asks")

    // Don't Allow: the card works without the details, nothing more in the folder is read, and it says where to allow it.
    let refusing = FakeFiles(["\(site)/package.json": #"{"name": "storefront"}"#])
    refusing.refusing = [site]
    gitRuns = []
    let refusedLook = LocalProjectLook.find(address, manual: nil, mayRead: [site], table: table, files: refusing,
                                            changedCount: { gitRuns.append($0); return 2 })
    guard case .found(let refused)? = refusedLook else { return XCTFail("\(String(describing: refusedLook))") }
    XCTAssertEqual(refused.refusedPlace, "Documents")
    XCTAssertNil(refused.guardedPlace, "not asking again")
    XCTAssertEqual(refusing.touched, [], "nothing read after the refusal")
    XCTAssertEqual(gitRuns, [], "git not run there")
    XCTAssertEqual(refused.project.name, "site", "the folder's name, from the process")
    XCTAssertEqual(refused.command, "npx vite", "from the process only")
  }

  /// A worktree whose git folder is in Documents: not read until the person lets Dew read the project.
  func testAGuardedGitFolderIsNotReadWithoutTheClick() {
    let home = NSHomeDirectory()
    let tree = "\(home)/code/shop-wt"
    let gitDir = "\(home)/Documents/shop/.git/worktrees/shop-wt"
    let files = FakeFiles(["\(tree)/.git": "gitdir: \(gitDir)\n", "\(gitDir)/HEAD": "ref: refs/heads/main\n"])
    let project = ProjectReader.read(URL(fileURLWithPath: tree), files: files)
    XCTAssertNil(project.branch)
    XCTAssertFalse(files.touched.contains { $0.hasPrefix("\(home)/Documents") }, "\(files.touched)")
    XCTAssertEqual(ProjectReader.read(URL(fileURLWithPath: tree), files: files, allowGuarded: true).branch, "main")
  }

  /// Git runs only in a work tree Dew found; nothing listening with a project remembered is it not running; a `.test`
  /// name that resolves elsewhere isn't credited to what listens here.
  func testGitNothingListeningAndTestNames() {
    let site = "\(code)/plain"
    let table = FakeTable(procs: [9: Proc(name: "python3", args: ["python3", "-m", "http.server"], cwd: site)],
                          sockets: [PortListener(pid: 9, address: "*:80"), PortListener(pid: 9, address: "*:8000")])
    var gitRuns: [String] = []
    let files = FakeFiles(["\(site)/index.html": ""])
    _ = LocalProjectLook.find(LocalAddress(host: "localhost", port: 8000), manual: nil, mayRead: [], table: table, files: files,
                              changedCount: { gitRuns.append($0.path); return 1 })
    XCTAssertEqual(gitRuns, [], "no .git: no git")

    let remembered = RememberedProject(folder: site, name: "plain", tool: "python3 -m http.server", command: nil, seen: Date())
    XCTAssertEqual(LocalProjectLook.find(LocalAddress(host: "localhost", port: 9999), manual: nil, remembered: remembered, mayRead: [],
                                         table: table, files: files, changedCount: { _ in nil }), .notRunning(remembered))

    let elsewhere = LocalProjectLook.find(LocalAddress(host: "shop.test", port: 80), manual: nil, mayRead: [], table: table, files: files,
                                          resolvesHere: { _ in false }, changedCount: { _ in nil })
    XCTAssertEqual(elsewhere, .nothing)
    let here = LocalProjectLook.find(LocalAddress(host: "shop.test", port: 80), manual: nil, mayRead: [], table: table, files: files,
                                     resolvesHere: { _ in true }, changedCount: { _ in nil })
    guard case .found? = here else { return XCTFail("\(String(describing: here))") }

    // `lsof` timing out on a busy Mac isn't "nothing listening": no answer, so what's shown stays.
    var busy = table
    busy.unreadable = true
    XCTAssertNil(LocalProjectLook.find(LocalAddress(host: "localhost", port: 8000), manual: nil, remembered: remembered, mayRead: [],
                                       table: busy, files: files, changedCount: { _ in nil }))
    XCTAssertEqual(ServingProcesses.serving(port: 8000, table: busy), .unknown)
  }

  /// A look with no answer (`lsof` timed out on a busy Mac) is tried once more a moment later while it's still wanted, and
  /// never a third time: a page loaded while the Mac was busy still finds its project.
  @MainActor func testALookWithNoAnswerIsTriedOnceMore() async {
    let site = "\(code)/plain"
    let files = FakeFiles(["\(site)/index.html": ""])
    let address = LocalAddress(host: "localhost", port: 8000)
    final class Looks: @unchecked Sendable {
      private let lock = NSLock()
      private var n = 0
      var count: Int { lock.withLock { n } }
      func next() -> Int { lock.withLock { n += 1; return n } }
    }
    struct Row { var label: String; var unanswered: Int; var wanted: Bool; var looks: Int; var found: Bool; var noAnswer: [Int] }
    for row in [
      Row(label: "an answer", unanswered: 0, wanted: true, looks: 1, found: true, noAnswer: []),
      Row(label: "no answer once", unanswered: 1, wanted: true, looks: 2, found: true, noAnswer: [1]),
      Row(label: "no answer twice", unanswered: 2, wanted: true, looks: 2, found: false, noAnswer: [1, 2]),
      Row(label: "no answer, the page gone meanwhile", unanswered: 1, wanted: false, looks: 1, found: false, noAnswer: [1]),
    ] {
      let looks = Looks()
      let unanswered = row.unanswered
      let look: @Sendable () async -> LocalProjectState? = {
        var table = FakeTable(procs: [9: Proc(name: "python3", args: ["python3", "-m", "http.server"], cwd: site)],
                              sockets: [PortListener(pid: 9, address: "127.0.0.1:8000")])
        table.unreadable = looks.next() <= unanswered
        return LocalProjectLook.find(address, manual: nil, mayRead: [], table: table, files: files, changedCount: { _ in nil })
      }
      var waits: [Duration] = []
      var heard: [Int] = []
      let state = await LocalProjectLook.trying(look, wait: { waits.append($0) }, wanted: { row.wanted }, noAnswer: { heard.append($0) })
      XCTAssertEqual(looks.count, row.looks, "\(row.label): looks")
      XCTAssertEqual(heard, row.noAnswer, "\(row.label): looks with no answer")
      XCTAssertEqual(waits, row.unanswered > 0 ? [LocalProjectLook.againAfter] : [], "\(row.label): waits")
      if case .found? = state { XCTAssertTrue(row.found, row.label) } else { XCTAssertFalse(row.found, "\(row.label): \(String(describing: state))") }
    }
  }

  /// A folder linked by hand (Docker serves it) is the project, whatever listens.
  func testLinkedFolderWins() {
    let site = "\(code)/api"
    let table = FakeTable(procs: [8: Proc(name: "com.docker.backend", args: [], cwd: "/")], sockets: [PortListener(pid: 8, address: "*:3000")])
    let files = FakeFiles(["\(site)/package.json": #"{"name": "api"}"#])
    let address = LocalAddress(host: "localhost", port: 3000)
    XCTAssertEqual(LocalProjectLook.find(address, manual: nil, mayRead: [], table: table, files: files, changedCount: { _ in nil }),
                   .cantTell(.forwarded("com.docker.backend")))
    let linked = RememberedProject(folder: site, name: "api", tool: "the server", command: nil, manual: true, seen: Date())
    let state = LocalProjectLook.find(address, manual: linked, mayRead: [], table: table, files: files, changedCount: { _ in nil })
    guard case .found(let found)? = state else { return XCTFail("\(String(describing: state))") }
    XCTAssertTrue(found.manual)
    XCTAssertEqual(found.project.name, "api")
  }

  // MARK: Addresses, titles, memory

  func testLocalAddresses() {
    let rows: [(String, String?, String?)] = [
      ("http://localhost:5173/cart", "loopback:5173", "localhost:5173"),
      ("http://127.0.0.1:5173/", "loopback:5173", "127.0.0.1:5173"),
      ("http://[::1]:8000/", "loopback:8000", "[::1]:8000"),
      ("https://localhost/", "loopback:443", "localhost"),
      ("http://shop.localhost:1355/", "shop.localhost:1355", "shop.localhost:1355"),
      ("http://storefront.test/", "storefront.test:80", "storefront.test"),
      ("https://example.com:5173/", nil, nil),
      ("http://127.0.0.1.example.com/", nil, nil),
      ("file:///Users/dev/index.html", nil, nil),
      ("dew://newpage", nil, nil),
    ]
    for (url, key, label) in rows {
      let address = LocalAddress(URL(string: url))
      XCTAssertEqual(address?.key, key, url)
      XCTAssertEqual(address?.label, label, url)
    }
  }

  @MainActor
  func testDevTemplateTitlesReadAsTheProject() {
    for title in ["Vite + React + TS", "Vite + Vue", "React App", "Create Next App", "", "   ", "Directory listing for /",
                  "localhost:5173", "Document"] {
      XCTAssertTrue(DevServerTitles.isGeneric(title), title)
    }
    for title in ["Northwind Coffee", "Home", "Cart (2) · Northwind", "Vite docs"] {
      XCTAssertFalse(DevServerTitles.isGeneric(title), title)
    }

    let tab = BrowserTab(url: URL(string: "http://localhost:5173/")!, title: "Vite + React + TS")
    XCTAssertEqual(tab.drawnTitle, "Vite + React + TS", "no project known")
    tab.liveState.localProjectName = "storefront"
    XCTAssertEqual(tab.drawnTitle, "storefront")
    XCTAssertEqual(tab.drawnRowTitle, "storefront")
    // Privacy: the folder's name is only drawn. What AI features send (Tidy's pages, workspace naming, Dew Agent's "where
    // you are", Set Up's digest) reads the page's own title.
    XCTAssertEqual(tab.userFacingTitle, "Vite + React + TS")
    XCTAssertEqual(tab.titleForTabRow, "Vite + React + TS")
    tab.title = nil
    XCTAssertEqual(tab.drawnRowTitle, "storefront", "a page with no title (the refused page) keeps the project's name")
    XCTAssertEqual(tab.titleForTabRow, "localhost")
    tab.title = "Checkout · Northwind"
    XCTAssertEqual(tab.drawnTitle, "Checkout · Northwind", "a real title stays")
    tab.title = "React App"
    tab.overriddenTitle = "My shop"
    XCTAssertEqual(tab.drawnTitle, "My shop", "the person's own name wins")

    // Several template-titled pages of one project read apart by their path; the root is the name alone.
    let rows: [(url: String, drawn: String)] = [
      ("http://localhost:5173/", "storefront"),
      ("http://localhost:5173", "storefront"),
      ("http://localhost:5173/index.html", "storefront"),
      ("http://localhost:5173/admin", "storefront · /admin"),
      ("http://localhost:5173/admin/?tab=2#top", "storefront · /admin"),
      ("http://localhost:5173/settings/team/members/billing-history", "storefront · /settings/…/billing-history"),
      ("http://localhost:5173/a/averyveryverylongsegmentname", "storefront · /a/…/averyveryverylo…"),
      ("http://localhost:5173/caf%C3%A9", "storefront · /café"),
      ("http://localhost:5173/%E2%80%AEnimda", "storefront · /\u{FFFD}nimda"),   // a right-to-left override isn't drawn
      ("http://localhost:5173/a%0Ab", "storefront · /a\u{FFFD}b"),             // nor a newline
      ("http://localhost:5173/x%E2%81%A6y", "storefront · /x\u{FFFD}y"),        // nor a bidi isolate
    ]
    for row in rows {
      let page = BrowserTab(url: URL(string: row.url)!, title: "Vite + React + TS")
      page.liveState.localProjectName = "storefront"
      XCTAssertEqual(page.drawnTitle, row.drawn, row.url)
      XCTAssertEqual(page.titleForTabRow, "Vite + React + TS", "\(row.url): what AI features read stays the page's own")
    }
  }

  func testTheProjectButtonShowsStateNotName() {
    let folder = URL(fileURLWithPath: "/Users/dev/code/storefront")
    func found(branch: String?, changed: Int?) -> LocalProjectState {
      .found(LocalProjectFound(project: LocalProject(folder: folder, name: "storefront", branch: branch), tool: "vite",
                               command: "bun run dev", allInterfaces: false, changed: changed, guardedPlace: nil, manual: false))
    }
    let remembered = RememberedProject(folder: folder.path, name: "storefront", tool: "vite", command: nil, seen: Date())
    struct Row { var label: String; var state: LocalProjectState; var mark: LocalProjectButton.Mark?; var text: String?; var dot: Bool }
    let rows: [Row] = [
      Row(label: "a branch", state: found(branch: "cart-drawer", changed: 0), mark: .branch, text: "cart-drawer", dot: false),
      Row(label: "files changed", state: found(branch: "main", changed: 3), mark: .branch, text: "main", dot: true),
      Row(label: "a detached HEAD", state: found(branch: "detached 1a2b3c4", changed: nil), mark: .branch, text: "1a2b3c4", dot: false),
      Row(label: "no git: the mark alone", state: found(branch: nil, changed: nil), mark: .project, text: nil, dot: false),
      Row(label: "not running", state: .notRunning(remembered), mark: .project, text: "not running", dot: false),
      Row(label: "a container", state: .cantTell(.forwarded("Docker")), mark: .project, text: "Docker", dot: false),
      Row(label: "looking", state: .looking, mark: nil, text: nil, dot: false),
    ]
    for row in rows {
      let button = LocalProjectButton.make(row.state)
      XCTAssertEqual(button?.mark, row.mark, row.label)
      XCTAssertEqual(button?.text, row.text, row.label)
      XCTAssertEqual(button?.dot ?? false, row.dot, row.label)
      XCTAssertFalse(button?.text?.contains("storefront") ?? false, "\(row.label): the name isn't on the button")
      if row.mark != nil, case .cantTell = row.state {} else if row.mark != nil {
        XCTAssertTrue(button?.help.contains("storefront") == true, "\(row.label): the tooltip names it")
      }
    }
  }

  @MainActor
  func testPortMemory() throws {
    let suite = TestDefaults.name("LocalProjectTests.")
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { TestDefaults.clear(suite) }
    let memory = LocalPortMemory(defaults: defaults)
    let localhost = LocalAddress(host: "localhost", port: 5173)
    let seen = Date(timeIntervalSince1970: 1_000)
    memory.remember(RememberedProject(folder: "\(code)/site", name: "site", tool: "vite", command: "bun run dev", seen: seen), for: localhost)

    let reloaded = LocalPortMemory(defaults: defaults)
    XCTAssertEqual(reloaded.project(for: LocalAddress(host: "127.0.0.1", port: 5173))?.command, "bun run dev", "kept, and one key for loopback names")

    // A link made by hand isn't replaced by a look.
    let api = LocalAddress(host: "localhost", port: 3000)
    reloaded.remember(RememberedProject(folder: "\(code)/api", name: "api", tool: "the server", command: nil, manual: true, seen: seen), for: api)
    reloaded.remember(RememberedProject(folder: "/elsewhere", name: "other", tool: "node", command: nil, seen: seen), for: api)
    XCTAssertEqual(reloaded.project(for: api)?.name, "api")

    // The same project seen again an hour later writes nothing.
    reloaded.remember(RememberedProject(folder: "\(code)/site", name: "site", tool: "vite", command: "bun run dev",
                                        seen: seen.addingTimeInterval(3600)), for: localhost)
    XCTAssertEqual(reloaded.project(for: localhost)?.seen, seen)

    // Bounded: the oldest found by a look go first; a link made by hand stays.
    for port in 0..<(LocalPortMemory.limit + 5) {
      reloaded.remember(RememberedProject(folder: "/p\(port)", name: "p\(port)", tool: "x", command: nil,
                                          seen: Date(timeIntervalSince1970: 2_000 + Double(port))), for: LocalAddress(host: "localhost", port: 10_000 + port))
    }
    XCTAssertEqual(reloaded.projects.count, LocalPortMemory.limit)
    XCTAssertNil(reloaded.project(for: localhost), "the oldest dropped")
    XCTAssertEqual(reloaded.project(for: api)?.name, "api", "the link made by hand kept")
    // A guarded folder's first card lets Dew read it (macOS asks then); later cards don't ask again, whatever was answered.
    let documents = URL(fileURLWithPath: "\(NSHomeDirectory())/Documents/shop")
    XCTAssertTrue(reloaded.firstOpen(documents), "the first card reads it")
    XCTAssertFalse(reloaded.firstOpen(documents), "not again")
    XCTAssertTrue(LocalPortMemory(defaults: defaults).mayRead(documents), "kept on the Mac")
    for n in 0..<(LocalPortMemory.limit + 3) { reloaded.allowRead(URL(fileURLWithPath: "/Volumes/d/p\(n)")) }
    XCTAssertEqual(reloaded.readFolderList.count, LocalPortMemory.limit, "the folders let in are bounded too")

    reloaded.allowRead(URL(fileURLWithPath: "\(NSHomeDirectory())/Documents/site"))
    reloaded.clear()
    let cleared = LocalPortMemory(defaults: defaults)
    XCTAssertTrue(cleared.projects.isEmpty && cleared.readFolders.isEmpty, "the switch off forgets everything")
  }

  func testRefusedPageNamesTheRememberedProject() {
    let address = LocalAddress(host: "localhost", port: 5173)
    let plain = LocalProjectCopy.refused(address, remembered: nil)
    XCTAssertNil(plain.folder)
    XCTAssertNil(plain.command)
    let known = LocalProjectCopy.refused(address, remembered: RememberedProject(folder: "\(code)/storefront", name: "storefront",
                                                                               tool: "vite", command: "bun run dev", seen: Date()))
    XCTAssertTrue(known.title.hasPrefix("storefront"))
    XCTAssertEqual(known.command, "bun run dev")
    XCTAssertEqual(known.folder?.path, "\(code)/storefront")
  }

  func testLsofOutputAndPortProbe() throws {
    let parsed = SystemListeningTable.parse("p100\nf20\nn*:5173\nf21\nn[::1]:5173\np200\nf3\nn127.0.0.1:8000\n")
    XCTAssertEqual(parsed, [PortListener(pid: 100, address: "*:5173"), PortListener(pid: 100, address: "[::1]:5173"),
                            PortListener(pid: 200, address: "127.0.0.1:8000")])
    XCTAssertEqual(parsed.map(\.port), [5173, 5173, 8000])

    // A real loopback listener answers the probe; once closed, it doesn't.
    let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
    XCTAssertGreaterThanOrEqual(fd, 0)
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    address.sin_port = 0
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let bound = withUnsafeMutablePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer -> Int32 in
        guard Darwin.bind(fd, pointer, length) == 0, Darwin.listen(fd, 1) == 0 else { return -1 }
        return getsockname(fd, pointer, &length)
      }
    }
    XCTAssertEqual(bound, 0)
    let port = Int(UInt16(bigEndian: address.sin_port))
    XCTAssertTrue(PortProbe.isListening(port: port))
    close(fd)
    XCTAssertFalse(PortProbe.isListening(port: port))
  }
}
