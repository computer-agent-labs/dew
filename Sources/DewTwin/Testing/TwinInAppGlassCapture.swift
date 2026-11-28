#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The twin's glass in in-app snapshots (`DEW_SNAPSHOT_IN_APP=1`, UIScenarios.swift's `InAppWindowCapture`). Rendered with
/// `render(in:)`, Apple's `NSGlassEffectView` comes out flat grey (#CACACA in both themes), where today's SwiftUI glass in
/// the same capture comes out as its tint over what's behind it, unblurred (`render(in:)` draws no backdrop). So for the
/// capture, each glass view's own drawing is taken away and its content view kept: the twin's tint fill and what sits on
/// it, over what's behind.
///
/// How, without the screen seeing it: Core Animation's presented copies are read-only, so the capture draws the model
/// tree instead, which is what the screen shows when nothing is moving. Only then (no animation attached anywhere in the
/// window but ones that repeat for ever; a still is taken once a scene has settled): the glass layers' drawing is taken off the model inside a
/// transaction nested in the run loop's own, with actions off, the tree drawn, and everything put back before that
/// transaction commits, so nothing reaches the screen. While something moves (a frame of a clip), the capture draws as it
/// always did, and a clip's frames always do (one look for the whole clip). The model may also be a step ahead of the
/// screen (a change not yet committed), which a settled still doesn't show.
///
/// `DEW_TWIN_GLASS_DUMP=1` writes the first capture's glass layers to stderr (each layer's class, what it draws, its
/// sublayers), to see where a glass's drawing lives if a capture still shows it.
@MainActor
enum TwinInAppGlassCapture {
  /// Sets the capture's hook, once (each window's root view asks).
  static func install() {
    guard InAppWindowCapture.beforeRender == nil else { return }
    InAppWindowCapture.beforeRender = { root, window in prepare(root, window: window) }
  }

  private static var dumped = false

  /// `root`: the window's root layer (the model). Nil: draw the presented tree as always.
  static func prepare(_ root: CALayer, window: NSWindow) -> (draw: CALayer, undo: () -> Void)? {
    guard #available(macOS 26, *), let rootView = window.contentView?.superview ?? window.contentView else { return nil }
    // Each glass view's layer, and its content view's.
    var contentOf: [ObjectIdentifier: CALayer?] = [:]
    func collect(_ view: NSView) {
      if let glass = view as? NSGlassEffectView, let layer = glass.layer { contentOf[ObjectIdentifier(layer)] = glass.contentView?.layer }
      for sub in view.subviews { collect(sub) }
    }
    collect(rootView)
    guard !contentOf.isEmpty else { return nil }
    // Laid out and drawn first, so `render(in:)` has nothing left to redraw on the layers while they're changed.
    rootView.layoutSubtreeIfNeeded()
    rootView.displayIfNeeded()
    guard !Self.moving(root) else { return nil }
    if !dumped, ProcessInfo.processInfo.environment["DEW_TWIN_GLASS_DUMP"] == "1" {
      dumped = true
      dump(root, glass: Set(contentOf.keys))
    }
    var undo: [() -> Void] = []
    /// Whether `layer` is `content`, or holds it.
    func holds(_ layer: CALayer, _ content: CALayer) -> Bool {
      var at: CALayer? = content
      while let current = at {
        if current === layer { return true }
        at = current.superlayer
      }
      return false
    }
    /// A layer's own drawing off (its background, picture, filters, compositing and shadow), its sublayers kept.
    func clear(_ layer: CALayer) {
      let background = layer.backgroundColor, contents = layer.contents, filters = layer.filters
      let backgroundFilters = layer.backgroundFilters, compositing = layer.compositingFilter, shadow = layer.shadowOpacity
      let border = layer.borderWidth
      layer.borderWidth = 0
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
        layer.borderWidth = border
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
        if sub === content { walk(sub) } else { glassPath(sub, content: content) }
      }
    }
    func walk(_ layer: CALayer) {
      if let entry = contentOf[ObjectIdentifier(layer)] {
        glassPath(layer, content: entry)
        return
      }
      for sub in layer.sublayers ?? [] { walk(sub) }
    }
    nested(root) {
      walk(root)
    }
    return (root, { nested(root) { for step in undo.reversed() { step() } } })
  }

  /// `body`'s layer changes with no actions, in a transaction nested in the run loop's implicit one (opened first if
  /// there's none yet), so its commit sends nothing to the screen: only the run loop's does, after the undo.
  private static func nested(_ root: CALayer, _ body: () -> Void) {
    // A change to the layer tree outside any transaction opens the implicit one (the documented way); this one changes
    // nothing (a view's layer has no action for it).
    root.isHidden = root.isHidden
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    body()
    CATransaction.commit()
  }

  /// Whether `layer`, its mask or anything under it has an animation that could make the presented tree differ from the
  /// model: any attached animation except one that repeats for ever (a spinner, whose model frame is as good as any).
  /// Kept on purpose without reading its timing: a finished one held with a fill mode (the player card's marquee) or one
  /// mid-way through an autoreverse still counts, and the capture then draws as it always did.
  private static func moving(_ layer: CALayer) -> Bool {
    for key in layer.animationKeys() ?? [] {
      guard let animation = layer.animation(forKey: key) else { continue }
      let forever = animation.repeatCount >= .greatestFiniteMagnitude || animation.repeatDuration >= .greatestFiniteMagnitude
      if !forever { return true }
    }
    if let mask = layer.mask, moving(mask) { return true }
    return (layer.sublayers ?? []).contains(where: moving)
  }

  /// The glass layers' subtrees, as they're about to be drawn.
  private static func dump(_ root: CALayer, glass: Set<ObjectIdentifier>) {
    var out = "twin glass capture: the glass layers as drawn\n"
    func line(_ layer: CALayer, depth: Int) {
      let pad = String(repeating: "  ", count: depth)
      out += "\(pad)\(type(of: layer)) bg=\(layer.backgroundColor != nil) contents=\(layer.contents != nil) "
      out += "filters=\(layer.filters?.count ?? 0)/\(layer.backgroundFilters?.count ?? 0) comp=\(layer.compositingFilter != nil) "
      out += "shadow=\(layer.shadowOpacity) mask=\(layer.mask != nil) hidden=\(layer.isHidden) opacity=\(layer.opacity) delegate=\(layer.delegate.map { "\(type(of: $0))" } ?? "-")\n"
      if depth < 6 { for sub in layer.sublayers ?? [] { line(sub, depth: depth + 1) } }
    }
    func find(_ layer: CALayer) {
      if glass.contains(ObjectIdentifier(layer)) { line(layer, depth: 1); return }
      for sub in layer.sublayers ?? [] { find(sub) }
    }
    find(root)
    FileHandle.standardError.write(out.data(using: .utf8) ?? Data())
  }
}
