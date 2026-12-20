#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// Task Manager (`TaskManagerWindow`, `TaskManager`) on the real engine: the command opens one window listing each loaded
/// page with its renderer and memory, Dew's own processes and a CPU reading; every renderer carries the engine id an
/// extension's process is named by; Unload frees a page (it stays in its list); End process ends a page's renderer with
/// no crash card or crash counted, the hidden page loading again when shown and the shown one at once. Captures in light
/// and dark for review.
extension UISuites {
  func addTaskManagerTests(_ s: E2ESuite) {
    s.test("task manager: each loaded page with its renderer and Dew's own processes; Unload frees a page, End process restarts it with no crash card",
           timeout: 150, requires: [.shellDriver, .fixtures, .realEngine]) { [self] ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem, "command system").env
      let runtime = app.runtime
      var crashes = 0
      let crashedBefore = runtime.onPageCrash
      runtime.onPageCrash = { reason in
        crashes += 1
        crashedBefore?(reason)
      }
      ctx.onCleanup {
        runtime.onPageCrash = crashedBefore
        TaskManagerWindow.shown?.window.close()
      }
      let names = ["unload", "end", "shown"]
      let tree = try await ctx.workspace(d, "Task Manager", tree: [("unload", []), ("end", []), ("shown", [])])
      for name in names {
        await d.e2eSelectTab(id: tree[name])
        _ = try await ctx.readyBrowser(d, w, tree[name])
      }
      let pages = try names.map { name in try ctx.unwrap(UUID(uuidString: tree[name]).flatMap(app.findTab), name) }
      let (unload, end, shown) = (pages[0], pages[1], pages[2])
      func rowID(_ tab: BrowserTab) -> String { "page:\(tab.id.uuidString)" }

      // What names an extension's process: each renderer's engine id on its command line.
      let renderers = ProcessCensus.current().processes.filter { $0.type == "renderer" }
      ctx.expect(!renderers.isEmpty && renderers.allSatisfy { $0.clientID != nil }, "each renderer says its engine id",
                 "\(renderers.filter { $0.clientID == nil }.count) of \(renderers.count) without")

      env.run(.showTaskManager)
      try await ctx.waitUntil("its window", timeout: 5) { TaskManagerWindow.shown?.window.isVisible == true }
      let manager = try ctx.unwrap(TaskManagerWindow.shown, "Task Manager")
      // At 2x on the host's Retina screen when the run asks for it (`DEW_E2E_PIXEL_2X=1`), for the captures; nothing otherwise.
      try await PixelScreen.moveToTwoX(manager.window, ctx)
      // The list taken now: the window's own refresh waits for it to be on screen, which a background run's may not be.
      @MainActor func waitForList(_ what: String, timeout: TimeInterval = 15, _ ok: (TaskList) -> Bool) async throws -> TaskList {
        let end = Date().addingTimeInterval(timeout)
        while true {
          await manager.refresh()
          if let list = manager.list, ok(list) { return list }
          guard Date() < end else { throw E2EFailure(description: "\(what): not within \(Int(timeout)) s") }
          await ctx.sleep(0.5)
        }
      }
      let list = try await waitForList("the list, with CPU") { list in list.cpu != nil && pages.allSatisfy { list.row(rowID($0)) != nil } }
      for page in pages {
        let row = list.row(rowID(page))
        ctx.expect(row?.pids.isEmpty == false && (row?.memoryBytes ?? 0) > 0, "\(page.url?.lastPathComponent ?? "page"): its renderer and memory")
      }
      ctx.expect(list.row(rowID(shown))?.isShown == true, "the page on screen says so")
      ctx.expect(list.rows.contains { $0.kind == .browser }, "Dew's own process")
      // A run with the GPU in Dew's own process (`--in-process-gpu`, for pixel captures) has no GPU process.
      if !ProcessInfo.processInfo.arguments.contains("--in-process-gpu") {
        ctx.expect(list.rows.contains { $0.kind == .gpu }, "the GPU's process")
      }
      // Extension processes are named by the engine itself (Chromium patch 0102), never through a page: an engine without
      // it leaves them unnamed, and the steps about named extensions can't run.
      let controller = try ctx.unwrap(app.services.extensions?.controller, "extensions")
      let namesExtensions = controller.extensionProcesses() != nil
      if namesExtensions {
        ctx.expect(list.rows.contains { $0.label == "Extension: Dew E2E Probe" && $0.endTarget != nil }, "the test extension, by its name, can end")
      } else {
        ctx.log("this engine doesn't name extension processes (no Chromium patch 0102): extension rows stay unnamed")
      }
      ctx.expectEqual(manager.rows.count, list.rows.count, "every row shown")
      ctx.metric("task_manager.rows", Double(list.rows.count), unit: "count")
      ctx.metric("task_manager.memory_mb", Double(list.memoryBytes) / 1_048_576, unit: "MB")

      // Energy Impact: a busy page's renderer, ours against `top`'s POWER over the same 4 s (busy with CPU alone, the two
      // agree, top's reading a little low for its own start).
      if EnergyCoefficients.thisMac == nil {
        ctx.log("no Energy Impact weights on this Mac: the column shows dashes")
      } else {
        ctx.expect(list.energy != nil && list.rows.contains { ($0.energy ?? 0) > 0 }, "Energy Impact on the rows")
        let pid = try ctx.unwrap(list.row(rowID(shown))?.endablePID, "the shown page's renderer")
        let browser = try ctx.unwrap(runtime.browser(for: shown), "its browser")
        _ = try await ctx.js(browser, "(window.__busy = setInterval(() => { const end = performance.now() + 40; while (performance.now() < end) {} }, 50), 1)")
        await ctx.sleep(1)
        var energy = ProcessEnergy()
        _ = energy.rates(ProcessCensus.current(), at: Date())
        let (top, topRan) = await Self.topPower(pid, seconds: 4)
        let ours = energy.rates(ProcessCensus.current(), at: Date())?[pid]
        _ = try await ctx.js(browser, "(clearInterval(window.__busy), 1)")
        // A Mac whose `top` stalls reading its processes (one stuck in the kernel, memory short) samples late and reads a
        // busy page low: its figure is no reading to compare with or record. Only the comparison is skipped; the rest of
        // the test passes or fails on its own.
        let topOnTime = topRan <= 4 + 2
        if let ours { ctx.metric("task_manager.energy_impact.busy_page", ours, unit: "count") }
        if let top, topOnTime { ctx.metric("task_manager.top_power.busy_page", top, unit: "count") }
        ctx.log("busy page: Energy Impact \(ours.map { String(format: "%.1f", $0) } ?? "?"), top's POWER \(top.map { String(format: "%.1f", $0) } ?? "?") (top ran \(String(format: "%.1f", topRan)) s)")
        if !topOnTime {
          ctx.log(String(format: "busy page: the Energy Impact comparison skipped: top took %.1f s for its 4 s sample", topRan))
        } else if let ours, let top, top > 5 {
          ctx.expect(ours / top > 0.6 && ours / top < 1.6, "Energy Impact near Activity Monitor's", "ours \(ours), top \(top)")
        }
      }
      env.run(.showTaskManager)
      await ctx.sleep(0.3)
      ctx.expect(TaskManagerWindow.shown === manager, "one window: the command brings it forward")
      // Light and dark as the theme sets them (the window follows it).
      let scheme = app.colorScheme
      ctx.onCleanup { app.colorScheme = scheme }
      @MainActor func capture(_ name: String) async {
        for look in [ColorSchemeSetting.dark, .light] {
          app.colorScheme = look
          await ctx.sleep(0.8)
          _ = ctx.capture(manager.window, "task-manager/\(name)-\(look == .light ? "light" : "dark")")
        }
      }
      await capture("list")

      // A picked row, its buttons on.
      manager.select([rowID(unload)])
      await capture("picked")

      try await ctx.step("Every extension process is named, built-in ones too, and no extensions page opens for it") {
        guard namesExtensions else { return }
        let pagesBefore = DewEngineBootstrap.extensionsPageCount(app.engine)
        let named = try await waitForList("each extension process named") { list in
          list.rows.filter { $0.kind == .extensionProcess }.allSatisfy { $0.extensionID != nil }
        }
        let builtIn = (controller.extensionProcesses() ?? []).filter(\.isComponent)
        ctx.log("built-in extensions running: \(Set(builtIn.map(\.name)).sorted())")
        ctx.expect(!builtIn.contains { $0.extensionID == geminiInChromeID }, "Chromium's Gemini in Chrome extension isn't running")
        for p in builtIn where named.rows.contains(where: { $0.pids.contains(p.pid) }) {
          ctx.expect(named.rows.contains { $0.extensionID == p.extensionID && $0.label == "Extension: \(p.name)" },
                     "the built-in \(p.name) is named")
        }
        ctx.expectEqual(DewEngineBootstrap.extensionsPageCount(app.engine), pagesBefore, "no hidden page opened to name them")
      }

      try await ctx.step("Unload: the page stays in its list, unloaded (asleep in place, or its browser gone)") {
        manager.select([rowID(unload)])
        manager.unloadPicked()
        try await ctx.waitUntil("unloaded", timeout: 5) { runtime.browser(for: unload) == nil || unload.liveState.isDiscarded }
        ctx.expect(!unload.isLoaded, "not loaded")
        ctx.expect(unload.workspace != nil, "still in its workspace")
        _ = try await waitForList("off the list", timeout: 5) { $0.row(rowID(unload)) == nil }
      }

      try await ctx.step("End process on a hidden page: its renderer goes, no crash card, it loads again when shown") {
        let pid = try ctx.unwrap(manager.list?.row(rowID(end))?.endablePID, "its process")
        manager.select([rowID(end)])
        manager.endPicked()
        try await ctx.waitUntil("its renderer gone", timeout: 5) { !ClosedWindowMemory.isRunning(pid) }
        await ctx.sleep(0.5)
        ctx.expect(end.liveState.trouble == nil, "no crash card")
        await d.e2eSelectTab(id: tree["end"])
        let again = try await ctx.readyBrowser(d, w, tree["end"])
        try await ctx.waitUntil("loaded again", timeout: 15) { !again.state.isLoading && !end.liveState.isCrashed && end.liveState.trouble == nil }
        let relisted = try await waitForList("in a new renderer") { $0.row(rowID(end)).map { $0.endablePID != nil && $0.endablePID != pid } ?? false }
        ctx.expect(relisted.row(rowID(end))?.isShown == true, "on screen now")
      }

      try await ctx.step("End process on the page shown: it loads again at once") {
        let pid = try ctx.unwrap(manager.list?.row(rowID(end))?.endablePID, "the shown page's process")
        manager.select([rowID(end)])
        manager.endPicked()
        try await ctx.waitUntil("its renderer gone", timeout: 5) { !ClosedWindowMemory.isRunning(pid) }
        _ = try await waitForList("loaded again in a new renderer") { list in
          list.row(rowID(end)).map { $0.endablePID != nil && $0.endablePID != pid } ?? false && !end.liveState.isCrashed && end.liveState.trouble == nil
        }
      }
      try await ctx.step("End process on the test extension: its process goes, and the extension isn't left stopped") {
        guard namesExtensions else { return }
        let row = try ctx.unwrap(manager.list?.rows.first { $0.label == "Extension: Dew E2E Probe" }, "its row")
        let pid = try ctx.unwrap(row.endablePID, "its process")
        let id = try ctx.unwrap(row.extensionID, "its id")
        manager.select([row.id])
        manager.endPicked()
        try await ctx.waitUntil("its process gone", timeout: 5) { !ClosedWindowMemory.isRunning(pid) }
        // Chrome's list, as the engine gives it (no page): enabled, not stopped.
        var enabled = false
        for _ in 0..<20 {
          await controller.refresh()
          enabled = controller.installed.first { $0.id == id }?.isEnabled == true
          if enabled { break }
          await ctx.sleep(0.5)
        }
        ctx.expect(enabled, "enabled, not stopped")
      }
      try await ctx.step("dew tasks: the list, and unload by a page's id") {
        let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
        let (dew, _) = try await dewTool(ctx, delegate)
        let listed = await dew(["tasks", "--all"])
        let rows = ((listed.json as? [String: Any])?["tasks"] as? [[String: Any]]) ?? []
        ctx.expect(listed.status == 0 && rows.contains { $0["id"] as? String == end.id.uuidString }, "lists the page", listed.stderr)
        let unloaded = await dew(["tasks", "unload", end.id.uuidString])
        ctx.expect(unloaded.status == 0, "unloads it", unloaded.stderr)
        try await ctx.waitUntil("unloaded", timeout: 5) { runtime.browser(for: end) == nil || end.liveState.isDiscarded }
      }
      try await ctx.step("A workspace with its own sign-ins: its copy of the test extension is named too, and End process loads it again there") {
        guard namesExtensions else { try ctx.skip("this engine doesn't name extension processes (needs Chromium patch 0102)") }
        let team = app.actions.createProfile(name: "E2E Tasks Team")
        ctx.onCleanup { app.actions.deleteProfile(team.id) }
        let page = try await ctx.workspace(d, "Task Manager Team", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
        ctx.onCleanup { await d.e2eDeleteWorkspace(id: page.ws) }
        let ws = try ctx.unwrap(UUID(uuidString: page.ws).flatMap { app.library.workspace(withID: $0) }, "workspace")
        let tab = try ctx.unwrap(UUID(uuidString: page["a"]).flatMap { app.library.tab(withID: $0) }, "its page")
        try await ctx.clickRow(d, w, page["a"])
        app.actions.setProfile(team.id, for: ws)
        try await ctx.waitUntil("its page in the team profile, loaded", timeout: 60, poll: 0.1) {
          runtime.browser(for: tab)?.profile == team.engineProfile && tab.liveState.loadState == .loaded(nil)
        }
        let probe = try ctx.unwrap(list.rows.first { $0.label == "Extension: Dew E2E Probe" }?.extensionID, "the probe's id")
        let copied = await ctx.poll(timeout: 90, interval: 1) {
          await DewEngineBootstrap.isolatedProfileExtensions(app.engine, profileID: team.id.uuidString)?.contains { $0.id == probe && $0.isEnabled } == true
        }
        ctx.expect(copied, "the team profile has its own copy of the probe")
        func teamCopy(_ list: TaskList) -> TaskList.Row? {
          list.rows.first { $0.extensionID == probe && $0.extensionProfile == team.engineProfile }
        }
        // Its worker wakes for the page's tab events: a process of the team profile's own copy, named by the engine.
        let pagesBefore = DewEngineBootstrap.extensionsPageCount(app.engine)
        let named = try await waitForList("the team copy named", timeout: 30) { teamCopy($0) != nil }
        let row = try ctx.unwrap(teamCopy(named), "the team copy's row")
        ctx.expectEqual(row.label, "Extension: Dew E2E Probe", "named as the shared copy is")
        let shared = try ctx.unwrap(named.rows.first { $0.extensionID == probe && $0.extensionProfile == .shared }, "the shared copy still listed")
        let sharedPID = try ctx.unwrap(shared.endablePID, "the shared copy's process")
        let pid = try ctx.unwrap(row.endablePID, "the team copy's process")
        ctx.expect(named.runsInSeveralProfiles(probe), "the probe runs in two profiles")
        ctx.expect(!named.rows.contains { $0.extensionID == geminiInChromeID }, "Gemini in Chrome runs in neither profile")

        // The window: one row for the probe, its copies' numbers together, closed; opened, a row a copy by its profile.
        let groupID = "extension:\(probe)"
        let group = try ctx.unwrap(manager.rows.first { $0.id == groupID }, "one row for the probe")
        ctx.expectEqual(group.label, "Extension: Dew E2E Probe", "the probe's row")
        ctx.expectEqual(Set(group.pids), [sharedPID, pid], "both copies' processes")
        ctx.expect(!manager.rows.contains { $0.extensionID == probe && $0.id != groupID }, "closed: no copy's row shown")
        await capture("grouped-closed")
        manager.turn(groupID, open: true)
        let at = try ctx.unwrap(manager.rows.firstIndex { $0.id == groupID }, "the probe's row, open")
        let under = Array(manager.rows.dropFirst(at + 1).prefix(2))
        ctx.expectEqual(Set(under.map(\.id)), [shared.id, row.id], "its two copies under it")
        ctx.expectEqual(Set(under.compactMap(\.profileName)), ["Personal", "E2E Tasks Team"], "each named by its profile")
        await capture("grouped-open")
        // Found by a profile's name: shown open, its chevron says so, and it closes as one opened by hand does.
        manager.turn(groupID, open: false)
        manager.search("Tasks Team")
        ctx.expect(manager.shownOpen.contains(groupID), "found by the profile's name: shown open")
        ctx.expect(manager.rows.contains { $0.id == row.id }, "the team copy's row under it")
        manager.turn(groupID, open: false)
        ctx.expect(!manager.shownOpen.contains(groupID) && !manager.rows.contains { $0.id == row.id }, "closed while the search stays")
        manager.search("")
        manager.turn(groupID, open: true)

        // dew tasks: a row a process, each saying its profile.
        let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
        let (dew, _) = try await dewTool(ctx, delegate)
        let listed = await dew(["tasks", "--all"])
        let probeRows = (((listed.json as? [String: Any])?["tasks"] as? [[String: Any]]) ?? []).filter { $0["extension"] as? String == probe }
        ctx.expectEqual(Set(probeRows.compactMap { $0["profile"] as? String }), ["Personal", "E2E Tasks Team"], "dew tasks: each copy's profile")
        ctx.expect(probeRows.contains { $0["title"] as? String == "Extension: Dew E2E Probe (E2E Tasks Team)" }, "dew tasks: the team copy's task says it",
                   "\(probeRows.map { $0["title"] ?? "" })")

        // End process on the team copy's row ends that copy alone.
        manager.select([row.id])
        manager.endPicked()
        try await ctx.waitUntil("its process gone", timeout: 5) { !ClosedWindowMemory.isRunning(pid) }
        await ctx.sleep(1)
        ctx.expect(ClosedWindowMemory.isRunning(sharedPID), "the shared copy's process still runs")
        // The team profile's own list, as the engine gives it (no page): enabled, not stopped.
        var enabled = false
        for _ in 0..<20 {
          enabled = await DewEngineBootstrap.isolatedProfileExtensions(app.engine, profileID: team.id.uuidString)?
            .contains { $0.id == probe && $0.isEnabled } == true
          if enabled { break }
          await ctx.sleep(0.5)
        }
        ctx.expect(enabled, "the team copy is enabled, not stopped")
        ctx.expectEqual(DewEngineBootstrap.extensionsPageCount(app.engine), pagesBefore, "no hidden page opened to name or restart it")
      }
      ctx.expectEqual(crashes, 0, "no page crash counted")
    }
  }

  /// `top`'s POWER (Activity Monitor's Energy Impact) for `pid` over `seconds`: its second sample.
  /// `pid`'s POWER over `seconds` as `top` reads it, and how long `top` ran.
  @MainActor static func topPower(_ pid: pid_t, seconds: Int) async -> (power: Double?, ran: TimeInterval) {
    let started = Date()
    let top = Process()
    top.executableURL = URL(fileURLWithPath: "/usr/bin/top")
    top.arguments = ["-l", "2", "-s", String(seconds), "-stats", "pid,power", "-pid", String(pid)]
    let out = Pipe()
    top.standardOutput = out
    top.standardError = FileHandle.nullDevice
    guard (try? top.run()) != nil else { return (nil, 0) }
    let data = await Task.detached { out.fileHandleForReading.readDataToEndOfFile() }.value
    let ran = Date().timeIntervalSince(started)
    let text = String(decoding: data, as: UTF8.self)
    guard let header = text.range(of: "PID", options: .backwards) else { return (nil, ran) }
    let power = text[header.upperBound...].split(separator: "\n").dropFirst().lazy.compactMap { row -> Double? in
      let f = row.split(separator: " ")
      return f.count >= 2 && pid_t(f[0]) == pid ? Double(f[1]) : nil
    }.first
    return (power, ran)
  }
}

/// Chromium's "Gemini in Chrome" built-in extension. Dew turns its switch (ApiGlicPrivate) off, so no profile loads it.
private let geminiInChromeID = "admccjkmockfdflocgggjfgdacdodkdf"
