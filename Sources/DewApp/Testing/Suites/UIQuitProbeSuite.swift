#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Diagnostics (explicit only): HTML fullscreen → Esc → one ⌘Q at a swept delay after the page's
/// fullscreen window was let go (or, with `--probe-wait-exit`, after it closed), repeated. Records what the keyboard
/// pipeline saw: key events posted during the window's exit animation are dropped by AppKit or dispatched without the
/// local monitors.
final class UIQuitProbeSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("uiprobe-quit", explicitOnly: true) { s in
      s.test("html fullscreen → ⌘Q, repeated", timeout: 600, requires: [.shellDriver, .commandDriver, .foreground, .fixtures, .realEngine]) { ctx in
        let (d, w) = try await ctx.shell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let t = try await ctx.workspace(d, "QuitProbe", tree: [("A", [])])
        try await ctx.clickRow(d, w, t.order[0])
        let b = try await ctx.readyBrowser(d, w, t.order[0], fixtureReady: false)
        var seen: [String] = []
        let tap = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { e in
          let t = String(format: "%.3f", ProcessInfo.processInfo.systemUptime)
          seen.append("\(t) \(e.type == .keyDown ? "down" : e.type == .keyUp ? "up" : "flags") \(e.type == .flagsChanged ? "" : (e.charactersIgnoringModifiers ?? "")) mods=\(e.modifierFlags.intersection(.deviceIndependentFlagsMask).rawValue) win=\(e.windowNumber) evwin=\(e.window.map { String(describing: type(of: $0)) } ?? "nil")")
          return e
        }
        ctx.onCleanup { if let tap { NSEvent.removeMonitor(tap) } }
        var failures = 0
        let delays: [Double] = ProcessInfo.processInfo.arguments.contains("--probe-wait-exit")
          ? Array(repeating: -1, count: 20)
          : [0, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 1.0, 1.3, 0, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 1.0, 1.3]
        for (i, delay) in delays.enumerated() {
          let round = i + 1
          try await ctx.loadFixture(b, "/media/fullscreen.html", ready: "window.__ready === true || !!document.querySelector('#enter')")
          await E2EInput.click(at: try await ctx.windowPoint(for: "#enter", handle: b), in: w)
          try await ctx.waitUntil("page fullscreen", timeout: 5) { b.state.isFullscreen }
          try await ctx.waitUntil("fullscreen window in full screen", timeout: 5) {
            d.e2eHTMLFullscreenWindow(tabID: t.order[0])?.styleMask.contains(.fullScreen) == true
          }
          let fw = try ctx.unwrap(d.e2eHTMLFullscreenWindow(tabID: t.order[0]), "fullscreen window")
          await ctx.sleep(0.8)
          var didExit = false
          let exitObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: fw, queue: .main) { _ in
            MainActor.assumeIsolated { didExit = true }
          }
          defer { NotificationCenter.default.removeObserver(exitObserver) }
          await E2EInput.press(.escape, in: fw)
          try await ctx.waitUntil("Esc leaves page fullscreen", timeout: 5) { !b.state.isFullscreen }
          let tExitModel = ProcessInfo.processInfo.systemUptime
          try await ctx.waitUntil("fullscreen window let go", timeout: 6) { d.e2eHTMLFullscreenWindow(tabID: t.order[0]) == nil }
          let tExitWindow = ProcessInfo.processInfo.systemUptime
          if delay < 0 {
            // The test fix: keys only once the fullscreen window is gone and the browser window's Space is back.
            try await ctx.waitUntil("fullscreen window closed", timeout: 5, poll: 0.005) { didExit }
          } else {
            await ctx.sleep(delay)
          }
          let w2 = w

          seen.removeAll()
          let downsBefore = system.monitor.observedKeyDowns
          let snap = system.resolver.snapshot(for: w2)
          let state = "key=\(NSApp.keyWindow.map { String(describing: type(of: $0)) } ?? "nil") active=\(NSApp.isActive) fr=\(w2.firstResponder.map { String(describing: type(of: $0)) } ?? "nil") snapshot=\(snap.window) htmlFS=\(!app.htmlFullscreenTabs.isEmpty) styleFS=\(w2.styleMask.contains(.fullScreen)) modal=\(String(describing: system.env.modals.modal)) onActiveSpace=\(w2.isOnActiveSpace) occl=\(w2.occlusionState.contains(.visible))"
          let tPress = ProcessInfo.processInfo.systemUptime
          await E2EInput.press("q", modifiers: .command, in: w2)
          let shown = await ctx.poll(timeout: 2, interval: 0.01) { d.e2ePresentedModalIDs().contains { $0.contains("Quitting") } }
          let downsAfter = system.monitor.observedKeyDowns
          let missed = system.monitor.missedByMonitors
          if !shown { failures += 1 }
          ctx.log(String(format: "round %d (delay %.1f): shown=%@ monitor keyDowns +%d (missed by monitors so far %d); exit model→window %.0f ms, window→press %.0f ms; %@", round, delay, shown ? "yes" : "NO",
                         downsAfter - downsBefore, missed, (tExitWindow - tExitModel) * 1000, (tPress - tExitWindow) * 1000, state))
          if !shown {
            for line in seen { ctx.log("    event \(line)") }
            ctx.log("    after: key=\(NSApp.keyWindow.map { String(describing: type(of: $0)) } ?? "nil") modals=\(d.e2ePresentedModalIDs()) snapshot=\(system.resolver.snapshot(for: w2).window)")
          }
          await ctx.sleep(1.4)   // let the notice dismiss / the hold timer expire
          try await ctx.env.ensureForeground(w)
        }
        ctx.metric("probe.quit_notice_missing", Double(failures), unit: "count")
        ctx.expectEqual(failures, 0, "every ⌘Q after leaving HTML fullscreen showed the notice")
      }
    }]
  }
}
