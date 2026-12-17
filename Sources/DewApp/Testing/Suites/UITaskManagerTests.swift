#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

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
      ctx.expect(list.rows.contains { $0.label == "Extension: Dew E2E Probe" && $0.endTarget != nil }, "the test extension, by its name, can end")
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
        let top = await Self.topPower(pid, seconds: 4)
        let ours = energy.rates(ProcessCensus.current(), at: Date())?[pid]
        _ = try await ctx.js(browser, "(clearInterval(window.__busy), 1)")
        if let ours { ctx.metric("task_manager.energy_impact.busy_page", ours, unit: "count") }
        if let top { ctx.metric("task_manager.top_power.busy_page", top, unit: "count") }
        ctx.log("busy page: Energy Impact \(ours.map { String(format: "%.1f", $0) } ?? "?"), top's POWER \(top.map { String(format: "%.1f", $0) } ?? "?")")
        if let ours, let top, top > 5 {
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
        let row = try ctx.unwrap(manager.list?.rows.first { $0.label == "Extension: Dew E2E Probe" }, "its row")
        let pid = try ctx.unwrap(row.endablePID, "its process")
        let id = try ctx.unwrap(row.extensionID, "its id")
        manager.select([row.id])
        manager.endPicked()
        try await ctx.waitUntil("its process gone", timeout: 5) { !ClosedWindowMemory.isRunning(pid) }
        let controller = try ctx.unwrap(app.services.extensions?.controller, "extensions")
        let script = "chrome.developerPrivate.getExtensionInfo(\(String(reflecting: id))).then(i => i.state)"
        var state = ""
        for _ in 0..<20 {
          state = (try? await controller.evaluateInManagementPage(script)) ?? ""
          if state.contains("ENABLED") { break }
          await ctx.sleep(0.5)
        }
        ctx.expect(state.contains("ENABLED"), "enabled, not stopped", state)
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
      ctx.expectEqual(crashes, 0, "no page crash counted")
    }
  }

  /// `top`'s POWER (Activity Monitor's Energy Impact) for `pid` over `seconds`: its second sample.
  @MainActor static func topPower(_ pid: pid_t, seconds: Int) async -> Double? {
    let top = Process()
    top.executableURL = URL(fileURLWithPath: "/usr/bin/top")
    top.arguments = ["-l", "2", "-s", String(seconds), "-stats", "pid,power", "-pid", String(pid)]
    let out = Pipe()
    top.standardOutput = out
    top.standardError = FileHandle.nullDevice
    guard (try? top.run()) != nil else { return nil }
    let data = await Task.detached { out.fileHandleForReading.readDataToEndOfFile() }.value
    let text = String(decoding: data, as: UTF8.self)
    guard let header = text.range(of: "PID", options: .backwards) else { return nil }
    return text[header.upperBound...].split(separator: "\n").dropFirst().lazy.compactMap { row -> Double? in
      let f = row.split(separator: " ")
      return f.count >= 2 && pid_t(f[0]) == pid ? Double(f[1]) : nil
    }.first
  }
}
