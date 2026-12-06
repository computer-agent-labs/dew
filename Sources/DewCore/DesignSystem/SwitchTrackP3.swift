import AppKit

/// A switch's track fills in its tint's own colour when that is past sRGB. AppKit's switch (macOS 26 and 27) reads the
/// tint's `CGColor` and fills its track layers with it clipped to sRGB: mandarin, Display P3 (247, 92, 0), drew as
/// (236, 90, 41) and duller, beside setup's switch and every other mandarin fill (seen on macOS 27.2: every form of
/// the colour, P3, extended sRGB or dynamic, came out `[1, 0.298, 0]`; a slider or segmented control kept
/// `[1.049, 0.298, -0.178]`). The fills are plain layers of the switch's hosting view; this watches them and puts the
/// tint back on each one whose colour is the clipped tint, at that fill's alpha. Nothing else changes: the switch's own
/// shading, knob, motion and every grey stay AppKit's. A tint inside sRGB (greys, the system's colours), or none, is
/// left alone. If AppKit draws the track some other way, nothing matches and the switch keeps AppKit's colour.
@MainActor
public final class SwitchTrackP3: NSObject {
  private static var key: UInt8 = 0

  private weak var toggle: NSView?
  private var tint: NSColor?
  private weak var root: CALayer?
  private var rootObservation: NSKeyValueObservation?
  private var fillObservations: [ObjectIdentifier: NSKeyValueObservation] = [:]
  /// In a pass: the pass's own sets report changes too.
  private var busy = false

  private init(_ toggle: NSView) { self.toggle = toggle }

  /// Watches `toggle`'s track for `tint` (or stops, for a tint inside sRGB or none). The track is its first subview's
  /// layer, AppKit's hosting view.
  public static func follow(_ toggle: NSView, tint: NSColor?) {
    let existing = objc_getAssociatedObject(toggle, &key) as? SwitchTrackP3
    guard let tint, TintBitmap.isPastSRGB(tint, in: toggle.effectiveAppearance) else {
      existing?.stop()
      return
    }
    let follower = existing ?? SwitchTrackP3(toggle)
    if existing == nil { objc_setAssociatedObject(toggle, &key, follower, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    follower.tint = tint
    follower.watch()
  }

  private func stop() {
    tint = nil
    rootObservation = nil
    fillObservations = [:]
    root = nil
  }

  /// Observes the hosting view's layer (fills come and go with the switch's state and key look) and each fill on it.
  private func watch() {
    guard let toggle else { return }
    // A switch makes its hosting view at its first layout, after its tint is usually set (as it's built, before it has a
    // window); a layout now makes it, with the layer it keeps once it's in a window.
    if toggle.subviews.first?.layer == nil { toggle.layoutSubtreeIfNeeded() }
    guard let layer = toggle.subviews.first?.layer else { return }
    if layer !== root {
      root = layer
      rootObservation = layer.observe(\.sublayers) { [weak self] _, _ in SwitchTrackP3.onMain { self?.watchFills() } }
    }
    watchFills()
  }

  private func watchFills() {
    guard let root, !busy else { return }
    busy = true
    defer { busy = false }
    var kept: [ObjectIdentifier: NSKeyValueObservation] = [:]
    for fill in root.sublayers ?? [] {
      let id = ObjectIdentifier(fill)
      // A change to one fill looks at them all (a handful): nothing but the follower crosses to the main thread.
      kept[id] = fillObservations[id] ?? fill.observe(\.backgroundColor) { [weak self] _, _ in
        SwitchTrackP3.onMain { self?.watchFills() }
      }
      retint(fill)
    }
    fillObservations = kept
  }

  /// `fill` in the tint, at its alpha, when it holds the tint clipped to sRGB.
  private func retint(_ fill: CALayer) {
    guard let toggle, let tint, let current = fill.backgroundColor,
          let wanted = Self.resolved(tint, in: toggle.effectiveAppearance),
          let clipped = Self.clipped(wanted), Self.sameRGB(current, clipped) else { return }
    let replacement = wanted.copy(alpha: current.alpha) ?? wanted
    // Set only when it differs: the set itself reports a change.
    guard current != replacement else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    fill.backgroundColor = replacement
    CATransaction.commit()
  }

  /// `tint` as `appearance` draws it, in extended sRGB (past 0…1 where it's past sRGB), opaque.
  static func resolved(_ tint: NSColor, in appearance: NSAppearance) -> CGColor? {
    var color: NSColor?
    appearance.performAsCurrentDrawingAppearance { color = tint.usingColorSpace(.extendedSRGB) }
    return color?.withAlphaComponent(1).cgColor
  }

  /// `color` clipped to sRGB, as AppKit's switch fills its track with it.
  static func clipped(_ color: CGColor) -> CGColor? {
    guard let srgb = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    return color.converted(to: srgb, intent: .defaultIntent, options: nil)
  }

  /// Equal red, green and blue within a level, alpha aside.
  static func sameRGB(_ a: CGColor, _ b: CGColor) -> Bool {
    guard let space = CGColorSpace(name: CGColorSpace.extendedSRGB),
          let x = a.converted(to: space, intent: .defaultIntent, options: nil)?.components,
          let y = b.converted(to: space, intent: .defaultIntent, options: nil)?.components,
          x.count >= 3, y.count >= 3 else { return false }
    return (0..<3).allSatisfy { abs(x[$0] - y[$0]) < 1.5 / 255 }
  }

  /// SwiftUI updates the switch's layers on the main thread; a change from anywhere else waits for it.
  nonisolated private static func onMain(_ body: @escaping @MainActor @Sendable () -> Void) {
    if Thread.isMainThread { MainActor.assumeIsolated(body) } else { DispatchQueue.main.async(execute: body) }
  }
}
