#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

private final class StopTimes { var stopping: TimeInterval?; var returned: TimeInterval? }

/// Dev servers Dew runs, against a real `npm run dev`: a project folder made for
/// the test whose dev script is a small Node server that starts a child of its own (as watchers do). The refused page
/// offers Start; the first Start shows the command and asks; the page loads by itself; the log drawer shows the output;
/// Restart and Stop end the whole tree; a second Start doesn't ask; quitting stops servers, or keeps them for the next
/// launch to take back when Settings says so.
extension UISuites {
  func addDevServerTests(_ s: E2ESuite) {
    s.test("local projects: Dew starts a stopped project's own dev script from the refused page after showing the command, the page loads by itself with its log in the drawer, Restart and Stop end the whole process tree, and quitting stops it unless kept",
           timeout: 420, requires: [.shellDriver, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let wasOn = app.preferences.localProjects
      let keptBefore = app.preferences.localProjectsKeepServers
      app.setBoolPreference(.localProjects, true)
      app.setBoolPreference(.localProjectsKeepServers, false)
      let servers = app.localProjects.servers
      ctx.onCleanup {
        app.setBoolPreference(.localProjects, wasOn)
        app.setBoolPreference(.localProjectsKeepServers, keptBefore)
      }

      // The project: a dev script that serves a page titled as a Vite template, prints a file reference, and starts a
      // child that outlives nothing (Stop must end it).
      let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("dew-e2e-\(UUID().uuidString.prefix(6).lowercased())")
      let folder = base.appendingPathComponent("shopfront", isDirectory: true)
      try FileManager.default.createDirectory(at: folder.appendingPathComponent("src"), withIntermediateDirectories: true)
      ctx.onCleanup { try? FileManager.default.removeItem(at: base) }
      @MainActor func script(_ dev: String) throws {
        try #"{"name": "shopfront", "scripts": {"predev": "node -e 0", "dev": "\#(dev)"}}"#
          .write(to: folder.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
      }
      try script("node server.js")
      // A setting that changes how npm runs scripts (shown), and a token (never read out).
      try "node-options=--no-warnings\n//registry.npmjs.org/:_authToken=npm_secret123\n".write(to: folder.appendingPathComponent(".npmrc"), atomically: true, encoding: .utf8)
      // A chatty server, for what its output costs Dew: 200 lines every 10 ms for 3 s (some 60,000).
      try """
      let n = 0
      const t = setInterval(() => {
        let out = ''
        for (let i = 0; i < 200; i++) out += `\\x1b[32m${n++}\\x1b[39m compiled src/App.tsx:1:14 in ${i} ms\\n`
        process.stdout.write(out)
      }, 10)
      setTimeout(() => { clearInterval(t); console.log('chatty done'); setInterval(() => {}, 1000) }, 3000)
      """.write(to: folder.appendingPathComponent("chatty.js"), atomically: true, encoding: .utf8)
      try "export const App = () => null\n".write(to: folder.appendingPathComponent("src/App.tsx"), atomically: true, encoding: .utf8)
      try """
      const http = require('http')
      const { spawn } = require('child_process')
      const port = Number(process.env.PORT)
      const watcher = spawn(process.execPath, ['-e', 'setInterval(() => {}, 1000)'], { stdio: 'ignore' })
      http.createServer((q, r) => {
        r.setHeader('content-type', 'text/html')
        r.end('<!doctype html><title>Vite + React + TS</title><h1 style="font:600 32px -apple-system;margin:48px">Shopfront</h1>')
      }).listen(port, '127.0.0.1', () => {
        console.log('\\x1b[32m➜\\x1b[39m  Local: http://localhost:' + port + '/')
        console.log('watcher ' + watcher.pid + ' server ' + process.pid)
        console.log('src/App.tsx:1:14 \\x1b[33mwarning\\x1b[39m  App is never used')
      })
      """.write(to: folder.appendingPathComponent("server.js"), atomically: true, encoding: .utf8)
      let real = folder.resolvingSymlinksInPath()

      // The port's project is remembered (as a look at it running would have), and nothing listens.
      let port = try ctx.unwrap(Self.freePort(), "a free port")
      let url = try ctx.unwrap(URL(string: "http://localhost:\(port)/"), "url")
      let address = try ctx.unwrap(LocalAddress(url), "address")
      // Last served by something else (a clone looked at with python's server): Start says so.
      app.localProjects.memory.remember(RememberedProject(folder: real.path, name: "shopfront", tool: "python3",
                                                          command: "python3 -m http.server \(port)", seen: Date()), for: address)
      ctx.onCleanup { app.localProjects.memory.forget(address) }
      ctx.onCleanup {
        if servers.run(for: real) != nil { await servers.stop(real) }
      }

      let t = try await ctx.workspace(d, "Dev", tree: [("page", [])], urls: [url])
      let id = try ctx.unwrap(t["page"], "page")
      try await ctx.clickRow(d, w, id)
      let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "tab")
      try await ctx.waitUntil("the load is refused", timeout: 15) {
        tab.liveState.loadState.error?.code == ErrorPageContent.NetError.connectionRefused
      }
      /// A button on the refused page once the card has scaled in (its frame is read while it grows otherwise).
      @MainActor func settled(_ id: String, _ what: String) async throws -> NSRect {
        _ = try await ctx.visibleControl(id, in: w, what)
        var last = NSRect.zero
        try await ctx.waitUntil("\(what) settles", timeout: 5, poll: 0.15) {
          guard let now = E2EViewFrames.frame(id, in: w), now.width > 40 else { return false }
          defer { last = now }
          return now == last
        }
        return last
      }

      // Start on the refused page: the project's own script, never the remembered command.
      try await ctx.waitUntil("Dew reads the project's script", timeout: 10) { app.localProjects.startPlan(for: url) != nil }
      let plan = try ctx.unwrap(app.localProjects.startPlan(for: url), "plan")
      ctx.expect(plan.command == "npm run dev" && plan.folder.path == real.path && plan.port == port, "its dev script, in its folder, on its port",
                 "\(plan.command) in \(plan.folder.path) on \(plan.port ?? 0)")
      ctx.expect(plan.script == "node server.js" && plan.hooks == ["predev: node -e 0"] && plan.settings == [".npmrc: node-options=--no-warnings"],
                 "what it runs: the script's text, its hook and the .npmrc setting, not the token", "\(plan.script) \(plan.hooks) \(plan.settings)")
      ctx.expect(plan.lastServedBy == "python3 -m http.server \(port)", "what served it last", "\(plan.lastServedBy ?? "none")")
      let start = try await settled("content.errorPage.start", "Start")
      ctx.expect(E2EViewFrames.frame("content.errorPage.openTerminal", in: w) == nil, "Start in place of Open in Terminal")
      await ctx.sleep(0.6)
      ctx.capture(w, "dev-server-refused-start")

      // The first Start shows the command and asks.
      ctx.expect(!servers.memory.hasAgreed(plan.agreement, in: real.path), "not agreed yet")
      // It fades in.
      try await ctx.expectMotion(w, "pixel/local-projects/refused/agreement", of: "devServer.agreement", "the agreement's appearing", fade: .appears) {
        await E2EInput.click(at: NSPoint(x: start.midX, y: start.midY), in: w)
      }
      let runButton = try await settled("devServer.agreement.run", "Run")
      ctx.expect(servers.run(for: real) == nil, "nothing runs before the person agrees")
      ctx.expect(E2EViewFrames.frame("devServer.agreement.script", in: w) != nil, "the agreement shows the script's own text")
      ctx.expect(E2EViewFrames.frame("devServer.agreement.lastServedBy", in: w) != nil, "and that python served it last")
      await ctx.sleep(0.4)
      ctx.capture(w, "dev-server-agreement")
      await E2EInput.click(at: NSPoint(x: runButton.midX, y: runButton.midY), in: w)

      // It runs, the page loads by itself, and its output is in the drawer.
      try await ctx.waitUntil("Dew runs the server", timeout: 5) { servers.run(for: real)?.isRunning == true }
      try await ctx.waitUntil("the page loads by itself once the port answers", timeout: 30) {
        tab.liveState.loadState == .loaded(nil) && tab.title == "Vite + React + TS"
      }
      try await ctx.waitUntil("the project is found serving the page", timeout: 10) { app.localProjects.found(for: tab.url) != nil }
      ctx.expect(servers.memory.hasAgreed(plan.agreement, in: real.path), "agreed, for the next Start")
      try await ctx.waitUntil("the log has the server's output", timeout: 10) {
        servers.run(for: real)?.output.log.plainText.contains("src/App.tsx:1:14") == true
      }
      let log = try ctx.unwrap(servers.run(for: real)?.output.log, "log")
      ctx.expect(log.plainText.contains("$ npm run dev") && log.plainText.contains("Local: http://localhost:\(port)/"), "the command and its output",
                 log.plainText)
      ctx.expect(log.lines.contains { AnsiText.runs($0).contains { $0.style.colour == 2 } }, "its colours kept")
      let linked = log.lines.map(AnsiText.plain).first { $0.contains("App.tsx") } ?? ""
      ctx.expect(DevServerFileLinks.links(in: linked, folder: real, root: nil, exists: { FileManager.default.fileExists(atPath: $0.path) })
        .first?.file.path == real.appendingPathComponent("src/App.tsx").path, "src/App.tsx:1:14 links into the project", linked)
      _ = try await ctx.visibleControl("devServer.drawer", in: w, "log drawer")
      ctx.expect(E2EViewFrames.frame("topbar.localProject.running", in: w) != nil, "the project button shows it running")
      await ctx.sleep(0.8)
      ctx.capture(w, "dev-server-running-drawer")
      // The drawer's close names what it does while the server runs (its tooltip, a window of its own; a tooltip shows
      // only with Dew in front, so a background run takes no capture).
      if !E2EBackground.enabled { try? await ctx.env.ensureForeground(w) }
      let close = try await ctx.visibleControl("devServer.drawer.close", in: w, "the drawer's close")
      await E2EInput.hover(to: NSPoint(x: close.midX, y: close.midY), in: w)
      @MainActor func tip() -> NSWindow? {
        NSApp.windows.first { String(describing: type(of: $0)).hasSuffix("ToolTipWindow") && $0.isVisible && $0.alphaValue > 0.9 }
      }
      for _ in 0..<50 where tip() == nil { await ctx.sleep(0.1) }
      if let tip = tip() {
        await ctx.sleep(0.3)
        ctx.capture(tip, "dev-server-drawer-close-tip")
      }
      await E2EInput.hover(to: NSPoint(x: w.frame.width * 0.5, y: w.frame.height * 0.5), in: w)

      // Every process of it, for Stop.
      @MainActor func pids() -> (server: pid_t, watcher: pid_t)? {
        guard let line = servers.run(for: real)?.output.log.lines.map(AnsiText.plain).last(where: { $0.hasPrefix("watcher ") }) else { return nil }
        let words = line.split(separator: " ")
        guard words.count == 4, let w = pid_t(words[1]), let s = pid_t(words[3]) else { return nil }
        return (s, w)
      }
      func alive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }
      /// On a timeout: each process's state as `ps` gives it (a zombie is `Z`, still "alive" to `kill(pid, 0)`), and the run's.
      @MainActor func tree(_ named: [(String, pid_t)]) -> String {
        let states = named.map { name, pid -> String in
          let ps = Process()
          let out = Pipe()
          ps.executableURL = URL(fileURLWithPath: "/bin/ps")
          ps.arguments = ["-o", "stat=,ppid=,pgid=", "-p", String(pid)]
          ps.standardOutput = out
          try? ps.run()
          ps.waitUntilExit()
          let line = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
          return "\(name) \(pid) \(line.isEmpty ? "gone" : line)"
        }
        return states.joined(separator: "; ") + "; run \(servers.run(for: real).map { "\($0.phase)" } ?? "none")"
      }
      /// Every process still in process group `pgid`, as `ps` has it (pid, stat, pgid, ppid, command).
      func group(_ pgid: pid_t) -> String {
        let ps = Process()
        let out = Pipe()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-axo", "pid=,stat=,pgid=,ppid=,comm="]
        ps.standardOutput = out
        try? ps.run()
        let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        ps.waitUntilExit()
        var rows: [String] = []
        for line in text.split(separator: "\n") {
          let fields: [Substring] = line.split(separator: " ")
          guard fields.count >= 4, let id = pid_t(String(fields[2])), id == pgid else { continue }
          rows.append(fields.joined(separator: " "))
        }
        return rows.isEmpty ? "empty" : rows.joined(separator: " | ")
      }
      let first = try ctx.unwrap(pids(), "the server's pids")
      let npm = try ctx.unwrap(servers.run(for: real)?.pid, "npm's pid")
      ctx.expect(alive(first.server) && alive(first.watcher) && alive(npm), "npm, the server and its child run")

      // The card: Dew runs it, with Show log, Restart and Stop.
      let chip = try await ctx.visibleControl("topbar.localProject", in: w, "project button")
      await E2EInput.click(at: NSPoint(x: chip.midX, y: chip.midY), in: w)
      let card = try await E2EWindowHelpers.frameInAnyWindow(ctx, "devServer.restart", timeout: 5)
      ctx.expect(E2EViewFrames.frame("devServer.stop", in: card.window) != nil, "the card offers Stop")
      await ctx.sleep(0.6)
      ctx.capture(card.window, "dev-server-card")
      let restart = card.frame
      await E2EInput.click(at: NSPoint(x: restart.midX, y: restart.midY), in: card.window)
      do {
        try await ctx.waitUntil("Restart ends the old tree", timeout: 15) { !alive(first.server) && !alive(first.watcher) && !alive(npm) }
      } catch {
        ctx.log("the old tree after Restart: \(tree([("npm", npm), ("server", first.server), ("watcher", first.watcher)]))")
        throw error
      }
      try await ctx.waitUntil("and starts it again", timeout: 30) {
        guard let run = servers.run(for: real), run.isRunning, run.pid != npm, let now = pids() else { return false }
        return now.server != first.server && PortProbe.isListening(port: port)
      }
      if NSApp.windows.contains(where: { $0.isVisible && E2EViewFrames.frame("devServer.restart", in: $0) != nil }) {
        await E2EInput.click(at: NSPoint(x: chip.midX, y: chip.midY), in: w)
      }

      // Stop, from the drawer: the whole tree ends and the port is free.
      let second = try ctx.unwrap(pids(), "the restarted pids")
      let npm2 = try ctx.unwrap(servers.run(for: real)?.pid, "npm's pid again")
      let stop = try await ctx.visibleControl("devServer.drawer.stop", in: w, "Stop")
      // Its timings, to tell a lost click (never `.stopping`) from a process Stop missed (stop() returned, one left).
      func seconds(_ value: TimeInterval?) -> String {
        guard let value else { return "never" }
        return String(format: "%.2f s", value)
      }
      let times = StopTimes()
      let clicked = Date()
      await E2EInput.click(at: NSPoint(x: stop.midX, y: stop.midY), in: w)
      do {
        try await ctx.waitUntil("Stop ends npm, the server and its child", timeout: 15) {
          let run = servers.run(for: real)
          if times.stopping == nil, run == nil || run?.phase == .stopping { times.stopping = Date().timeIntervalSince(clicked) }
          if times.returned == nil, run == nil { times.returned = Date().timeIntervalSince(clicked) }
          return run == nil && !alive(second.server) && !alive(second.watcher) && !alive(npm2)
        }
        ctx.log("Stop: .stopping after \(seconds(times.stopping)), stop() returned after \(seconds(times.returned))")
      } catch {
        let survivors = tree([("npm", npm2), ("server", second.server), ("watcher", second.watcher)])
        ctx.log("Stop timed out: .stopping after \(seconds(times.stopping)), stop() returned after \(seconds(times.returned)); "
                + survivors + "; group: " + group(npm2))
        throw error
      }
      ctx.expect(!PortProbe.isListening(port: port), "the port is free")
      ctx.expect(servers.memory.running.isEmpty, "nothing kept once stopped")

      /// The page reloaded, refused, and its Start (its plan read again) once it has settled.
      @MainActor func refusedStart(_ what: String) async throws -> NSRect {
        app.runtime.reload(tab)
        try await ctx.waitUntil("the reload is refused", timeout: 15) {
          tab.liveState.loadState.error?.code == ErrorPageContent.NetError.connectionRefused
        }
        try await ctx.waitUntil("its plan is read", timeout: 10) { app.localProjects.startPlan(for: url) != nil }
        return try await settled("content.errorPage.start", what)
      }
      @MainActor func click(_ frame: NSRect) async { await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.midY), in: w) }

      // A second Start of the same command doesn't ask.
      let again = try await refusedStart("Start again")
      await click(again)
      try await ctx.waitUntil("it runs without asking", timeout: 5) { servers.run(for: real)?.isRunning == true }
      ctx.expect(E2EViewFrames.frame("devServer.agreement", in: w) == nil, "no agreement the second time")
      try await ctx.waitUntil("the page loads again", timeout: 30) { tab.liveState.loadState == .loaded(nil) }
      try await ctx.waitUntil("its pids are logged", timeout: 10) { pids() != nil }
      _ = try ctx.unwrap(pids(), "the third pids")

      // The script changes while it runs (a pull): Restart stops it, and Start shows the new text to agree to.
      try script("node server.js --v2")
      _ = try await ctx.visibleControl("devServer.drawer.restart", in: w, "the drawer's Restart")
      try await E2EWindowHelpers.click(ctx, "devServer.drawer.restart", in: w)
      try await ctx.waitUntil("Restart stops it rather than run what wasn't agreed to", timeout: 15) { servers.run(for: real) == nil }
      let changed = try await refusedStart("Start after the change")
      ctx.expect(app.localProjects.startPlan(for: url)?.script == "node server.js --v2", "the plan has the new text")
      await click(changed)
      let runChanged = try await settled("devServer.agreement.run", "Run, the new script")
      await ctx.sleep(0.3)
      ctx.capture(w, "dev-server-agreement-changed")
      // And again between the agreement and Run: Run reads the files again and doesn't start what wasn't shown.
      try script("node server.js --v3")
      await click(runChanged)
      await ctx.sleep(1.5)
      ctx.expect(servers.run(for: real) == nil, "Run doesn't start a script that changed after it was shown")
      try await ctx.waitUntil("the page's plan has the newest text", timeout: 5) { app.localProjects.startPlan(for: url)?.script == "node server.js --v3" }
      let newest = try await settled("content.errorPage.start", "Start, the newest script")
      await click(newest)
      let runNewest = try await settled("devServer.agreement.run", "Run, the newest script")
      await click(runNewest)
      try await ctx.waitUntil("it runs the newest script", timeout: 10) { servers.run(for: real)?.isRunning == true }
      try await ctx.waitUntil("its pids are logged", timeout: 30) { pids() != nil && PortProbe.isListening(port: port) }
      let third = try ctx.unwrap(pids(), "the newest pids")

      // Quitting stops it (keeping is off by default).
      servers.quit()
      ctx.expect(!alive(third.server) && !alive(third.watcher), "quitting ended the server and its child")
      ctx.expect(servers.memory.running.isEmpty && servers.run(for: real) == nil, "nothing kept for the next launch")

      // Kept: the server runs on after the quit, and the next launch takes it back, its log and Stop with it.
      app.setBoolPreference(.localProjectsKeepServers, true)
      await click(try await refusedStart("Start, kept"))
      try await ctx.waitUntil("its pids are logged", timeout: 30) { pids() != nil && PortProbe.isListening(port: port) }
      let kept = try ctx.unwrap(pids(), "the kept pids")
      servers.quit()
      ctx.expect(alive(kept.server) && alive(kept.watcher), "kept running past the quit")
      ctx.expect(servers.memory.running.count == 1, "kept for the next launch", "\(servers.memory.running.count)")
      let keptLog = servers.memory.running.first?.log
      let nextLaunch = DevServers(defaults: app.services.machineDefaults, preferences: app.preferences)
      nextLaunch.adoptKept()
      let adopted = try ctx.unwrap(nextLaunch.run(for: real), "taken back at launch")
      ctx.expect(adopted.isRunning, "running")
      do {
        try await ctx.waitUntil("with its log since it started", timeout: 5) {
          nextLaunch.run(for: real)?.output.log.plainText.contains("watcher \(kept.watcher)") == true
        }
      } catch {
        // The file as it is, the watcher's read of it, and what the run has: a log not there, a handle that didn't open,
        // a read that stopped, or output that didn't arrive.
        let path = keptLog ?? "none"
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.intValue
        let lines = nextLaunch.run(for: real)?.output.log.lines.count ?? -1
        ctx.log("the adopted log: \(path), size \(size.map(String.init) ?? "missing"); \(nextLaunch.logReadState(real)); run lines \(lines)")
        throw error
      }
      await nextLaunch.stop(real)
      ctx.expect(!alive(kept.server) && !alive(kept.watcher), "Stop ends a server taken back at launch")
      ctx.expect(nextLaunch.memory.running.isEmpty, "nothing left kept")
      await servers.stop(real)   // this launch's own record of it, from before the quit
      app.setBoolPreference(.localProjectsKeepServers, false)

      // A crash (no quit at all): the next launch takes it back the same way.
      await click(try await refusedStart("Start, before a crash"))
      try await ctx.waitUntil("its pids are logged", timeout: 30) { pids() != nil && PortProbe.isListening(port: port) }
      let crashed = try ctx.unwrap(pids(), "the pids before the crash")
      let afterCrash = DevServers(defaults: app.services.machineDefaults, preferences: app.preferences)
      afterCrash.adoptKept()
      ctx.expect(afterCrash.run(for: real)?.isRunning == true, "taken back after a crash")
      await afterCrash.stop(real)
      ctx.expect(!alive(crashed.server) && !alive(crashed.watcher), "and stopped")
      try await ctx.waitUntil("this launch sees it end", timeout: 5) { servers.run(for: real)?.isRunning != true }
      await servers.stop(real)

      // A chatty server, the drawer open: Dew's main thread keeps up.
      let chattyPlan = DevServerPlan(folder: real, root: nil, name: "shopfront", command: "node chatty.js", port: nil)
      ctx.expect(await servers.start(chattyPlan) == nil, "the chatty server starts")
      servers.drawers.insert(tab.id)
      var gaps: [Double] = []
      // Measured with App Nap held off: a background app's timers are coalesced to half a second otherwise, which is
      // the system's throttling, not Dew's work.
      let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "E2E main-thread timing")
      defer { ProcessInfo.processInfo.endActivity(awake) }
      let until = Date().addingTimeInterval(3.5)
      while Date() < until {
        let before = Date()
        try await Task.sleep(for: .milliseconds(10))
        gaps.append(Date().timeIntervalSince(before) * 1000 - 10)
      }
      try await ctx.waitUntil("its output is read", timeout: 10) { servers.run(for: real)?.output.log.plainText.contains("chatty done") == true }
      let lines = servers.run(for: real)?.output.log
      ctx.expect(lines?.lines.count == DevServerLog.limit && (lines?.dropped ?? 0) > 40_000, "the drawer keeps the last 5,000 of some 60,000 lines",
                 "\(lines?.lines.count ?? 0) kept, \(lines?.dropped ?? 0) dropped")
      ctx.metric("devserver.chatty.main_gap", samples: gaps.sorted(), keepSamples: false)
      let worst = gaps.max() ?? 0
      ctx.log("chatty server: main thread's worst gap \(Int(worst)) ms, p95 \(Int(gaps.sorted()[Int(Double(gaps.count) * 0.95)])) ms over \(gaps.count) ticks")
      ctx.expect(worst < 500, "the main thread never stalls half a second", "\(Int(worst)) ms")
      await servers.stop(real)

      // Settings' switch off while a server runs: it stops (nothing would show or stop it).
      await click(try await refusedStart("Start, before the switch goes off"))
      try await ctx.waitUntil("its pids are logged", timeout: 30) { pids() != nil && PortProbe.isListening(port: port) }
      let beforeOff = try ctx.unwrap(pids(), "the pids before the switch goes off")
      app.setBoolPreference(.localProjects, false)
      try await ctx.waitUntil("the switch off stops it", timeout: 15) {
        servers.run(for: real) == nil && !alive(beforeOff.server) && !alive(beforeOff.watcher)
      }
      app.setBoolPreference(.localProjects, true)

      // Settings' row for keeping them.
      let env = try ctx.unwrap(app.commandSystem?.env, "commands")
      env.modals.present(.accountPreferences(.pagesAndLinks))
      ctx.onCleanup { env.modals.dismiss() }
      _ = try await ctx.visibleControl("settings.local-projects-keep-servers", in: w, "the keep switch")
      await ctx.sleep(1)
      ctx.capture(w, "dev-server-settings-row")
    }
  }
}
