#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Background services the window doesn't show start after its first frame is committed
/// (`LaunchAfterShow.service`; launch split 2026-11-15: services made → window controller start ~79 ms, all in the
/// launch's turn): sync's build and the backend's start, Hindsight's watch, the services' timers and watches, the crash
/// look, the Dock icon. They're queued before the window's own later steps, in their old order.
/// `DEW_SERVICES_SAME_TURN=1` (and `DEW_AFTER_SHOW_SAME_TURN=1` or `DEW_LAUNCH_FRAME_OLD=1`, the lane's ladder) starts
/// them in place, before the window is made, which this test expects to see in that arm.
extension UISuites {
  func addLaunchServicesTests(_ s: E2ESuite) {
    /// The services' steps, in the order they started before.
    var order = ["services.sync", "services.backend", "services.analytics", "services.creditWaits", "services.hindsight",
                 "services.suspension", "services.developer", "services.flightRecorder", "services.memoryWatch", "services.agentSweep", "services.connectivity",
                 "services.historyIndex", "services.fonts", "services.crashLook",
                 "services.dockIcon", "services.missionControl"]
    if QuickSearchHotKey.isEnabled { order.append("services.quickSearchHotKey") }
    /// The window's steps kept in the turn (they run before the commit, so they're reported first).
    let windowInTurn: Set<String> = ["userCommands", "activate", "pendingURLs"]

    // In front: the order checked is a launch that shows its window in front; a background launch defers differently.
    s.test("services after first frame: the background services started, once, in their old order, and did their part",
           timeout: 30, requires: [.shellDriver, .foreground]) { ctx in
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let services = try ctx.unwrap(delegate.services, "services")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let report = try ctx.unwrap(LaunchAfterShow.launch, "the launch's later steps ran")
      ctx.log("steps: " + report.steps.map { "\($0.name) \(String(format: "%.1f", $0.ms)) ms" }.joined(separator: ", "))
      let plain = report.steps.map {
        $0.name.replacingOccurrences(of: " (in place)", with: "").replacingOccurrences(of: " (in the turn)", with: "")
      }
      let started = plain.filter { $0.hasPrefix("services.") }
      ctx.expectEqual(started, order, "every service started once, in the old order")
      let serviceSteps = report.steps.filter { $0.name.hasPrefix("services.") }
      if LaunchAfterShow.servicesSameTurn {
        ctx.expect(serviceSteps.allSatisfy { $0.name.hasSuffix(" (in place)") }, "kill switch: they started in place")
        ctx.expectEqual(Array(plain.prefix(order.count)), order, "kill switch: before any of the window's steps")
      } else {
        ctx.expect(report.deferred && report.trigger == .commit, "after the first commit", report.trigger?.rawValue ?? "none")
        ctx.expect(serviceSteps.allSatisfy { !$0.name.contains("(in") }, "none started in the launch's turn")
        // After the window's in-turn steps (run before the commit), before its other later steps (queued after them).
        let windowSteps = plain.filter { !$0.hasPrefix("services.") }
        let firstService = plain.firstIndex(of: order[0]) ?? -1
        let lastService = plain.lastIndex(of: order[order.count - 1]) ?? -1
        let inTurnIndices = plain.indices.filter { windowInTurn.contains(plain[$0]) }
        let laterIndices = plain.indices.filter { !plain[$0].hasPrefix("services.") && !windowInTurn.contains(plain[$0]) }
        ctx.expect(inTurnIndices.allSatisfy { $0 < firstService }, "after the window's in-turn steps", windowSteps.joined(separator: ","))
        ctx.expect(laterIndices.allSatisfy { $0 > lastService }, "before the window's other later steps", windowSteps.joined(separator: ","))
      }
      // What each one is for.
      ctx.expect(app.backend?.sync != nil && services.liveSync != nil, "sync: built (sync and live sync)")
      ctx.expect(app.backend?.isStarted == true, "backend: started (check-in, reports, models)")
      ctx.expect(services.hindsight?.started == true, "Hindsight: started (watching, or its offer clock)")
      let parts = services.backgroundStarted
      ctx.expect(parts.suspension, "the suspension pass is scheduled")
      ctx.expect(parts.flightRecorder, "the flight recorder started (or is off)")
      ctx.expect(parts.memoryWatch, "the memory watch started")
      ctx.expect(parts.connectivity, "the connection watch started")
      ctx.expect(delegate.crashLookStarted, "the previous run's crash look started")
      ctx.expect(AppIconController.shared.followsMacMode, "the Dock icon has the pick and follows the Mac's mode")
      if QuickSearchHotKey.isEnabled {
        ctx.expect(delegate.quickSearchHotKey != nil, "the global Quick Search hotkey started")
      }
    }
  }
}
