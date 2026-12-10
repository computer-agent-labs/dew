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
