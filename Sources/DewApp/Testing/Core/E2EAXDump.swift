#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import ApplicationServices
import QuartzCore

/// The pixel suite's accessibility check (`DEW_E2E_PIXEL_AX=1` in the app's environment): beside each `pixel/…` still, the
/// window's accessibility tree, one element a line indented by depth (`AXDumpNode.line`: role/subrole, id, title, label,
/// value, help, disabled, actions, then its frame in window points from the top-left). It's the `axdump` suite's walk
/// through the modern NSAccessibility getters (`AXDumpWalker.mdNode`), in-process: an `AXUIElement` walk from the main
/// thread can't be answered, since the main thread is what answers it (`prime()` asks once from another thread). The same
/// spec in today's app and the AppKit twin gives two files per still, which a diff compares, frames
/// apart from the rest.
@MainActor
enum E2EAXDump {
  static let enabled = ProcessInfo.processInfo.environment["DEW_E2E_PIXEL_AX"] == "1"
  /// `DEW_E2E_PIXEL_AXAPI=1` as well: the accessibility API walk beside it (`apiText`, `.axapi.txt`), slower.
  static let apiEnabled = ProcessInfo.processInfo.environment["DEW_E2E_PIXEL_AXAPI"] == "1"

  private static var primed = false

  /// Has this app's accessibility built as for an assistive client, once per run: SwiftUI makes its elements only after
  /// one asks (the `axdump` suite's note), so today's in-process tree is empty until then. One accessibility API query of
  /// this app's windows and their children, from another thread, when the app is trusted for Accessibility (the hosts'
  /// dev id is). `AXIsProcessTrusted()` asks nothing. Never in the AppKit twin: its views are elements from the start, and
  /// an in-process query is answered on the asking thread, so the twin's main-actor `isAccessibilityElement` ran off the
  /// main thread and stopped the app.
  static func prime() async {
    guard !primed, !E2EMotionFrames.isTwin, AXIsProcessTrusted() else { return }
    primed = true
    let pid = getpid()
    await Task.detached {
      let app = AXUIElementCreateApplication(pid)
      AXUIElementSetMessagingTimeout(app, 3)
      var windows: CFTypeRef?
      guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows) == .success,
            let list = windows as? [AXUIElement] else { return }
      for window in list {
        var children: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(window, kAXChildrenAttribute as CFString, &children)
      }
    }.value
  }

  /// Every layer in `window` that still has an animation, or shows another opacity than its model's, one a line: its
  /// delegate's class, animation keys, model and presentation opacity, and the window's root clock (speed, offset,
  /// begin). For a still that shows a surface mid-motion seconds after it should have settled.
  static func layerNotes(of window: NSWindow) -> [String] {
    guard let root = window.contentView?.superview?.layer ?? window.contentView?.layer else { return ["no root layer"] }
    var lines = ["root speed=\(root.speed) timeOffset=\(root.timeOffset) beginTime=\(root.beginTime) now=\(CACurrentMediaTime())"]
    func walk(_ layer: CALayer, _ depth: Int) {
      guard lines.count < 80, depth < 60 else { return }
      let keys = layer.animationKeys() ?? []
      let shown = layer.presentation()?.opacity ?? layer.opacity
      if !keys.isEmpty || abs(shown - layer.opacity) > 0.01 || layer.speed != 1 {
        let owner = layer.delegate.map { String(describing: type(of: $0)) } ?? String(describing: type(of: layer))
        lines.append("\(owner) keys=\(keys) opacity=\(layer.opacity) shown=\(shown) speed=\(layer.speed) frame=\(NSStringFromRect(layer.frame))")
      }
      for sub in layer.sublayers ?? [] { walk(sub, depth + 1) }
    }
    walk(root, 0)
    return lines
  }

  /// The view under `point` (window coordinates) and its superviews up to the window's content: each one's class, alpha,
  /// its layer's opacity and whether that layer is in its superview's layer tree (a hover fade that didn't reach a label).
  static func alphaChain(at point: NSPoint, in window: NSWindow) -> [String] {
    // `hitTest` takes a point in the receiver's superview's coordinates (the window's frame view for its content view).
    guard let content = window.contentView,
          let hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point) else { return ["nothing hit"] }
    var lines: [String] = []
    var view: NSView? = hit
    while let v = view, lines.count < 12 {
      var inParent = "-"
      if let layer = v.layer, let parent = v.superview?.layer {
        var l: CALayer? = layer.superlayer
        var found = false
        while let c = l { if c === parent { found = true; break }; l = c.superlayer }
        inParent = found ? "yes" : "NO"
      }
      lines.append("\(type(of: v)) alpha=\(v.alphaValue) layerOpacity=\(v.layer?.opacity ?? -1) layer=\(v.layer.map { String(describing: type(of: $0)) } ?? "none") inSuperviewLayer=\(inParent)")
      if v === content { break }
      view = v.superview
    }
    return lines
  }

  /// `view` and its superviews up to the window's content: each one's class, its frame in the window (bottom-left) and
  /// whether `point` (window coordinates) is inside it. A control drawn outside a superview's bounds can't be clicked there:
  /// hit testing stops at the first superview that doesn't hold the point.
  static func frameChain(of view: NSView, point: NSPoint) -> [String] {
    var lines: [String] = []
    var v: NSView? = view
    while let current = v, lines.count < 16 {
      let rect = current.convert(current.bounds, to: nil)
      lines.append("\(type(of: current)) \(NSStringFromRect(rect)) holds=\(rect.contains(point)) hidden=\(current.isHidden)")
      if current === current.window?.contentView { break }
      v = current.superview
    }
    return lines
  }

  static func tree(of window: NSWindow) -> AXDumpNode {
    var budget = 20_000
    return AXDumpWalker.mdNode(window, depth: 0, window: window.frame, names: AXDumpNormalizer(), budget: &budget)
  }

  static func text(of window: NSWindow) -> String { tree(of: window).text().joined(separator: "\n") + "\n" }

  /// The same window through the accessibility API (`AXUIElement`, what VoiceOver reads; `axdump`'s ax walk, from the main
  /// thread, which answers it), when this app is trusted for Accessibility: nil otherwise. It can differ from `text(of:)`,
  /// which reads the views' own getters: an element VoiceOver doesn't reach shows only here.
  static func apiText(of window: NSWindow) -> String? {
    guard AXIsProcessTrusted() else { return nil }
    let result = AXDumpWalker.axWindows(main: window, names: AXDumpNormalizer())
    if let error = result.error { return "AX error: \(error)\n" }
    return result.text + "\n"
  }

  /// The window frame (bottom-left origin, as `E2EInput` takes points) of the first element in `window` whose label,
  /// title or value is `text`: how a sweep finds what has no E2E frame tag.
  static func frame(text: String, in window: NSWindow) -> NSRect? {
    func find(_ node: AXDumpNode) -> CGRect? {
      if node.label == text || node.title == text || (node.value as? String) == text, let f = node.frame { return f }
      for child in node.children { if let f = find(child) { return f } }
      return nil
    }
    guard let f = find(tree(of: window)) else { return nil }
    return NSRect(x: f.minX, y: window.frame.height - f.maxY, width: f.width, height: f.height)
  }
}
