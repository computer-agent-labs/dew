import AppKit
import DewCore

/// The twin's glass in in-app snapshots (`DEW_SNAPSHOT_IN_APP=1`, UIScenarios.swift's `InAppWindowCapture`). Rendered with
/// `render(in:)`, Apple's `NSGlassEffectView` comes out solid white, where today's SwiftUI glass in the same capture comes
/// out as its tint over what's behind it, unblurred (`render(in:)` draws no backdrop). So around the capture, in the
/// presented copy of the layer tree only, each glass view's own drawing is taken away and its content view kept: the
/// twin's tint fill and what sits on it, over what's behind. The model layers, and so the screen, are never touched:
/// with no presented copy to draw (a window never shown), nothing changes.
///
/// `DEW_TWIN_GLASS_DUMP=1` writes the first capture's glass layers to stderr (each layer's class, what it draws, its
/// sublayers), to see where a glass's drawing lives if a capture still shows it.
@MainActor
enum TwinInAppGlassCapture {
  /// Sets the capture's hook, once (each window's root view asks).
  static func install() {
    guard InAppWindowCapture.beforeRender == nil else { return }
    InAppWindowCapture.beforeRender = { drawn, window in prepare(drawn, window: window) }
  }

  private static var dumped = false

  static func prepare(_ drawn: CALayer, window: NSWindow) -> () -> Void {
    // Only a presented copy: changing it changes nothing on screen.
    guard drawn.model() !== drawn, let root = window.contentView?.superview ?? window.contentView else { return {} }
    guard #available(macOS 26, *) else { return {} }
    // Each glass view's layer, and its content view's.
    var contentOf: [ObjectIdentifier: CALayer?] = [:]
    func collect(_ view: NSView) {
      if let glass = view as? NSGlassEffectView, let layer = glass.layer { contentOf[ObjectIdentifier(layer)] = glass.contentView?.layer }
      for sub in view.subviews { collect(sub) }
    }
    collect(root)
    guard !contentOf.isEmpty else { return {} }
    var undo: [() -> Void] = []
    /// Whether `layer` (a presented copy) is `content`'s, or holds it.
    func holds(_ layer: CALayer, _ content: CALayer) -> Bool {
      let model = layer.model()
      var at: CALayer? = content
      while let current = at {
        if current === model { return true }
        at = current.superlayer
      }
      return false
    }
    /// A layer's own drawing off (its background, picture, filters, compositing and shadow), its sublayers kept.
    func clear(_ layer: CALayer) {
      let background = layer.backgroundColor, contents = layer.contents, filters = layer.filters
      let backgroundFilters = layer.backgroundFilters, compositing = layer.compositingFilter, shadow = layer.shadowOpacity
      layer.backgroundColor = nil
      layer.contents = nil
      layer.filters = nil
      layer.backgroundFilters = nil
      layer.compositingFilter = nil
      layer.shadowOpacity = 0
      undo.append {
        layer.backgroundColor = background
        layer.contents = contents
        layer.filters = filters
        layer.backgroundFilters = backgroundFilters
        layer.compositingFilter = compositing
        layer.shadowOpacity = shadow
      }
    }
    func hide(_ layer: CALayer) {
      let hidden = layer.isHidden
      layer.isHidden = true
      undo.append { layer.isHidden = hidden }
    }
    /// From the glass's layer down to its content's: each layer on the way drawn as nothing, everything beside the way
    /// hidden; the content and below as they are (a glass inside it handled in turn).
    func glassPath(_ layer: CALayer, content: CALayer?) {
      clear(layer)
      for sub in layer.sublayers ?? [] {
        guard let content, holds(sub, content) else {
          hide(sub)
          continue
        }
        if sub.model() === content { walk(sub) } else { glassPath(sub, content: content) }
      }
    }
    func walk(_ layer: CALayer) {
      if let entry = contentOf[ObjectIdentifier(layer.model())] {
        glassPath(layer, content: entry)
        return
      }
      for sub in layer.sublayers ?? [] { walk(sub) }
    }
    if !dumped, ProcessInfo.processInfo.environment["DEW_TWIN_GLASS_DUMP"] == "1" {
      dumped = true
      dump(drawn, glass: Set(contentOf.keys))
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    walk(drawn)
    CATransaction.commit()
    return {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      for step in undo.reversed() { step() }
      CATransaction.commit()
    }
  }

  /// The glass layers' subtrees, as they're about to be drawn.
  private static func dump(_ drawn: CALayer, glass: Set<ObjectIdentifier>) {
    var out = "twin glass capture: the glass layers as drawn\n"
    func line(_ layer: CALayer, depth: Int) {
      let pad = String(repeating: "  ", count: depth)
      out += "\(pad)\(type(of: layer.model())) bg=\(layer.backgroundColor != nil) contents=\(layer.contents != nil) "
      out += "filters=\(layer.filters?.count ?? 0)/\(layer.backgroundFilters?.count ?? 0) comp=\(layer.compositingFilter != nil) "
      out += "shadow=\(layer.shadowOpacity) mask=\(layer.mask != nil) hidden=\(layer.isHidden) opacity=\(layer.opacity) delegate=\(layer.delegate.map { "\(type(of: $0))" } ?? "-")\n"
      if depth < 6 { for sub in layer.sublayers ?? [] { line(sub, depth: depth + 1) } }
    }
    func find(_ layer: CALayer) {
      if glass.contains(ObjectIdentifier(layer.model())) { line(layer, depth: 1); return }
      for sub in layer.sublayers ?? [] { find(sub) }
    }
    find(drawn)
    FileHandle.standardError.write(out.data(using: .utf8) ?? Data())
  }
}
