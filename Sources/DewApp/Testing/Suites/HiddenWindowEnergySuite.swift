#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// What Dew costs while its window stays out of sight: minimized, or Dew hidden (⌘H). With one page in front, and with
/// a main page and a side page, the window goes out of sight 10 s after the page is ready and stays so for 2 minutes:
/// Dew's energy as macOS bills it (`ri_energy_nj`, all of Dew's processes), the energy impact `top` reports for them, CPU
/// time per minute (all of Dew, and the browser process alone) and wakeups per second. Explicit only: a comparison
/// between two builds, run exclusive.
private enum OutOfSight: String { case minimized, hidden }

final class HiddenWindowEnergySuites: E2ESuiteProvider {
  /// Each case's measured stretch, `DEW_HIDDEN_ENERGY_SECONDS` (default 120).
  static let window = Double(ProcessInfo.processInfo.environment["DEW_HIDDEN_ENERGY_SECONDS"] ?? "") ?? 120
  /// Four cases of the stretch, each 10 s after its page and set-up, and the profile pass: room to spare.
  static let timeout = 4 * (window + 40) + 180

  override func suites() -> [E2ESuite] {
    [E2ESuite("hidden-energy", explicitOnly: true) { s in
      s.summary = "Energy, CPU and wakeups while the window is minimized or Dew hidden, one page and a page with a side page."
      s.test("out of sight: one page and a split, minimized and hidden, 2 minutes each", timeout: Self.timeout,
             requires: [.shellDriver, .fixtures, .realEngine, .foreground]) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let window = Self.window
        let url = try ctx.fixture("/tab", ["n": "energy-main"])
        let t = try await ctx.workspace(d, "Out of sight", tree: [("page", [])], urls: [url])
        let id = try ctx.unwrap(t["page"], "page")
        let main = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "page tab")
        try await ctx.clickRow(d, w, id)
        _ = try await ctx.readyBrowser(d, w, id)
        let ws = try ctx.unwrap(main.workspace, "workspace")
        // The workspace's side page, as the shell perf rig makes it: shown in the split once, then the split closed.
        let side = try ctx.unwrap(app.actions.createTab(in: ws, url: try ctx.fixture("/tab", ["n": "energy-side"]),
                                                        switchToTab: true, displayInSideView: true), "side page")
        app.effects.setSplitScreen(open: true)
        try await ctx.waitUntil("the side page shows", timeout: 15) {
          guard let b = app.runtime.browser(for: side) else { return false }
          return b.view.window === w && !b.state.isLoading
        }
        try ctx.require(ws.secondaryTab === side, "the side page is the workspace's side page")
        app.effects.setSplitScreen(open: false)
        try await ctx.clickRow(d, w, id)
        _ = try await ctx.readyBrowser(d, w, id)
        ctx.onCleanup {
          if NSApp.isHidden { NSApp.unhideWithoutActivation() }
          if w.isMiniaturized { w.deminiaturize(nil) }
          app.effects.setSplitScreen(open: false)
        }

        // `top`'s energy impact for these processes, averaged over `seconds` (its second sample).
        @MainActor func topPower(_ pids: [pid_t], seconds: Int) async -> Double? {
          let top = Process()
          top.executableURL = URL(fileURLWithPath: "/usr/bin/top")
          top.arguments = ["-l", "2", "-s", String(seconds), "-stats", "pid,power"] + pids.flatMap { ["-pid", String($0)] }
          let out = Pipe()
          top.standardOutput = out
          top.standardError = FileHandle.nullDevice
          guard (try? top.run()) != nil else { return nil }
          let data = await Task.detached { out.fileHandleForReading.readDataToEndOfFile() }.value
          let text = String(decoding: data, as: UTF8.self)
          // The second sample's rows: after the last "PID" header.
          guard let header = text.range(of: "PID", options: .backwards) else { return nil }
          let rows = text[header.upperBound...].split(separator: "\n").dropFirst()
          let values = rows.compactMap { row -> Double? in
            let f = row.split(separator: " ")
            return f.count >= 2 && pids.contains(pid_t(f[0]) ?? -1) ? Double(f[1]) : nil
          }
          return values.isEmpty ? nil : values.reduce(0, +)
        }

        // Each case's wall-clock window and Dew's processes, to match samples taken outside the app (powermetrics).
        var windows: [[String: Any]] = []
        for split in [false, true] {
          for out in [OutOfSight.minimized, .hidden] {
            let name = "\(split ? "split" : "page").\(out.rawValue)"
            app.effects.setSplitScreen(open: split)
            if split {
              try await ctx.waitUntil("the side page shows", timeout: 15) {
                guard let b = app.runtime.browser(for: side) else { return false }
                return b.view.window === w && !b.state.isLoading
              }
            }
            _ = try await ctx.readyBrowser(d, w, id)
            await ctx.sleep(10)
            switch out {
            case .minimized:
              w.miniaturize(nil)
              try await ctx.waitUntil("the window is minimized", timeout: 5) { w.isMiniaturized }
            case .hidden:
              NSApp.hide(nil)
              try await ctx.waitUntil("Dew is hidden", timeout: 5) { NSApp.isHidden }
            }
            let start = Date().timeIntervalSince1970
            let tree0 = ShellPerfResources.tree()
            let power = await topPower(Array(tree0.procs.keys.map(\.pid)), seconds: Int(window))
            let tree1 = ShellPerfResources.tree()
            let delta = ShellPerfResources.delta(tree0, tree1)
            windows.append(["case": name, "start": start, "end": Date().timeIntervalSince1970,
                            "pids": tree1.procs.map { ["pid": Int($0.key.pid), "class": $0.value.cls] }])
            let minutes = delta.seconds / 60
            ctx.metric("hidden_energy.\(name).seconds", delta.seconds, unit: "s")
            ctx.metric("hidden_energy.\(name).cpu_ms_per_min", delta.totalCPUms / minutes, unit: "ms")
            ctx.metric("hidden_energy.\(name).main_cpu_ms_per_min", (delta.cpuMs["main"] ?? 0) / minutes, unit: "ms")
            if let mj = delta.totalEnergyMJ { ctx.metric("hidden_energy.\(name).energy_mj_per_min", mj / minutes, unit: "mJ") }
            if let mj = delta.energyMJ["main"] { ctx.metric("hidden_energy.\(name).main_energy_mj_per_min", mj / minutes, unit: "mJ") }
            ctx.metric("hidden_energy.\(name).wakeups_per_s",
                       delta.wakeups.filter { $0.key != "sampler" }.values.reduce(0, +) / delta.seconds, unit: "count")
            ctx.metric("hidden_energy.\(name).main_wakeups_per_s", (delta.wakeups["main"] ?? 0) / delta.seconds, unit: "count")
            if let power { ctx.metric("hidden_energy.\(name).energy_impact", power, unit: "count") }
            ctx.log("\(name): \(String(format: "%.0f", delta.totalCPUms / minutes)) ms CPU/min, " +
                    "\(String(format: "%.0f", (delta.totalEnergyMJ ?? 0) / minutes)) mJ/min, impact \(power.map { String(format: "%.1f", $0) } ?? "?"), " +
                    "\(String(format: "%.0f", delta.wakeups.filter { $0.key != "sampler" }.values.reduce(0, +) / delta.seconds)) wakeups/s")
            switch out {
            case .minimized:
              w.deminiaturize(nil)
              try await ctx.waitUntil("the window is back", timeout: 5) { !w.isMiniaturized && w.isVisible }
            case .hidden:
              NSApp.unhideWithoutActivation()
              try await ctx.waitUntil("Dew shows again", timeout: 5) { !NSApp.isHidden && w.isVisible }
              AppActivation.activate(ignoringOtherApps: true)
            }
          }
        }
        ctx.attachJSON(windows, name: "windows")

        // With DEW_HIDDEN_ENERGY_PROFILE=1: one page minimized again, and each of Dew's processes sampled for 10 s
        // (`sample`: which threads run and where), after the measured cases so it costs none of them.
        if ProcessInfo.processInfo.environment["DEW_HIDDEN_ENERGY_PROFILE"] == "1" {
          app.effects.setSplitScreen(open: false)
          _ = try await ctx.readyBrowser(d, w, id)
          await ctx.sleep(10)
          w.miniaturize(nil)
          try await ctx.waitUntil("the window is minimized", timeout: 5) { w.isMiniaturized }
          await ctx.sleep(10)
          let procs = ShellPerfResources.tree().procs.filter { $0.value.cls != "sampler" }
          let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hidden-energy-samples-\(getpid())")
          try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
          let runs: [(Process, URL)] = procs.compactMap { key, proc in
            let file = dir.appendingPathComponent("sample-\(proc.cls)-\(key.pid).txt")
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
            p.arguments = [String(key.pid), "10", "-mayDie", "-file", file.path]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            return (try? p.run()) != nil ? (p, file) : nil
          }
          await Task.detached { for (p, _) in runs { p.waitUntilExit() } }.value
          for (_, file) in runs {
            if let data = try? Data(contentsOf: file) { _ = ctx.attach(data, name: file.lastPathComponent) }
          }
          ctx.log("profile: sampled \(runs.count) processes")
          w.deminiaturize(nil)
          try await ctx.waitUntil("the window is back", timeout: 5) { !w.isMiniaturized && w.isVisible }
        }
      }
    }]
  }
}
