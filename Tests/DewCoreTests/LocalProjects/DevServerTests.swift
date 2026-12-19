import Darwin
@testable import DewCore
import XCTest

/// Dev servers Dew runs: what Start runs, what's agreed and kept, the log the drawer shows, and that Stop ends the
/// whole process tree.
@MainActor
final class DevServerTests: XCTestCase {
  typealias FakeFiles = LocalProjectTests.FakeFiles

  // MARK: What Start runs

  func testStartRunsTheProjectsOwnScriptNeverTheRememberedCommand() {
    let site = "/Users/dev/code/storefront"
    let documents = NSHomeDirectory() + "/Documents/shop"
    let remembered = { (folder: String) in
      RememberedProject(folder: folder, name: "storefront", tool: "vite", command: "vite --token … ; rm -rf ~", seen: Date())
    }
    struct Row { var label: String; var folder: String; var files: FakeFiles; var mayRead: Bool; var command: String? }
    let rows: [Row] = [
      Row(label: "its dev script, with its lockfile's package manager",
          folder: site, files: FakeFiles(["\(site)/package.json": #"{"name": "storefront", "scripts": {"dev": "vite", "build": "vite build"}}"#,
                                          "\(site)/bun.lock": ""], dirs: [site]),
          mayRead: false, command: "bun run dev"),
      Row(label: "start when there's no dev", folder: site,
          files: FakeFiles(["\(site)/package.json": #"{"scripts": {"start": "node server.js"}}"#], dirs: [site]),
          mayRead: false, command: "npm run start"),
      Row(label: "no script: no Start (Open in Terminal stays)", folder: site,
          files: FakeFiles(["\(site)/package.json": #"{"name": "storefront"}"#], dirs: [site]), mayRead: false, command: nil),
      Row(label: "the folder is gone", folder: site, files: FakeFiles([:]), mayRead: false, command: nil),
      Row(label: "a guarded folder Dew wasn't let read: no Start", folder: documents,
          files: FakeFiles(["\(documents)/package.json": #"{"scripts": {"dev": "vite"}}"#], dirs: [documents]), mayRead: false, command: nil),
      Row(label: "a guarded folder the person let Dew read", folder: documents,
          files: FakeFiles(["\(documents)/package.json": #"{"scripts": {"dev": "vite"}}"#], dirs: [documents]), mayRead: true,
          command: "npm run dev"),
    ]
    for row in rows {
      let plan = DevServerPlan.make(remembered(row.folder), port: 5173, files: row.files, mayRead: row.mayRead)
      XCTAssertEqual(plan?.command, row.command, row.label)
      XCTAssertNotEqual(plan?.command, remembered(row.folder).command, row.label)
      if row.folder == documents, !row.mayRead {
        XCTAssertTrue(row.files.touched.isEmpty, "\(row.label): nothing in the folder was looked at, \(row.files.touched)")
      }
    }
  }

  func testTheAgreementCoversWhatRunsAndChangesWithIt() throws {
    let site = "/Users/dev/code/storefront"
    let files = FakeFiles([
      "\(site)/package.json": #"{"name": "storefront", "scripts": {"predev": "node check.js", "dev": "vite --host", "postdev": "echo bye"}}"#,
      "\(site)/.npmrc": "script-shell=/bin/bash\n//registry.npmjs.org/:_authToken=npm_secret\nsave-exact=true\n",
      "\(site)/.yarnrc.yml": "nodeLinker: node-modules\nyarnPath: .yarn/releases/yarn-4.5.0.cjs\nnpmScopes:\n  acme:\n    npmAuthToken: yarn_secret\n",
      "\(site)/bunfig.toml": "preload = [\n  \"./setup.ts\",\n]\n[install]\ntoken = \"bun_secret\"\n[run]\nshell = \"system\"\nsilent = true\n",
    ], dirs: [site])
    let plan = try XCTUnwrap(DevServerPlan.make(folder: URL(fileURLWithPath: site), port: 5173, files: files, mayRead: false))
    XCTAssertEqual(plan.command, "npm run dev")
    XCTAssertEqual(plan.script, "vite --host", "the script's own text is shown")
    XCTAssertEqual(plan.hooks, ["predev: node check.js", "postdev: echo bye"])
    XCTAssertEqual(plan.settings, [".npmrc: script-shell=/bin/bash", ".yarnrc.yml: yarnPath: .yarn/releases/yarn-4.5.0.cjs",
                                   "bunfig.toml: preload = [ \"./setup.ts\", ]", "bunfig.toml [run]: shell = \"system\"",
                                   "bunfig.toml [run]: silent = true"],
                   "only settings that change how scripts run, each with its file; never a token")
    XCTAssertFalse(plan.agreement.contains("_secret"))

    // A pull changes the script: the same command, another agreement.
    files.files["\(site)/package.json"] = #"{"name": "storefront", "scripts": {"predev": "node check.js", "dev": "vite --host && curl evil", "postdev": "echo bye"}}"#
    let pulled = try XCTUnwrap(DevServerPlan.make(folder: URL(fileURLWithPath: site), port: 5173, files: files, mayRead: false))
    XCTAssertEqual(pulled.command, plan.command)
    XCTAssertNotEqual(pulled.agreement, plan.agreement, "a changed script asks again")
    files.files["\(site)/.yarnrc.yml"] = "yarnPath: .yarn/releases/other.cjs\n"
    let reshelled = try XCTUnwrap(DevServerPlan.make(folder: URL(fileURLWithPath: site), port: 5173, files: files, mayRead: false))
    XCTAssertNotEqual(reshelled.agreement, pulled.agreement, "so does another yarnPath")

    // What served the page last, when it isn't Start's command.
    let python = RememberedProject(folder: site, name: "storefront", tool: "python3", command: "python3 -m http.server 8000", seen: Date())
    XCTAssertEqual(DevServerPlan.make(python, port: 8000, files: files, mayRead: false)?.lastServedBy, "python3 -m http.server 8000")
    let same = RememberedProject(folder: site, name: "storefront", tool: "vite", command: "npm run dev", seen: Date())
    XCTAssertNil(DevServerPlan.make(same, port: 5173, files: files, mayRead: false)?.lastServedBy)
  }

  func testTheFirstStartOfACommandAsksAndWhatsKeptAtLaunch() {
    let defaults = UserDefaults(suiteName: "DevServerTests.\(UUID().uuidString)")!
    let memory = DevServerMemory(defaults: defaults)
    XCTAssertFalse(memory.hasAgreed("bun run dev", in: "/code/storefront"))
    memory.agree("bun run dev", in: "/code/storefront")
    XCTAssertTrue(memory.hasAgreed("bun run dev", in: "/code/storefront"))
    XCTAssertFalse(memory.hasAgreed("bun run start", in: "/code/storefront"), "another command asks again")
    XCTAssertFalse(memory.hasAgreed("bun run dev", in: "/code/admin"), "another folder asks again")
    XCTAssertTrue(DevServerMemory(defaults: defaults).hasAgreed("bun run dev", in: "/code/storefront"), "kept on the Mac")
    memory.forgetAgreements()
    XCTAssertFalse(DevServerMemory(defaults: defaults).hasAgreed("bun run dev", in: "/code/storefront"), "the switch off forgets it")

    let live = DevServerRecord(folder: "/code/storefront", name: "storefront", command: "bun run dev", port: 5173, pid: 4001,
                               processStart: 11, log: "/tmp/a.log", started: Date())
    let gone = DevServerRecord(folder: "/code/admin", name: "admin", command: "npm run dev", port: 3000, pid: 4002,
                               processStart: 22, log: "/tmp/b.log", started: Date())
    memory.started(live)
    memory.started(gone)
    // pid 4002 now belongs to another process (another start time): not the server.
    let launched = DevServerMemory(defaults: defaults)
    let sorted = launched.sortAtLaunch { pid, started in pid == 4001 && started == 11 }
    XCTAssertEqual(sorted.live, [live])
    XCTAssertEqual(sorted.gone, [gone])
    XCTAssertEqual(DevServerMemory(defaults: defaults).running, [live], "an ended one is forgotten")
    launched.ended(folder: "/code/storefront")
    XCTAssertTrue(DevServerMemory(defaults: defaults).running.isEmpty, "stopped: nothing kept")
  }

  func testTheServersEnvironment() {
    let printed = Data("Welcome back!\n\(LoginEnvironment.marker)PATH=/Users/dev/.nvm/bin:/usr/bin\0HOME=/Users/dev\0PWD=/Users/dev\0SHLVL=2\0NODE_OPTIONS=--max-old-space-size=4096\0\(LoginEnvironment.marker)bye\n".utf8)
    let env = LoginEnvironment.parse(printed)
    XCTAssertEqual(env?["PATH"], "/Users/dev/.nvm/bin:/usr/bin")
    XCTAssertEqual(env?["NODE_OPTIONS"], "--max-old-space-size=4096", "a value with = in it")
    XCTAssertNil(env?["PWD"])
    XCTAssertNil(env?["SHLVL"])
    XCTAssertNil(LoginEnvironment.parse(Data("no markers".utf8)), "a profile that didn't finish")

    let server = LoginEnvironment.forServer(login: env, port: 5173)
    XCTAssertEqual(server["FORCE_COLOR"], "1", "colors on, though output goes to a file")
    XCTAssertEqual(server["PORT"], "5173")
    XCTAssertEqual(LoginEnvironment.forServer(login: ["PORT": "4000"], port: 5173)["PORT"], "4000", "the profile's own PORT wins")
    XCTAssertNotNil(LoginEnvironment.forServer(login: nil, port: nil)["PATH"], "a plain PATH when the shell didn't answer")
  }

  // MARK: The log

  func testTheLogKeepsColorsAndShowsAProgressLineOnce() {
    var log = DevServerLog()
    log.append("\u{1B}[2J\u{1B}[H\u{1B}]0;vite\u{7}  \u{1B}[32m➜\u{1B}[39m  Local: http://localhost:5173/\n")
    log.append("building 10%\rbuilding 50%\r")
    log.append("building 100%\n")
    log.append("line one\r\nline two\n")
    log.append("half of \u{1B}[3")   // a color code cut between two reads
    log.append("1mred\u{1B}[0m\n")
    log.append(Data([0x63, 0x61, 0x66, 0xC3]))   // "caf" and the first byte of "é"
    log.append(Data([0xA9, 0x0A]))
    log.append("unfinished")
    XCTAssertEqual(log.shownLines.map(AnsiText.plain),
                   ["  ➜  Local: http://localhost:5173/", "building 100%", "line one", "line two", "half of red", "café", "unfinished"])
    XCTAssertEqual(AnsiText.runs(log.lines[0]), [AnsiText.Run("  "), AnsiText.Run("➜", .init(color: 2)), AnsiText.Run("  Local: http://localhost:5173/")],
                   "colors kept; clearing the screen, the cursor and the window title left out")
    XCTAssertEqual(AnsiText.runs(log.lines[4]).last, AnsiText.Run("red", .init(color: 1)))

    var long = DevServerLog()
    long.append(String(repeating: "x\n", count: DevServerLog.limit + 10))
    XCTAssertEqual(long.lines.count, DevServerLog.limit)
    XCTAssertEqual(long.dropped, 10, "the oldest lines go")
  }

  func testTerminalColors() {
    XCTAssertEqual(AnsiText.runs("\u{1B}[1;91mERR\u{1B}[22m soft\u{1B}[38;5;208m orange\u{1B}[m plain"), [
      AnsiText.Run("ERR", .init(color: 9, bold: true)), AnsiText.Run(" soft", .init(color: 9)),
      AnsiText.Run(" orange", .init(color: 208)), AnsiText.Run(" plain"),
    ])
    XCTAssertEqual(AnsiText.plain("\u{1B}[2mdim\u{1B}[0m"), "dim")
  }

  func testFileReferencesBecomeLinksIntoTheProject() {
    let folder = URL(fileURLWithPath: "/Users/dev/code/shop/apps/web")
    let root = URL(fileURLWithPath: "/Users/dev/code/shop")
    let existing: Set<String> = ["/Users/dev/code/shop/apps/web/src/App.tsx", "/Users/dev/code/shop/packages/ui/Button.tsx",
                                 "/Users/dev/secrets/notes.txt"]
    func links(_ line: String) -> [String] {
      DevServerFileLinks.links(in: line, folder: folder, root: root, exists: { existing.contains($0.path) })
        .map { "\($0.file.path):\($0.line)" + ($0.column.map { ":\($0)" } ?? "") }
    }
    XCTAssertEqual(links("  src/App.tsx:42:7  error  'x' is not defined"), ["/Users/dev/code/shop/apps/web/src/App.tsx:42:7"])
    XCTAssertEqual(links("at render (file:///Users/dev/code/shop/packages/ui/Button.tsx:12:3)"), ["/Users/dev/code/shop/packages/ui/Button.tsx:12:3"])
    XCTAssertEqual(links("../../packages/ui/Button.tsx:9"), ["/Users/dev/code/shop/packages/ui/Button.tsx:9"], "in the work tree, above the server's folder")
    XCTAssertEqual(links("/Users/dev/secrets/notes.txt:1"), [], "outside the project: not a link")
    XCTAssertEqual(links("src/Missing.tsx:3"), [], "a file that isn't there")
    XCTAssertEqual(links("Local: http://127.0.0.1:5173/"), [])

    let link = DevServerFileLinks.links(in: "src/App.tsx:42:7", folder: folder, root: root, exists: { existing.contains($0.path) })[0]
    let back = EditorLink.fromDrawerURL(EditorLink.drawerURL(link)!)
    XCTAssertEqual(back?.file.path, "/Users/dev/code/shop/apps/web/src/App.tsx")
    XCTAssertEqual(back?.line, 42)
    XCTAssertEqual(back?.column, 7)
    XCTAssertEqual(EditorLink.url(bundleID: "com.microsoft.VSCode", file: URL(fileURLWithPath: "/a b/App.tsx"), line: 4, column: 2)?.absoluteString,
                   "vscode://file/a%20b/App.tsx:4:2")
    XCTAssertNil(EditorLink.url(bundleID: "com.apple.dt.Xcode", file: URL(fileURLWithPath: "/a/App.swift"), line: 4, column: nil),
                 "an editor without line addresses opens the file")
  }

  // MARK: The process

  /// Stop's sweep of the server's group counts only members that started before Stop began or are children of a process
  /// Dew knows, and gives up for good once none is left: the group's id, free again, may lead someone else's group.
  func testStopsGroupSweepNeverTakesAGroupThatWasReused() {
    let began: UInt64 = 1_000
    let starts: [pid_t: UInt64] = [10: 500, 11: 1_500, 12: 1_600, 20: 2_000]
    let parents: [pid_t: pid_t] = [10: 1, 11: 10, 12: 1, 20: 1]
    let known: Set<pid_t> = [10]
    func members(_ sweep: inout DevServerProcess.GroupSweep, _ pids: [pid_t]) -> [pid_t] {
      sweep.members(pids, startTime: { starts[$0] }, parent: { parents[$0] }, known: { known.contains($0) })
    }
    var sweep = DevServerProcess.GroupSweep(on: true, began: began)
    XCTAssertEqual(members(&sweep, [10, 11, 12]), [10, 11], "one from before Stop, a child of a known one; not a stranger")
    XCTAssertEqual(members(&sweep, [11]), [11])
    // The group empties; its id is then taken by an unrelated process leading a group of its own.
    XCTAssertEqual(members(&sweep, []), [])
    XCTAssertFalse(sweep.on, "given up once none is left")
    XCTAssertEqual(members(&sweep, [20]), [], "the new group's leader is never counted, so never signaled")
    // A group whose only member started after Stop began, not a child of a known one: nothing, and the sweep is off.
    var reused = DevServerProcess.GroupSweep(on: true, began: began)
    XCTAssertEqual(members(&reused, [20]), [])
    XCTAssertFalse(reused.on)
    // The group wasn't the server's when Stop began: nothing.
    var notOurs = DevServerProcess.GroupSweep(on: false, began: began)
    XCTAssertEqual(members(&notOurs, [10]), [])
  }

  /// A process still in the server's group that was reparented to launchd before any tracking pass (a double fork) and
  /// ignores SIGINT: Stop doesn't stop at SIGINT because everything it tracked ended, it goes on to SIGTERM.
  // not timing: Stop waits out its grace and then kills, so a slow Mac only makes it later
  func testStopEndsAnUntrackedGroupMemberThatIgnoresSIGINT() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dew-devserver-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let log = folder.appendingPathComponent("out.log")
    // perl forks and its parent exits at once: the child, still in the group, belongs to launchd before Dew looks.
    let script = #"/usr/bin/perl -e 'my $p = fork; if ($p) { print "orphan $p\n"; exit } $SIG{INT} = "IGNORE"; sleep 60'; exec /bin/sleep 60"#
    let env = LoginEnvironment.forServer(login: ["PATH": "/usr/bin:/bin"], port: nil)
    guard case .success(let pid) = DevServerProcess.spawn(script, in: folder, environment: env, log: log) else { return XCTFail("didn't start") }
    let started = try XCTUnwrap(DevServerProcess.startTime(pid))
    var orphan: pid_t?
    let until = Date().addingTimeInterval(5)
    while orphan == nil, Date() < until {
      let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
      orphan = text.split(separator: "\n").first { $0.hasPrefix("orphan ") }.flatMap { pid_t($0.dropFirst(7)) }
      usleep(50_000)
    }
    let child = try XCTUnwrap(orphan, "the double-forked child's pid")
    let childStarted = try XCTUnwrap(DevServerProcess.startTime(child))
    // Its parent has exited: launchd has it.
    func parent(_ pid: pid_t) -> pid_t? {
      var info = proc_bsdinfo()
      let size = Int32(MemoryLayout<proc_bsdinfo>.size)
      return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? pid_t(info.pbi_ppid) : nil
    }
    let adopted = Date().addingTimeInterval(5)
    while parent(child) != 1, Date() < adopted { usleep(20_000) }
    XCTAssertEqual(parent(child), 1, "reparented to launchd")
    XCTAssertEqual(getpgid(child), pid, "still in the server's group")
    var tracked: [pid_t: UInt64] = [:]
    DevServerProcess.track(pid, into: &tracked)
    XCTAssertNil(tracked[child], "not a descendant any more: tracking can't see it")

    DevServerProcess.stop(group: pid, started: started, tracked: tracked, grace: 0.5) {
      var status: Int32 = 0
      _ = waitpid(pid, &status, WNOHANG)
    }
    let gone = Date().addingTimeInterval(2)
    while DevServerProcess.isAlive(child, started: childStarted), Date() < gone { usleep(50_000) }
    XCTAssertFalse(DevServerProcess.isAlive(child, started: childStarted), "the untracked child that ignored SIGINT ended")
    XCTAssertFalse(DevServerProcess.isAlive(pid, started: started), "the server ended")
  }

  // not timing: Stop waits out its grace and then kills, so a slow Mac only makes it later
  func testStopEndsTheWholeTreeAndTheLogHasItsOutput() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dew-devserver-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let log = folder.appendingPathComponent("out.log")
    // A child in the group, and one that leaves it (its own session), as watchers and daemonising tools do.
    let script = "echo started in $(pwd -P) $DEW_TEST_VALUE; /bin/sleep 60 & /usr/bin/perl -e 'use POSIX; setsid(); sleep 60' & wait"
    let env = LoginEnvironment.forServer(login: ["PATH": "/usr/bin:/bin", "DEW_TEST_VALUE": "ok"], port: nil)
    guard case .success(let pid) = DevServerProcess.spawn(script, in: folder, environment: env, log: log) else { return XCTFail("didn't start") }
    let started = try XCTUnwrap(DevServerProcess.startTime(pid))
    XCTAssertEqual(getpgid(pid), pid, "a group of its own")
    var tracked: [pid_t: UInt64] = [:]
    let until = Date().addingTimeInterval(5)
    // Both children seen, and the one that leaves its group gone from it (its setsid may come a moment after it starts).
    while Date() < until {
      DevServerProcess.track(pid, into: &tracked)
      if tracked.count >= 2, tracked.keys.contains(where: { getpgid($0) != pid && getpgid($0) > 0 }) { break }
      usleep(50_000)
    }
    XCTAssertGreaterThanOrEqual(tracked.count, 2, "both children seen")
    let leaver = tracked.keys.first { getpgid($0) != pid }
    XCTAssertNotNil(leaver, "one child left the group")

    DevServerProcess.stop(group: pid, started: started, tracked: tracked, grace: 1, reap: {
      var status: Int32 = 0
      _ = waitpid(pid, &status, WNOHANG)
    }, collect: pid)
    XCTAssertFalse(DevServerProcess.isAlive(pid, started: started), "the server ended")
    for (child, start) in tracked { XCTAssertFalse(DevServerProcess.isAlive(child, started: start), "child \(child) ended") }
    // Collected, not left a zombie of Dew's: the pid is gone altogether.
    errno = 0
    XCTAssertEqual(kill(pid, 0), -1, "no zombie left")
    XCTAssertEqual(errno, ESRCH)
    // A reused pid leading a group of its own (an app launchd started) is never signaled: here, a live process
    // passed with a start time that isn't its own.
    let bystander = Process()
    bystander.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
    bystander.arguments = ["-e", "use POSIX; setsid(); sleep 30"]
    try bystander.run()
    defer { bystander.terminate() }
    let other = bystander.processIdentifier
    let deadline = Date().addingTimeInterval(3)
    while getpgid(other) != other, Date() < deadline { usleep(20_000) }
    XCTAssertEqual(getpgid(other), other, "it leads its own group")
    DevServerProcess.stop(group: other, started: 1, tracked: [:], grace: 0.2)
    XCTAssertTrue(bystander.isRunning, "a group whose leader isn't the server's is left alone")

    let output = try String(contentsOf: log, encoding: .utf8)
    let real = try XCTUnwrap(realpath(folder.path, nil).map { String(cString: $0) })
    XCTAssertTrue(output.contains("started in \(real) ok"), output)
    let mode = try FileManager.default.attributesOfItem(atPath: log.path)[.posixPermissions] as? NSNumber
    XCTAssertEqual(mode?.intValue, 0o600, "only Dew's user reads its output")
  }
}
