import AppKit

/// A switch's track fills in its tint's own colour when that is past sRGB. AppKit's switch (macOS 26 and 27) reads the
/// tint's `CGColor` and fills its track layers with it clipped to sRGB: mandarin, Display P3 (247, 92, 0), drew as
/// (236, 90, 41) and duller, beside setup's switch and every other mandarin fill (seen on macOS 27.2: every form of
/// the colour, P3, extended sRGB or dynamic, came out `[1, 0.298, 0]`; a slider or segmented control kept
/// `[1.049, 0.298, -0.178]`). The fills are plain layers of the switch's hosting view; this watches them and puts the
/// tint back on each one whose colour is the clipped tint, at that fill's alpha. Nothing else changes: the switch's own
/// shading, knob, motion and every grey stay AppKit's. A tint inside sRGB (greys, the system's colours), or none, is
/// left alone. If AppKit draws the track some other way, nothing matches and the switch keeps AppKit's colour.
///
/// AppKit sets a fill's colour on every frame of a flip, so a change costs a compare and nothing more: the tint is
/// resolved and clipped once per tint and appearance, a change looks only at its own fill, and the clipped tint's
/// components are kept per colour space the fills come in, so a frame compares numbers without converting or
/// allocating. All the fills are looked at only when they come and go, the tint changes or the appearance does.
@MainActor
public final class SwitchTrackP3: NSObject {
  private static var key: UInt8 = 0
  /// Tint resolves so far, for tests: one per tint and appearance, none per fill change.
  static var resolves = 0

  private weak var toggle: NSView?
  private var tint: NSColor?
  private weak var root: CALayer?
  private var rootObservation: NSKeyValueObservation?
  private var appearanceObservation: NSKeyValueObservation?
  private var fillObservations: [ObjectIdentifier: NSKeyValueObservation] = [:]
  /// The tint as the toggle's appearance draws it; nil until a fill needs it, and again when the tint or appearance
  /// changes.
  private var resolved: Resolved?
  /// In our own set: it reports a change too.
  private var busy = false

  private struct Resolved {
    /// The tint in extended sRGB, opaque: what a clipped fill gets back, at its alpha.
    let wanted: CGColor
    /// The tint clipped to sRGB, as AppKit fills the track with it.
    let clipped: CGColor
    /// `clipped`'s red, green and blue in each colour space a fill has come in, found by identity: a few at most.
    var rgb: [(space: CGColorSpace, r: CGFloat, g: CGFloat, b: CGFloat)] = []
  }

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
    if follower.tint != tint { follower.resolved = nil }
    follower.tint = tint
    follower.watch()
  }

  private func stop() {
    tint = nil
    resolved = nil
    rootObservation = nil
    appearanceObservation = nil
    fillObservations = [:]
    root = nil
  }

  /// Observes the hosting view's layer (fills come and go with the switch's state and key look), each fill on it, and
  /// the switch's appearance.
  private func watch() {
    guard let toggle else { return }
    // A switch makes its hosting view at its first layout, after its tint is usually set (as it's built, before it has a
    // window); a layout now makes it, with the layer it keeps once it's in a window.
    if toggle.subviews.first?.layer == nil { toggle.layoutSubtreeIfNeeded() }
    guard let layer = toggle.subviews.first?.layer else { return }
    if appearanceObservation == nil {
      appearanceObservation = toggle.observe(\.effectiveAppearance) { [weak self] _, _ in
        SwitchTrackP3.onMain { self?.appearanceChanged() }
      }
    }
    if layer !== root {
      root = layer
      rootObservation = layer.observe(\.sublayers) { [weak self] _, _ in SwitchTrackP3.onMain { self?.watchFills() } }
    }
    watchFills()
  }

  private func appearanceChanged() {
    resolved = nil
    watchFills()
  }

  /// Every fill: observed, and retinted if it holds the clipped tint.
  private func watchFills() {
    guard let root, !busy else { return }
    var kept: [ObjectIdentifier: NSKeyValueObservation] = [:]
    for fill in root.sublayers ?? [] {
      let id = ObjectIdentifier(fill)
      kept[id] = fillObservations[id] ?? fill.observe(\.backgroundColor) { [weak self] fill, _ in
        // AppKit sets fills on the main thread, every frame of a flip: this one fill, at once, with nothing allocated.
        if Thread.isMainThread {
          // On the main thread already: the layer stays where it is.
          nonisolated(unsafe) let changed = fill
          MainActor.assumeIsolated { self?.retint(changed) }
        } else {
          SwitchTrackP3.onMain { self?.watchFills() }
        }
      }
      retint(fill)
    }
    fillObservations = kept
  }

  /// `fill` in the tint, at its alpha, when it holds the tint clipped to sRGB.
  private func retint(_ fill: CALayer) {
    guard !busy, let current = fill.backgroundColor, holdsClipped(current), let wanted = resolved?.wanted else { return }
    let replacement = wanted.copy(alpha: current.alpha) ?? wanted
    busy = true
    defer { busy = false }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    fill.backgroundColor = replacement
    CATransaction.commit()
  }

  /// Whether `color` is the clipped tint, alpha aside, within a level a channel: numbers compared in `color`'s own
  /// space, converted to only the first time a fill comes in it. Greys and colours not in an RGB space never are.
  private func holdsClipped(_ color: CGColor) -> Bool {
    guard let space = color.colorSpace, space.model == .rgb, color.numberOfComponents == 4,
          let c = color.__unsafeComponents, let rgb = clippedRGB(in: space) else { return false }
    let level: CGFloat = 1.5 / 255
    return abs(c[0] - rgb.r) < level && abs(c[1] - rgb.g) < level && abs(c[2] - rgb.b) < level
  }

  private func clippedRGB(in space: CGColorSpace) -> (r: CGFloat, g: CGFloat, b: CGFloat)? {
    if resolved == nil { resolve() }
    guard var r = resolved else { return nil }
    if let known = r.rgb.first(where: { $0.space === space }) { return (known.r, known.g, known.b) }
    guard let c = r.clipped.converted(to: space, intent: .defaultIntent, options: nil)?.components, c.count >= 3 else { return nil }
    // A space AppKit makes afresh would add one each time: keep the latest few.
    if r.rgb.count >= 4 { r.rgb.removeFirst() }
    r.rgb.append((space, c[0], c[1], c[2]))
    resolved = r
    return (c[0], c[1], c[2])
  }

  private func resolve() {
    guard let toggle, let tint, let wanted = Self.resolved(tint, in: toggle.effectiveAppearance),
          let clipped = Self.clipped(wanted) else { return }
    Self.resolves += 1
    resolved = Resolved(wanted: wanted, clipped: clipped)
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

  /// SwiftUI updates the switch's layers on the main thread; a change from anywhere else waits for it.
  nonisolated private static func onMain(_ body: @escaping @MainActor @Sendable () -> Void) {
    if Thread.isMainThread { MainActor.assumeIsolated(body) } else { DispatchQueue.main.async(execute: body) }
  }
}
