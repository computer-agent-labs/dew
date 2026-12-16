#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit

/// A plain window of another app over `rect` (AppKit's screen points), in front: `osascript` running a script that makes
/// one window and asks for the front until it has it, as switching to another app does. Closed with the test.
@MainActor
final class E2EOtherAppWindow {
  private let process = Process()

  init(_ ctx: E2EContext, _ rect: NSRect) async throws {
    let script = """
      ObjC.import('Cocoa');
      const app = $.NSApplication.sharedApplication;
      app.setActivationPolicy(0);
      const w = $.NSWindow.alloc.initWithContentRectStyleMaskBackingDefer(
        $.NSMakeRect(\(rect.minX), \(rect.minY), \(rect.width), \(rect.height)), 0, 2, false);
      w.backgroundColor = $.NSColor.colorWithSRGBRedGreenBlueAlpha(0.2, 0.45, 0.55, 1);
      w.makeKeyAndOrderFront(null);
      let asked = false;
      for (let turns = 0; ; turns++) {
        if (!asked && turns < 40) {
          if (app.isActive) { asked = true; } else { app.activateIgnoringOtherApps(true); w.makeKeyAndOrderFront(null); }
        }
        $.NSRunLoop.currentRunLoop.runUntilDate($.NSDate.dateWithTimeIntervalSinceNow(0.05));
      }
      """
    process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    process.arguments = ["-l", "JavaScript", "-e", script]
    try process.run()
    let process = self.process
    ctx.onCleanup { if process.isRunning { process.terminate() } }
    // macOS hands the front over only when the app in front lets it: Dew lets the script's app have it, and as a last
    // resort steps back itself.
    let pid = process.processIdentifier
    let yielded = await ctx.poll(timeout: 3, interval: 0.2) {
      if NSApp.isActive, let other = NSRunningApplication(processIdentifier: pid) { NSApp.yieldActivation(to: other) }
      return !NSApp.isActive
    }
    if !yielded { NSApp.deactivate() }
    try await ctx.waitUntil("the other app in front", timeout: 5) { !NSApp.isActive }
  }

  func close() {
    if process.isRunning { process.terminate() }
  }
}

/// Another app's window in macOS full screen, on a Space of its own that macOS switches to: an AppleScript applet made
/// for the test (a real app, so its window may go full screen), in front once it's there. Quit when the test ends, and on
/// its own after 2 minutes. Its full screen is on the main display: a test waiting for the browser window to leave the
/// active Space expects that window there too.
@MainActor
final class E2EOtherAppFullScreen {
  private let applet: URL
  /// What the applet last said about itself (each idle tick): in front, full screen, its window key.
  private let statePath: String
  /// Written to have the applet leave full screen and enter it again (`waitForFullScreen`).
  private let retryPath: String

  /// - Parameter window: its window opens on that window's display, whose Space then switches to its full screen
  ///   (displays have Spaces of their own: on another display, that window's Space never changes).
  init(_ ctx: E2EContext, on window: NSWindow? = nil) async throws {
    let frame = (window?.screen ?? NSScreen.screens.first)?.frame ?? .zero
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dew-e2e-full-screen-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let source = dir.appendingPathComponent("full-screen.js")
    statePath = dir.appendingPathComponent("state.txt").path
    retryPath = dir.appendingPathComponent("retry").path
    // Full screen once it's the app in front (macOS hands it the front only when the app in front lets it: Dew does,
    // below), asked from its idle handler until then. It quits itself after 2 minutes, should the test's own cleanup
    // never come (the test process gone).
    try """
      ObjC.import('Cocoa');
      const started = Date.now();
      let w = null, asked = false, askedAt = -1, fullAt = -1, again = false, retries = 0, inFront = 0;
      function run() {
        const app = $.NSApplication.sharedApplication;
        w = $.NSWindow.alloc.initWithContentRectStyleMaskBackingDefer($.NSMakeRect(\(frame.minX + 100), \(frame.minY + 100), 600, 400), 15, 2, false);
        w.collectionBehavior = 128;
        w.backgroundColor = $.NSColor.colorWithSRGBRedGreenBlueAlpha(0.2, 0.45, 0.55, 1);
        w.makeKeyAndOrderFront(null);
        app.activateIgnoringOtherApps(true);
      }
      function idle() {
        const app = $.NSApplication.sharedApplication;
        if (Date.now() - started > 120000) { app.terminate(null); return 1; }
        const fm = $.NSFileManager.defaultManager;
        if (w && fm.fileExistsAtPath('\(retryPath)')) {
          fm.removeItemAtPathError('\(retryPath)', null);
          if ((w.styleMask & 16384) != 0) { w.toggleFullScreen(null); again = true; return 1; }
        }
        if (w && again && (w.styleMask & 16384) == 0) { again = false; retries++; w.toggleFullScreen(null); }
        if (w && !asked) {
          // Asked once it has been in front for two ticks: asked at once, as the app started, macOS put the window in
          // full screen without moving to its Space.
          if (app.isActive && ++inFront >= 2) { asked = true; askedAt = Date.now() - started; w.toggleFullScreen(null); }
          else { app.activateIgnoringOtherApps(true); w.makeKeyAndOrderFront(null); }
        }
        if (w) {
          const fs = (w.styleMask & 16384) != 0;
          if (fs && fullAt < 0) fullAt = Date.now() - started;
          $('at ' + (Date.now() - started) + ' ms: active ' + app.isActive + ', full screen asked at ' + askedAt + ' ms, on at ' + fullAt + ' ms, retries ' + retries + ', key ' + w.isKeyWindow + ', on the active Space ' + w.isOnActiveSpace + ', on the display at ' + (w.screen ? w.screen.frame.origin.x + ',' + w.screen.frame.origin.y : 'none'))
            .writeToFileAtomicallyEncodingError('\(statePath)', true, 4, null);
        }
        return 1;
      }
      """.write(to: source, atomically: true, encoding: .utf8)
    applet = dir.appendingPathComponent("E2E Full Screen.app")
    for (tool, args) in [("/usr/bin/osacompile", ["-l", "JavaScript", "-s", "-o", applet.path, source.path]),
                         ("/usr/bin/open", ["-n", applet.path])] {
      let p = Process()
      p.executableURL = URL(fileURLWithPath: tool)
      p.arguments = args
      try p.run()
      p.waitUntilExit()
      guard p.terminationStatus == 0 else { throw E2EFailure(description: "\(tool) exited \(p.terminationStatus)") }
    }
    let applet = self.applet
    // Dew lets it have the front (as `E2EOtherAppWindow` does).
    _ = await ctx.poll(timeout: 5, interval: 0.2) {
      let mine = NSWorkspace.shared.runningApplications.first { $0.bundleURL?.standardizedFileURL == applet.standardizedFileURL }
      if NSApp.isActive, let mine { NSApp.yieldActivation(to: mine) }
      return !NSApp.isActive && mine?.isActive == true
    }
    ctx.onCleanup {
      for app in NSWorkspace.shared.runningApplications where app.bundleURL?.standardizedFileURL == applet.standardizedFileURL {
        app.forceTerminate()
      }
      try? FileManager.default.removeItem(at: dir)
    }
  }

  /// Waits until its full screen is in front: Dew in the back and `window` (Dew's) off the active Space. On a busy test
  /// Mac macOS has left the applet in full screen without moving to its Space: after 12 s the applet leaves full screen and
  /// enters it again, and if the Space still doesn't come, with Dew in the back and the applet in front, the test is ENV
  /// (its premise didn't happen). Anything else is a failure: Dew in front again (it took the front back), or the applet
  /// never in full screen at all. Either says what the applet last said.
  /// Another app in front (not `NSApp.isActive`: a floating video that is a non-activating panel makes that true with
  /// another app in front while it has the keyboard).
  private static var othersInFront: Bool { NSWorkspace.shared.frontmostApplication != NSRunningApplication.current }

  /// Dew's side, for a Space that didn't switch: the displays its window and its key window are on (displays have Spaces
  /// of their own, and macOS puts the applet's window on the display it takes to be in use).
  @MainActor private static func dew(_ window: NSWindow) -> String {
    func at(_ w: NSWindow?) -> String { w?.screen.map { "\(Int($0.frame.minX)),\(Int($0.frame.minY))" } ?? "none" }
    let key = NSApp.keyWindow
    return "Dew's window on the display at \(at(window)), its key window \(key.map { NSStringFromClass(type(of: $0)) } ?? "none") at \(at(key)), " +
      "the menu bar's display at \(NSScreen.main.map { "\(Int($0.frame.minX)),\(Int($0.frame.minY))" } ?? "none")"
  }

  func waitForFullScreen(_ ctx: E2EContext, away window: NSWindow, timeout: TimeInterval = 30) async throws {
    if await ctx.poll(timeout: 12, interval: 0.2, { Self.othersInFront && !window.isOnActiveSpace }) { return }
    // The applet in full screen and the Space never switched: out of full screen and in again, once.
    let first = (try? String(contentsOfFile: statePath, encoding: .utf8)) ?? "nothing"
    ctx.log("the other app's full screen isn't in front after 12 s (the applet said: \(first)): out of it and in again")
    FileManager.default.createFile(atPath: retryPath, contents: Data())
    let there = await ctx.poll(timeout: max(timeout - 12, 5), interval: 0.2) { Self.othersInFront && !window.isOnActiveSpace }
    guard !there else { return }
    let said = (try? String(contentsOfFile: statePath, encoding: .utf8)) ?? "nothing"
    // The applet went full screen and in front, Dew in the back, and macOS never moved to its Space (seen on a busy test
    // Mac, retry included): the test's premise didn't happen, which says nothing about Dew. Dew in front again (its
    // float or window taking the front back) is a failure.
    if !NSApp.isActive, said.contains("active true"), said.contains("on at "), !said.contains("on at -1 ms") {
      try ctx.envBlocked("macOS didn't switch to the other app's full-screen Space within \(Int(timeout)) s (Dew's window still " +
                         "on the active Space; the applet said: \(said); \(Self.dew(window)))")
    }
    try ctx.fail("another app's window in full screen, on a Space of its own: not within \(Int(timeout)) s (Dew active " +
                 "\(NSApp.isActive), its window on the active Space \(window.isOnActiveSpace); the applet said: \(said))")
  }

  /// Quits it: macOS leaves its full-screen Space.
  func close() {
    for app in NSWorkspace.shared.runningApplications where app.bundleURL?.standardizedFileURL == applet.standardizedFileURL {
      app.forceTerminate()
    }
  }
}
