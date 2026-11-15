import Foundation

/// When a page card's toolbar band crossfades to a new look (`ToolbarBandFillView.show`). The band follows the page's
/// sampled top colour, and a busy page is sampled again every 1-8 s, mostly to a colour that looks the same: each of those
/// replayed the 0.2 s crossfade (a new layer, an animation and its commits) for a change nobody can see. Now only a change
/// past a just-noticeable distance fades; a smaller one takes the new colour at once, and one under a single 8-bit step is
/// left as drawn. Any change anyone can see fades exactly as before.
public enum ToolbarBandFade {
  /// CIE76 ΔE past which a change fades. The band's own measurement already treats this as no visible difference: an
  /// edge whose points are all within it is drawn as one flat colour, and a gradient may stray this far from any measured
  /// point (`PageTopEdge.Limits.reconstruction`). Under the commonly quoted CIE76 just-noticeable difference (≈2.3).
  public static let fadeDistance = PageTopEdge.Limits.reconstruction
  /// CIE76 ΔE under which the band isn't redrawn at all: less than one 8-bit step of any grey (≈0.27 at black, ≈0.35 at
  /// white), i.e. jitter in the measured column means, not a colour the page changed to.
  public static let skipDistance = 0.25
  /// Points across the band at which two looks are compared (a gradient's colour can change in its middle only).
  public static let samplePoints = 9

  public enum Step: Hashable, Sendable {
    /// Left as drawn.
    case skip
    /// The new colour at once, on the layer already shown (no new layer, no animation).
    case snap
    /// The new look fades in over the old one (0.2 s), as before.
    case fade
  }

  /// What a change of `distance` (ΔE76, `distance(_:_:)`) does. `everySample`: the kill switch, every change fades.
  public static func step(distance: Double, everySample: Bool = false) -> Step {
    if everySample || distance > fadeDistance { return .fade }
    return distance < skipDistance ? .skip : .snap
  }

  /// The band's colours at `samplePoints` points across it, left to right.
  public static func samples(_ appearance: ToolbarAppearance) -> [RGBA] {
    (0..<samplePoints).map { appearance.color(at: Double($0) / Double(samplePoints - 1)) }
  }

  /// The largest CIE76 ΔE between two bands' colours at the same points (one colour stands for a flat band, all across
  /// it). Infinite when either has none, or a colour that isn't opaque: such a change is never taken for a small one.
  public static func distance(_ a: [RGBA], _ b: [RGBA]) -> Double {
    guard !a.isEmpty, !b.isEmpty, (a + b).allSatisfy({ $0.a >= 1 - 1e-6 }) else { return .infinity }
    let count = max(a.count, b.count)
    guard a.count == count || a.count == 1, b.count == count || b.count == 1 else { return .infinity }
    var worst = 0.0
    for i in 0..<count {
      let x = a[a.count == 1 ? 0 : i], y = b[b.count == 1 ? 0 : i]
      worst = max(worst, ColorMath.deltaE(x.lab, y.lab))
    }
    return worst
  }
}
