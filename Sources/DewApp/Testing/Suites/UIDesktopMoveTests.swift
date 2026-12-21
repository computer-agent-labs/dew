#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// A browser window Dew brings to the person's desktop when macOS won't go to its own (`DesktopFollow`'s move: Desktop &
/// Dock's switch off, Dew keeping itself from activating, no switch within `switchWait`) shows its page drawing as it
/// arrives: the page's engine window, off the window while it moves, doesn't leave the page hidden or still meanwhile.
/// An animated page in the main window, the window put on another desktop, Dew told macOS won't switch; screen captures
/// at about 0, 150, 300 and 600 ms after the move starts, and the page's own frames and visibility changes, logged.
extension UISuites {
  func addDesktopMoveTests(_ s: E2ESuite) {
    s.test("desktop: a window Dew moves to the person's desktop shows its page drawing as it comes",
           timeout: 90, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let workspace = try ctx.unwrap(app.library.currentWorkspace, "the main window's workspace")
      let tab = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/comeback/animated.html"), switchToTab: true),
                               "an animated page in the main window")
      ctx.onCleanup { app.actions.removeTab(tab, canUndo: false) }
      try await ctx.waitUntil("the page's engine window on the main window", timeout: 15) {
        NSApp.windows.contains { DewEngineBootstrap.isGhostWindow($0) && $0.isVisible && $0.parent === w }
      }
      let page = try ctx.unwrap(d.e2eBrowser(tabID: tab.id.uuidString), "the page's browser")
      _ = try await ctx.waitForJS(page, "typeof window.__frameStats === 'function' && document.visibilityState === 'visible'", timeout: 10)
      // Its frames and visibility changes, on the wall clock (`Date.now()`), to line up with the move's start here.
      _ = try await ctx.js(page, """
        (() => {
          window.__moveFrames = []; window.__moveVisibility = [];
          const frame = () => { window.__moveFrames.push(Date.now()); if (window.__moveFrames.length > 4000) window.__moveFrames.splice(0, 2000);
                                requestAnimationFrame(frame); };
          requestAnimationFrame(frame);
          document.addEventListener('visibilitychange', () => window.__moveVisibility.push(document.visibilityState + ' ' + Date.now()));
          return 0;
        })()
        """)

      let home = DesktopSpaces.active()
      if DesktopSpaces.other(than: home) == nil, AXIsProcessTrusted() { MissionControlDesktops.addDesktop() }
      guard let away = DesktopSpaces.other(than: home) else { try ctx.envBlocked("a second desktop on this display (one added in Mission Control)") }
      DesktopFollow.switchesOffForTests = true
      ctx.onCleanup {
        DesktopFollow.switchesOffForTests = false
        if DesktopSpaces.desktops(of: w) != [home] { DesktopSpaces.move(w, to: home) }
      }
      DesktopSpaces.move(w, to: away)
      try await ctx.waitUntil("the main window on the other desktop", timeout: 5) { DesktopSpaces.desktops(of: w) == [away] && !w.isOnActiveSpace }
      await ctx.sleep(1)

      let screen = try ctx.unwrap(NSScreen.screens.first, "primary display")
      let start = Date()
      DesktopFollow.go(to: w, engine: app.engine)
      var taken: [String] = []
      for at in [0, 150, 300, 600] {
        let wait = Double(at) / 1000 - Date().timeIntervalSince(start)
        if wait > 0 { await ctx.sleep(wait) }
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        _ = ctx.captureScreen(screen, "desktop-move-\(at)ms")
        let engines = (w.childWindows ?? []).filter { DewEngineBootstrap.isGhostWindow($0) && $0.isVisible }.count
        taken.append("\(at) ms (taken at \(ms)): window on \(DesktopSpaces.desktops(of: w)), \(engines) engine window(s) on it")
      }
      await ctx.sleep(0.9)
      ctx.log("DESKTOP move captures: \(taken.joined(separator: "; "))")

      let began = start.timeIntervalSince1970 * 1000
      let raw = try await ctx.js(page, "JSON.stringify({ frames: window.__moveFrames, visibility: window.__moveVisibility, now: document.visibilityState })")
      guard case let .string(json) = raw, let data = json.data(using: .utf8),
            let record = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        ctx.expect(false, "the page's record read", "\(raw)")
        return
      }
      let frames = ((record["frames"] as? [Double]) ?? []).map { $0 - began }
      let after = frames.filter { $0 >= 0 }
      let gaps = zip(after.dropFirst(), after).map { $0 - $1 }
      let visibility = ((record["visibility"] as? [String]) ?? []).map { entry -> String in
        let parts = entry.split(separator: " ")
        return "\(parts.first ?? "?") at \(parts.last.flatMap { Double($0) }.map { Int($0 - began) } ?? 0) ms"
      }
      let first = after.first.map { Int($0) }
      let inBands = [(0, 150), (150, 300), (300, 600), (600, 1500)].map { band in
        "\(band.0)–\(band.1) ms: \(after.filter { $0 >= Double(band.0) && $0 < Double(band.1) }.count)"
      }
      ctx.log("DESKTOP move page: first frame at \(first.map { "\($0) ms" } ?? "none"), frames \(inBands.joined(separator: ", ")), "
                + "worst gap \(Int(gaps.max() ?? 0)) ms; visibility changes: \(visibility.isEmpty ? "none" : visibility.joined(separator: ", ")); now \(record["now"] ?? "?")")
      ctx.expect(DesktopSpaces.desktops(of: w) == [home], "the window came to the person's desktop", "window on \(DesktopSpaces.desktops(of: w)), the person's \(home)")
      ctx.expect(record["now"] as? String == "visible", "the page is visible to itself after the move")
      ctx.expect(visibility.isEmpty, "the page isn't hidden as its window moves", visibility.joined(separator: ", "))
      ctx.expect(after.contains { $0 >= 150 && $0 < 600 }, "the page keeps drawing as its window moves", inBands.joined(separator: ", "))
      ctx.expect(after.contains { $0 >= 600 && $0 < 1500 }, "the page draws once the window is here", inBands.joined(separator: ", "))
      let engines = (w.childWindows ?? []).filter { DewEngineBootstrap.isGhostWindow($0) && $0.isVisible }
      ctx.expect(!engines.isEmpty && engines.allSatisfy { DesktopSpaces.desktops(of: $0) == [home] }, "the page's engine window is on the window's desktop",
                 "engine windows on \(engines.map { DesktopSpaces.desktops(of: $0) })")
    }
  }
}

extension E2EContext {
  /// Every shown engine window of `window`'s pages is on `window`'s desktop: one left on another (a page attached to it
  /// from there) holds back that page's dialogs (Chromium's `OrderChildren`) and is Dew's window on that desktop. Waits a
  /// moment for one still being attached. Nothing to check on the mock engine.
  func expectEngineWindowsOnDesktop(of window: NSWindow, _ label: String) async {
    if runner.engineIsMock { return }
    @MainActor func shown() -> [NSWindow] { (window.childWindows ?? []).filter { DewEngineBootstrap.isGhostWindow($0) && $0.isVisible } }
    let on = DesktopSpaces.desktops(of: window)
    _ = await poll(timeout: 2) { !shown().isEmpty && shown().allSatisfy { DesktopSpaces.desktops(of: $0) == on } }
    let at = shown().map { DesktopSpaces.desktops(of: $0) }
    log("\(label): window on \(on), its engine windows on \(at)")
    expect(!at.isEmpty && at.allSatisfy { $0 == on }, "\(label): the page's engine window is on its window's desktop",
           "window on \(on), engine windows on \(at)")
  }
}
