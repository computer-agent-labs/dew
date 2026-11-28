#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import CoreGraphics
import DewCore
import SwiftUI

/// Real input for the whole Mac (another app's) doesn't reach a background Dew. Explicit only: it clicks for real, on an
/// empty stretch of the main display's menu bar (moving the Mac's pointer there, and back after). Not the wallpaper:
/// macOS's "Click wallpaper to reveal desktop" (on by default) would sweep every window on the Mac aside until the next
/// click. An empty stretch of the menu bar opens no menu and changes no app in front. Run it on a test host with no
/// foreground run beside it and nobody using the Mac; it refuses (ENV) while any other Dew runs, and when the menu bar
/// has no empty stretch to click.
final class BackgroundRealInputSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("background-real-input", explicitOnly: true) { s in
      s.summary = "A real click in another app doesn't close a background Dew's open popover (its global monitor hears nothing)."

      // DewPopover's global monitor (a click in another app closes a transient popover) closed a background test's open
      // popover whenever a foreground run beside it clicked anywhere on the Mac (E2EBackgroundGlobalMonitors).
      s.test("a real click in another app leaves a background Dew's open popover open", timeout: 20) { ctx in
        guard E2EBackground.enabled else { try ctx.skip("background mode only") }
        guard CGPreflightPostEventAccess() else { throw E2EEnvBlocked(description: "no event-posting access: can't click for the Mac") }
        let w = try await ctx.testWindow("background real input", foreground: false)
        let anchor = NSView(frame: NSRect(x: 100, y: 300, width: 40, height: 20))
        w.contentView?.addSubview(anchor)
        let popover = DewPopover()
        popover.behavior = .transient
        popover.animates = false
        popover.contentViewController = DewPopoverHostingController(rootView: Text("Background popover").padding(20))
        popover.show(relativeTo: anchor.bounds, of: anchor, side: .bottom)
        ctx.onCleanup { popover.closeNow() }
        try await ctx.waitUntil("the popover shows", timeout: 3) { popover.isShown }

        // Right before the click: no other Dew to reach, and a spot picked with this test's own windows up.
        try Self.refuseBesideAnotherDew()
        let point = try Self.menuBarPoint()
        let heardBefore = E2EBackgroundGlobalMonitors.dropped
        let pointerWas = CGEvent(source: nil)?.location
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
          CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        if let pointerWas {   // the Mac's pointer back where it was
          CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: pointerWas, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        ctx.log("a real click at \(point) (\(Self.ownerName(at: point)))")
        _ = await ctx.poll(timeout: 3) { E2EBackgroundGlobalMonitors.dropped > heardBefore || !popover.isShown }
        await ctx.sleep(0.2)   // a close the click caused has landed
        ctx.expect(popover.isShown, "the background Dew's transient popover is still open after a real click in another app")
        if popover.isShown, E2EBackgroundGlobalMonitors.dropped == heardBefore {
          throw E2EEnvBlocked(description: "the real click reached no global monitor: nothing was tested")
        }
        ctx.log("global monitors heard and dropped \(E2EBackgroundGlobalMonitors.dropped - heardBefore) event(s)")
      }
    }]
  }

  /// Any other Dew running (a foreground run's, another background run's, the person's) would get the click too.
  private static func refuseBesideAnotherDew() throws {
    let me = ProcessInfo.processInfo.processIdentifier
    let others = NSWorkspace.shared.runningApplications.filter { app in
      app.processIdentifier != me && DewWire.isDew(bundleIdentifier: app.bundleIdentifier)
    }
    guard others.isEmpty else {
      let named = others.map { "\($0.bundleIdentifier ?? "?") pid \($0.processIdentifier)" }.joined(separator: ", ")
      throw E2EEnvBlocked(description: "another Dew is running (\(named)): a real click for the whole Mac could reach it")
    }
  }

  /// An empty stretch of the main display's menu bar (Quartz coordinates): accessibility's element there (what the
  /// window server would hand the click) is a menu bar itself, not one of its menus or status items, and not this app's.
  private static func menuBarPoint() throws -> CGPoint {
    guard AXIsProcessTrusted() else { throw E2EEnvBlocked(description: "no accessibility access: can't tell what a click would reach") }
    let bounds = CGDisplayBounds(CGMainDisplayID())
    let me = Bundle.main.bundleIdentifier
    var seen: [String] = []
    for step in 8...24 {
      let point = CGPoint(x: bounds.minX + bounds.width * CGFloat(step) / 32, y: bounds.minY + 6)
      let what = target(at: point)
      if what.role == kAXMenuBarRole as String, what.bundleID != me { return point }
      if seen.count < 4, !seen.contains(what.describe) { seen.append(what.describe) }
    }
    throw E2EEnvBlocked(description: "no empty stretch on the main display's menu bar (found \(seen.joined(separator: ", "))): a click would open something")
  }

  private struct Target { var bundleID: String?; var role: String?; var inWindow: Bool
    var describe: String { "\(bundleID ?? "no app")'s \(role ?? "element")\(inWindow ? " in a window" : "")" }
  }

  private static func target(at point: CGPoint) -> Target {
    var element: AXUIElement?
    guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &element) == .success,
          let element else { return Target(bundleID: nil, role: nil, inWindow: false) }
    var pid: pid_t = 0
    AXUIElementGetPid(element, &pid)
    var role: CFTypeRef?, window: CFTypeRef?
    AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
    let inWindow = AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &window) == .success && window != nil
    return Target(bundleID: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier, role: role as? String, inWindow: inWindow)
  }

  private static func ownerName(at point: CGPoint) -> String { target(at: point).describe }
}
