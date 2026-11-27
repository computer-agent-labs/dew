#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

private final class Gaps { var worst = 0.0; var on = true }

/// Errors on watched local pages, against a real server: a project whose page's
/// script throws, with an inline source map pointing at the project's `src/App.tsx`. Nothing is counted until the card's
/// "Watch for errors" is on; then the button counts the error, the card lists it at `src/App.tsx:10` (the map's place,
/// not the served script's line), Copy for an agent hands over the error and where it is, `dew project` lists the page
/// and its error, and turning the watch off clears it.
extension UISuites {
  func addLocalPageErrorTests(_ s: E2ESuite) {
    s.test("local projects: a watched project's page errors are counted on its button and listed on its card at the file and line its source map gives, copied for an agent and listed by dew project, and nothing is watched until the card turns it on",
           timeout: 240, requires: [.shellDriver, .fixtures, .realEngine]) { [self] ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let wasOn = app.preferences.localProjects
      app.setBoolPreference(.localProjects, true)
      ctx.onCleanup { app.setBoolPreference(.localProjects, wasOn) }

      // The project: its page runs src/app.js, real esbuild output (Tests/Fixtures/local-projects/esbuild) whose inline
      // source map says its throw on line 2 is src/App.tsx line 5.
      let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("dew-e2e-\(UUID().uuidString.prefix(6).lowercased())")
      let folder = base.appendingPathComponent("cart", isDirectory: true)
      try FileManager.default.createDirectory(at: folder.appendingPathComponent("src"), withIntermediateDirectories: true)
      ctx.onCleanup { try? FileManager.default.removeItem(at: base) }
      try #"{"name": "cart"}"#.write(to: folder.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
      for file in ["src/App.tsx", "src/app.js"] {
        let (data, _) = try await URLSession.shared.data(from: try ctx.fixture("/local-projects/esbuild/\(file)"))
        try data.write(to: folder.appendingPathComponent(file))
      }
      // A page that logs 20,000 messages and puts how long that took in its title: what keeping Runtime on costs it.
      try "<!doctype html><title>…</title><script>const t = performance.now(); for (let i = 0; i < 20000; i++) console.log('tick', i, {i}); document.title = String(Math.round(performance.now() - t))</script>"
        .write(to: folder.appendingPathComponent("bench.html"), atomically: true, encoding: .utf8)
      try "<!doctype html><title>Cart</title><h1 style='font:600 32px -apple-system;margin:48px'>Cart</h1><script type=module src=/src/app.js></script>"
        .write(to: folder.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
      let real = folder.resolvingSymlinksInPath()

      let port = try ctx.unwrap(Self.freePort(), "a free port")
      let server = Process()
      server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
      server.arguments = ["-m", "http.server", String(port), "--bind", "127.0.0.1"]
      server.currentDirectoryURL = folder
      server.standardOutput = FileHandle.nullDevice
      server.standardError = FileHandle.nullDevice
      try server.run()
      ctx.onCleanup { server.terminate() }
      try await ctx.waitUntil("the server listens", timeout: 20, poll: 0.2) { PortProbe.isListening(port: port) }

      let url = try ctx.unwrap(URL(string: "http://localhost:\(port)/"), "url")
      let t = try await ctx.workspace(d, "Errors", tree: [("page", [])], urls: [url])
      let id = try ctx.unwrap(t["page"], "page")
      try await ctx.clickRow(d, w, id)
      let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "tab")
      try await ctx.waitUntil("Dew finds the project", timeout: 15) { app.localProjects.found(for: tab.url) != nil }
      ctx.onCleanup { app.localProjects.watchErrors(real, false) }

      // Not watched: the page threw, nothing is counted or watched.
      await ctx.sleep(1.5)
      ctx.expect(!app.localProjects.errors.isWatching(tab) && app.localProjects.errors.count(for: tab) == 0,
                 "nothing is watched until the person turns it on")
      ctx.expect(E2EViewFrames.frame("topbar.localProject.errors", in: w) == nil, "no count on the button")

      // The card's switch turns it on; the next load's error counts.
      let chip = try await ctx.visibleControl("topbar.localProject", in: w, "project button")
      await E2EInput.click(at: NSPoint(x: chip.midX, y: chip.midY), in: w)
      let toggle = try await E2EWindowHelpers.frameInAnyWindow(ctx, "localProject.watchErrors", timeout: 5)
      await ctx.sleep(0.4)
      ctx.capture(toggle.window, "local-errors-switch")
      await E2EInput.click(at: NSPoint(x: toggle.frame.maxX - 14, y: toggle.frame.midY), in: toggle.window)
      try await ctx.waitUntil("the project is watched", timeout: 3) { app.localProjects.errors.list.watches(real) }
      try await ctx.waitUntil("its page is watched", timeout: 5) { app.localProjects.errors.isWatching(tab) }
      // The card's section follows the switch: "No errors on this page since it loaded." or the page's errors (the
      // page's earlier error can be counted as soon as it's watched).
      try await ctx.waitUntil("the card shows the page's errors", timeout: 3) {
        E2EViewFrames.frame("localProject.errors.none", in: toggle.window) != nil
          || E2EViewFrames.frame("localProject.errors.clear", in: toggle.window) != nil
      }
      await E2EInput.click(at: NSPoint(x: chip.midX, y: chip.midY), in: w)
      app.runtime.reload(tab)
      try await ctx.waitUntil("the page's error is counted", timeout: 15) { app.localProjects.errors.count(for: tab) == 1 }
      try await ctx.waitUntil("its source map puts it at src/App.tsx:5", timeout: 10) {
        let error = app.localProjects.errors.errors[tab.id]?.first
        return error?.file?.path == real.appendingPathComponent("src/App.tsx").path && error?.fileLine == 5
      }
      let error = try ctx.unwrap(app.localProjects.errors.errors[tab.id]?.first, "the error")
      ctx.expect(error.exception && error.message.contains("reading 'items'"), "the uncaught TypeError", error.message)
      ctx.expect(error.line == 2, "the served script's line was 2", "\(error.line ?? 0)")
      _ = try await ctx.visibleControl("topbar.localProject.errors", in: w, "the count on the button")
      await ctx.sleep(0.5)
      ctx.capture(w, "local-errors-button")

      // The card lists it; Copy for an agent hands over the error and where it is.
      let chip2 = try await ctx.visibleControl("topbar.localProject", in: w, "project button")
      await E2EInput.click(at: NSPoint(x: chip2.midX, y: chip2.midY), in: w)
      let copy = try await E2EWindowHelpers.frameInAnyWindow(ctx, "localProject.error.copyForAgent", timeout: 5)
      await ctx.sleep(0.5)
      ctx.capture(copy.window, "local-errors-card")
      await E2EInput.click(at: NSPoint(x: copy.frame.midX, y: copy.frame.midY), in: copy.window)
      try await ctx.waitUntil("copied", timeout: 3) { NSPasteboard.general.string(forType: .string)?.contains("src/App.tsx:5:") == true }
      let copied = NSPasteboard.general.string(forType: .string) ?? ""
      ctx.expect(copied.contains("reading 'items'") && copied.contains(real.path), "the error and the project's folder", copied)
      ctx.expect(!copied.contains("<h1"), "never the page's contents")
      // Its toast, once it's on screen and has slid in (it stays 2.5 s).
      if let toast = app.toasts.visibleToasts.last(where: { $0.title == "Copied for an agent" }),
         await ctx.poll(timeout: 2, { E2EViewFrames.frame("toast.\(toast.id)", in: w) != nil }) {
        await ctx.sleep(0.9)
        ctx.capture(w, "local-errors-copied-toast")
      }
      await E2EInput.click(at: NSPoint(x: chip2.midX, y: chip2.midY), in: w)

      // An agent in the folder: dew project lists the page and its error.
      let (dewArgs, _) = try await dewTool(ctx, delegate, cwd: real.appendingPathComponent("src"))
      let project = await dewArgs(["project"])
      ctx.expect(project.status == 0, "dew project from the project's src folder", project.stderr)
      let data = project.json as? [String: Any]
      let pages = data?["pages"] as? [[String: Any]] ?? []
      ctx.expect(data?["name"] as? String == "cart" && pages.count == 1, "the project and its page", "\(project.json ?? "none")")
      let listed = (pages.first?["errors"] as? [[String: Any]])?.first
      ctx.expect(listed?["file"] as? String == "src/App.tsx" && listed?["line"] as? Int == 5, "its error at src/App.tsx:5",
                 "\(listed ?? [:])")
      let elsewhere = await dewArgs(["project", "--folder", base.path])
      ctx.expect(((elsewhere.json as? [String: Any])?["pages"] as? [Any])?.isEmpty == true, "a folder above the project isn't it")

      // `dew console` on the same page: the two share the page's Runtime domain, and each keeps working when the other
      // stops.
      let console1 = await dewArgs(["console", "--tab", id])
      ctx.expect(console1.status == 0, "dew console beside the watch", console1.stderr)
      app.localProjects.watchErrors(real, false)
      app.runtime.reload(tab)
      try await ctx.waitUntil("reloaded", timeout: 10) { tab.liveState.loadState == .loaded(nil) }
      await ctx.sleep(1)
      let console2 = await dewArgs(["console", "--tab", id, "--since", "load", "--level", "error"])
      let path = ((console2.json as? [String: Any])?["path"] as? String) ?? ""
      let logged = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
      ctx.expect(logged.contains("reading 'items'"), "dew console still hears the page with the watch off", "\(console2.json ?? "none")")
      app.localProjects.watchErrors(real, true)
      _ = await dewArgs(["console", "--tab", id, "--stop"])
      app.runtime.reload(tab)
      try await ctx.waitUntil("the watch still counts with dew console stopped", timeout: 15) { app.localProjects.errors.count(for: tab) == 1 }

      // What keeping Runtime on costs a page: 20,000 console.log calls, watched and not.
      // The page's own timing, and Dew's main thread meanwhile (each watched console event reaches it and is parsed).
      @MainActor func bench(_ watched: Bool) async throws -> (page: Double, gap: Double) {
        app.localProjects.watchErrors(real, watched)
        let gaps = Gaps()
        let sampler = Task { @MainActor in
          while gaps.on {
            let before = Date()
            try? await Task.sleep(for: .milliseconds(10))
            gaps.worst = max(gaps.worst, Date().timeIntervalSince(before) * 1000 - 10)
          }
        }
        app.navigate(tabID: tab.id, to: try ctx.unwrap(URL(string: "http://localhost:\(port)/bench.html"), "bench"))
        try await ctx.waitUntil("the bench ran", timeout: 30) { Double(tab.title ?? "") != nil }
        await ctx.sleep(1)   // the events still on their way
        gaps.on = false
        _ = await sampler.value
        let ms = Double(tab.title ?? "") ?? 0
        app.navigate(tabID: tab.id, to: url)
        try await ctx.waitUntil("back", timeout: 15) { tab.title == "Cart" }
        return (ms, gaps.worst)
      }
      // App Nap held off (a background app's timers are coalesced otherwise); alternated, the best of three each.
      let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "E2E main-thread timing")
      var offs: [(page: Double, gap: Double)] = [], ons: [(page: Double, gap: Double)] = []
      for _ in 0..<3 {
        offs.append(try await bench(false))
        ons.append(try await bench(true))
      }
      ProcessInfo.processInfo.endActivity(awake)
      let off = offs.map(\.page).min() ?? 0, on = ons.map(\.page).min() ?? 0
      let gapOff = offs.map(\.gap).min() ?? 0, gapOn = ons.map(\.gap).min() ?? 0
      ctx.metric("localerrors.console_20k.unwatched", off)
      ctx.metric("localerrors.console_20k.watched", on)
      ctx.metric("localerrors.console_20k.main_gap_unwatched", gapOff)
      ctx.metric("localerrors.console_20k.main_gap_watched", gapOn)
      ctx.log("20,000 console.log calls: the page \(Int(off)) ms unwatched, \(Int(on)) ms watched; Dew's main thread's worst gap \(Int(gapOff)) ms unwatched, \(Int(gapOn)) ms watched (gaps \(offs.map { Int($0.gap) }) and \(ons.map { Int($0.gap) }))")

      // Off: the watch ends and the count goes; nothing is counted after.
      app.localProjects.watchErrors(real, true)
      app.runtime.reload(tab)
      try await ctx.waitUntil("counted again", timeout: 15) { app.localProjects.errors.count(for: tab) == 1 }
      app.localProjects.watchErrors(real, false)
      ctx.expect(!app.localProjects.errors.isWatching(tab) && app.localProjects.errors.count(for: tab) == 0, "the watch ends, its errors go")
      try await ctx.waitUntil("the count leaves the button", timeout: 3) { E2EViewFrames.frame("topbar.localProject.errors", in: w) == nil }
      app.runtime.reload(tab)
      await ctx.sleep(2)
      ctx.expect(app.localProjects.errors.count(for: tab) == 0, "nothing counted once it's off")

      // A watched page that closes: its watch is let go at the next housekeeping.
      app.localProjects.watchErrors(real, true)
      try await ctx.waitUntil("watched before it closes", timeout: 5) { app.localProjects.errors.isWatching(tab) }
      let watching = app.localProjects.errors.watchCount
      app.closeTab(tab.id, source: .app, stackUndo: false, userInitiated: false, canUndo: false)
      try await ctx.waitUntil("closed", timeout: 5) { app.library.tab(withID: tab.id) == nil }
      app.localProjects.errors.sweep()
      ctx.expect(app.localProjects.errors.watchCount == watching - 1 && app.localProjects.errors.errors[tab.id] == nil,
                 "a closed page's watch and errors go", "\(app.localProjects.errors.watchCount) of \(watching)")
    }
  }
}
