import AppKit
import DewCore
import SwiftUI

/// Dew's popovers over dense text, light and dark: Workspace Settings
/// (beside the sidebar's title), the sidebar's create menu (over the sidebar, from its corner "+") and the agents panel
/// (the menu-bar item's, shown here from the window: test launches have no menu-bar item). Each is captured with a block of
/// black-on-white lines under it, then closed with Esc or a click outside. The captures are the proof; nothing reads
/// them. Runs on today's app and with our glass alike.
extension UISuites {
  func addPopoverGlassTests(_ s: E2ESuite) {
    s.test("popover glass: Workspace Settings, the create menu and the agents panel over dense text, light and dark; a click outside or Esc closes each",
           requires: [.shellDriver, .captures, .fixtures, .foreground]) { ctx in
      if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let previousScheme = app.preferences.colorScheme
      defer { app.colorScheme = previousScheme }
      try workspaceRowOn(ctx, app)
      let tree = try await ctx.workspace(d, "Popover glass", tree: [("a", [])])
      let ws = try ctx.unwrap(UUID(uuidString: tree.ws).flatMap { app.library.workspace(withID: $0) }, "workspace")
      ctx.onCleanup { ws.liveState.editingAttribute = nil }
      try await ctx.env.ensureForeground(w)
      let content = try ctx.unwrap(w.contentView, "content view")
      ctx.log("glass build: \(PopoverGlassProbe.build)")

      @MainActor func popoverWindow(_ id: String) -> NSWindow? {
        NSApp.windows.first { $0 !== w && $0.isVisible && E2EViewFrames.frame(id, in: $0) != nil }
      }
      /// Lines under the popover's whole window, captured, then taken away.
      @MainActor func shoot(_ popover: NSWindow, _ name: String) async {
        let under = PopoverGlassText(frame: content.convert(w.convertFromScreen(popover.frame), from: nil).intersection(content.bounds))
        content.addSubview(under, positioned: .above, relativeTo: nil)
        await ctx.sleep(0.6)
        ctx.log("\(name): popover \(type(of: popover)) frame \(NSStringFromRect(popover.frame)) opaque \(popover.isOpaque) key \(popover.isKeyWindow) role \(popover.accessibilityRole()?.rawValue ?? "-")")
        _ = ctx.capture(popover, "popover-\(name)")
        _ = ctx.capture(w, "popover-\(name)-window")
        // The popover over the window, as WindowServer composes the two (a capture of one window alone doesn't hold what's
        // behind it): only when the run asks (`DEW_E2E_POPOVER_COMPOSITE=1`).
        // Its other child windows too (our popover's shadow is a window of its own, under it).
        let others = (w.childWindows ?? []).filter { $0 !== popover && $0.isVisible && $0.frame.intersects(popover.frame) }
        let order = NSApp.orderedWindows.map(\.windowNumber)
        for other in others {
          ctx.log("\(name): beside it \(type(of: other)) #\(other.windowNumber) frame \(NSStringFromRect(other.frame)) alpha \(other.alphaValue) visible \(other.isVisible) onScreen \(other.occlusionState.contains(.visible)) clickThrough \(other.ignoresMouseEvents) level \(other.level.rawValue) z \(order.firstIndex(of: other.windowNumber) ?? -1) (popover z \(order.firstIndex(of: popover.windowNumber) ?? -1), window z \(order.firstIndex(of: w.windowNumber) ?? -1))")
          _ = ctx.capture(other, "popover-\(name)-beside-\(other.windowNumber)")
        }
        if let both = PopoverGlassProbe.composite([popover] + others + [w]), let png = E2ECapture.pngData(both) {
          _ = ctx.attach(png, name: "popover-\(name)-composite.png")
          ctx.log("\(name): composite \(both.width)×\(both.height), popover \(NSStringFromRect(popover.frame)), window \(NSStringFromRect(w.frame))")
        }
        if E2ECapture.screenCaptureAllowed, let shot = E2ECapture.screenImage(in: popover.frame),
           let png = E2ECapture.pngData(shot) {
          _ = ctx.attach(png, name: "popover-\(name)-screen.png")
        } else {
          ctx.log("\(name): no screen capture (\(E2ECapture.screenCaptureSkipReason ?? "none"))")
        }
        under.removeFromSuperview()
      }

      for scheme in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = scheme
        await ctx.sleep(0.8)
        let look = scheme.rawValue

        // Workspace Settings, beside the title.
        ws.liveState.editingAttribute = .settings
        try await ctx.waitUntil("\(look): Workspace Settings opens", timeout: 3) { popoverWindow("workspaceSettings.name") != nil }
        let settings = try ctx.unwrap(popoverWindow("workspaceSettings.name"), "Workspace Settings' window")
        ctx.expect(settings.effectiveAppearance.isDark == (scheme == .dark), "\(look): Workspace Settings is \(look)")
        await shoot(settings, "workspace-settings-\(look)")
        await E2EInput.click(at: NSPoint(x: content.bounds.maxX - 60, y: content.bounds.midY), in: w)
        try await ctx.waitUntil("\(look): a click outside closes Workspace Settings", timeout: 3) {
          popoverWindow("workspaceSettings.name") == nil && ws.liveState.editingAttribute == nil
        }

        // The create menu, from the corner "+".
        let plus = try await ctx.visibleControl("sidebar.create", in: w, "the sidebar's corner +")
        await E2EInput.hover(to: NSPoint(x: plus.midX, y: plus.midY), in: w)
        await E2EInput.click(at: NSPoint(x: plus.midX, y: plus.midY), in: w)
        try await ctx.waitUntil("\(look): the create menu opens", timeout: 3) { popoverWindow("sidebar.createMenu") != nil }
        let menu = try ctx.unwrap(popoverWindow("sidebar.createMenu"), "the create menu's window")
        await shoot(menu, "create-menu-\(look)")
        await E2EInput.press(.escape, in: menu)
        try await ctx.waitUntil("\(look): Esc closes the create menu", timeout: 3) {
          popoverWindow("sidebar.createMenu") == nil && !app.layout.showingSidebarCreateMenu
        }

        // The agents panel, below a spot at the window's top right (as below the menu-bar item), in a build with agents.
        guard let makeAgents = PopoverGlassProbe.agentsPopover else { continue }
        let spot = DewPassthroughView(frame: NSRect(x: content.bounds.maxX - 360, y: content.bounds.maxY - 60, width: 24, height: 20))
        content.addSubview(spot)
        let agents = makeAgents()
        agents.show(relativeTo: spot.bounds, of: spot, preferredEdge: .minY)
        try await ctx.waitUntil("\(look): the agents panel opens", timeout: 3) { popoverWindow("agents.panel") != nil }
        let panel = try ctx.unwrap(popoverWindow("agents.panel"), "the agents panel's window")
        await shoot(panel, "agents-panel-\(look)")
        await E2EInput.click(at: NSPoint(x: content.bounds.midX - 200, y: content.bounds.midY), in: w)
        try await ctx.waitUntil("\(look): a click outside closes the agents panel", timeout: 3) {
          popoverWindow("agents.panel") == nil && !agents.isShown
        }
        spot.removeFromSuperview()
      }
    }
  }
}

/// What the build shows popovers with, and the agents panel's popover as `AgentStatusItem` makes it.
@MainActor
enum PopoverGlassProbe {
  #if DEW_MAX_GLASS
  static let build = "our glass (DEW_MAX_GLASS), DewPopover"
  #else
  static let build = "today's app, NSPopover"
  #endif

  /// Our own `windows` (front to back) composed as on screen (`CGWindowListCreateImageFromArray`), with
  /// `DEW_E2E_POPOVER_COMPOSITE=1` only.
  static func composite(_ windows: [NSWindow]) -> CGImage? {
    guard ProcessInfo.processInfo.environment["DEW_E2E_POPOVER_COMPOSITE"] == "1",
          let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray") else { return nil }
    typealias Fn = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
    let fn = unsafeBitCast(sym, to: Fn.self)
    var values = windows.map { UnsafeRawPointer(bitPattern: UInt($0.windowNumber)) }
    guard let array = CFArrayCreate(nil, &values, values.count, nil) else { return nil }
    return fn(.null, array, 1 << 3)?.takeRetainedValue()
  }

  /// The agents panel's popover as `AgentStatusItem` makes it; set by the agents' tests' provider
  /// (`UIAgentSuiteParts`), nil in a build without agents.
  static var agentsPopover: (@MainActor () -> DewPopover)?
}

/// Black-on-white lines, a dense page under a popover; takes no clicks.
final class PopoverGlassText: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func draw(_ dirtyRect: NSRect) {
    NSColor.white.setFill()
    bounds.fill()
    let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.black]
    let line = String(repeating: "The quick brown fox jumps over the lazy dog 0123456789 · READ THIS IF YOU CAN · ", count: 4)
    var y = bounds.maxY - 17, i = 0
    while y > -17 {
      (line as NSString).draw(at: NSPoint(x: 4 - CGFloat(i % 3) * 9, y: y), withAttributes: attributes)
      y -= 17
      i += 1
    }
  }
}
