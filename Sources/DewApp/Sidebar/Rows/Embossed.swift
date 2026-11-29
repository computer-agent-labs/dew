import DewCore
import SwiftUI

/// A button pressed in, on a workspace tile another window shows. Lit from the top left, as the emboss's shadow falls:
/// a soft shadow inside the edge from low on the bottom-left corner's curve, up the left side, along the top and round
/// the top-right corner to the middle of the right side, deepest under the top; from there a soft light round the
/// bottom-right corner and along the bottom, fading out on the bottom-left corner where the shadow starts. The inside
/// is left as it is. No dashes round it.
struct PressedInGlass: View {
  var cornerRadius: CGFloat = Metrics.tabRowCornerRadius
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let dark = colorScheme == .dark
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    GeometryReader { g in
      let axis = PressedInLight(size: g.size, cornerRadius: cornerRadius)
      ZStack {
        // Thicker under the top edge than along the sides; the light thicker along the bottom.
        shape.stroke(axis.gradient(axis.shadowStops(peak: dark ? 0.5 : 0.14)), lineWidth: 5)
          .blur(radius: 2)
          .offset(y: 0.75)
        shape.stroke(axis.gradient(axis.lightStops(peak: dark ? 0.16 : 0.9)), lineWidth: 4)
          .blur(radius: 1.5)
          .offset(y: -0.5)
      }
      .mask(shape)
    }
  }
}

/// Where `PressedInGlass`'s shadow ends and its light starts, and the shading across the tile. The two meet on a line from
/// the bottom-left corner's curve, 63° round from the left side, to the middle of the right side (the reference).
/// One linear gradient at right angles to that line, from the tile's farthest point on the shadow's side (the top-left
/// corner) to its farthest on the light's (the bottom-right one), shades the rim: the shadow's colour fading to nothing
/// on the line, the light's growing from it, so each fades out just where the other starts. A linear gradient rather than
/// an angular mask, which rendered differently on screen than off it (`EmbossedEdges`).
struct PressedInLight {
  let start: UnitPoint
  let end: UnitPoint
  /// Where the line falls between `start` and `end`.
  let line: CGFloat

  init(size: CGSize, cornerRadius: CGFloat) {
    let w = max(size.width, 1), h = max(size.height, 1)
    let r = min(cornerRadius, w / 2, h / 2)
    let turn = Angle.degrees(63).radians
    let a = CGPoint(x: r - r * cos(turn), y: h - r + r * sin(turn))
    let b = CGPoint(x: w, y: h / 2)
    let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
    // At right angles to the line, toward the light's side (down and right).
    let length = max(hypot(b.x - a.x, b.y - a.y), 0.001)
    let n = CGVector(dx: (a.y - b.y) / length, dy: (b.x - a.x) / length)
    let reach = [CGPoint(x: 0, y: 0), CGPoint(x: w, y: 0), CGPoint(x: 0, y: h), CGPoint(x: w, y: h)]
      .map { ($0.x - mid.x) * n.dx + ($0.y - mid.y) * n.dy }
    let near = reach.min() ?? -1, far = reach.max() ?? 1
    start = UnitPoint(x: (mid.x + near * n.dx) / w, y: (mid.y + near * n.dy) / h)
    end = UnitPoint(x: (mid.x + far * n.dx) / w, y: (mid.y + far * n.dy) / h)
    line = -near / max(far - near, 0.001)
  }

  func gradient(_ stops: [Gradient.Stop]) -> LinearGradient {
    LinearGradient(stops: stops, startPoint: start, endPoint: end)
  }

  /// Black: full over the top-left, still 80 % three quarters of the way to the line (the top-right corner's curve), none
  /// on it.
  func shadowStops(peak: Double) -> [Gradient.Stop] {
    [.init(color: .black.opacity(peak), location: 0), .init(color: .black.opacity(peak * 0.8), location: line * 0.75),
     .init(color: .black.opacity(0), location: line), .init(color: .black.opacity(0), location: 1)]
  }

  /// White: none on the line, three quarters of it a quarter of the way to the bottom-right corner, full there.
  func lightStops(peak: Double) -> [Gradient.Stop] {
    [.init(color: .white.opacity(0), location: 0), .init(color: .white.opacity(0), location: line),
     .init(color: .white.opacity(peak * 0.75), location: line + (1 - line) * 0.25), .init(color: .white.opacity(peak), location: 1)]
  }
}

/// The update card's background (2026-10-14), also under a mini-window's buttons: the frame's glass on a glass frame
/// (the new glass design), else the applet tiles' light chip; with the applets' and selected pages' emboss
/// (`EmbossedEdges`: the soft shadow down and right, the thin light along the top and right side).
struct EmbossedCardBackground: View {
  /// The page rows' 10 pt; half its height for a capsule (Dew Agent's suggestions).
  var cornerRadius: CGFloat = Metrics.tabRowCornerRadius
  /// Off for buttons (Dew Agent's prompt suggestions and option chips, a mini-window's header buttons): they keep the frame's
  /// fill, as before; only cards step up.
  var stepsUp = true
  /// How much of the theme's tint fills the card's glass: a card reads one level up from the frame under it while
  /// staying glass. In light, the frame lets more of the backdrop through (0.65), so a card on it lets less through
  /// (0.8) and sits a step lighter, still see-through; dark reads by its shadow and keeps the frame's, and incognito
  /// its ink glass.
  static func fillOpacity(dark: Bool, incognito: Bool, stepsUp: Bool = true) -> Double? {
    if incognito { return InkGlass.glassFillOpacity }
    if dark || !stepsUp || MaxGlass.fill != nil { return nil }
    return min(1, Palette.glassFillOpacity(dark: false) + 0.15)
  }
  /// On another card (the composer's agent squircle, in its box): over a frosted picture it draws its emboss alone, the
  /// card under it being its surface, never a second fill stacked on it.
  var onCard = false
  /// Off while pressed: a raised key goes flat, the emboss with it (recipe 1's press, the page rows' `!pressed`).
  var embossed = true
  /// The raised key's bottom (`KeyEdge`, the foot in dark too) between the glass and the emboss, as the page rows draw it
  /// (recipe 3): Ask Dew's key in the sidebar's row. Off: as before.
  var raisedKey = false
  /// The emboss's light (`embossed(peak:)`); nil: its own.
  var peak: Double? = nil
  @Environment(Palette.self) private var palette
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.overFrostedPicture) private var overFrostedPicture

  /// Over a frosted picture (`overFrostedPicture`): how much white fills the card, a step lighter than the page under it
  /// in light, a step out of it in dark; buttons (chips) a step under the cards. Its tint is the page's, under it.
  @MainActor static func frostedWhite(dark: Bool, stepsUp: Bool) -> Double {
    #if DEW_E2E
    if let steps = frostedStepsForTests { return dark ? (stepsUp ? steps.darkCard : steps.darkChip) : (stepsUp ? steps.lightCard : steps.lightChip) }
    #endif
    // Hill climb (2026-11-25): the brighter step read best (7.8 against 7.7 and 7.5); dark at 0.10 keeps the
    // card inside the review's 25-luma ceiling on the darkest part of the page.
    return dark ? (stepsUp ? 0.10 : 0.06) : (stepsUp ? 0.50 : 0.28)
  }

  #if DEW_E2E
  /// E2E only: other card steps for the hill climb's captures (`hub-glass-steps`); nil: `frostedWhite`'s own.
  @MainActor static var frostedStepsForTests: (lightCard: Double, lightChip: Double, darkCard: Double, darkChip: Double)?
  #endif

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    let dark = colorScheme == .dark
    Group {
      if overFrostedPicture && !palette.incognito {
        // Over the frosted picture: white on its glass, which draws no second backdrop over the blur under it.
        if onCard {
          Color.clear
        } else if palette.glassFrame {
          FrameGlass(fill: .white, shape: shape, fillOpacity: Self.frostedWhite(dark: dark, stepsUp: stepsUp))
            .environment(\.maxGlassOverFrostedUnderlay, true)   // the page under it is frosted already (MaxGlassWallpaper)
        } else {
          shape.fill(Color.white.opacity(Self.frostedWhite(dark: dark, stepsUp: stepsUp)))
        }
      } else if palette.glassFrame {
        FrameGlass(fill: palette.background, shape: shape,
                   fillOpacity: Self.fillOpacity(dark: dark, incognito: palette.incognito, stepsUp: stepsUp))
          .environment(\.maxGlassOverDesktop, true)   // on the frame: clear over wallpaper glass (MaxGlassWallpaper)
      } else {
        shape.fill(Color.white.opacity(dark ? 0.06 : 0.42))
      }
    }
    .keyEdge(raisedKey && embossed, cornerRadius: cornerRadius, darkFoot: true)
    .embossed(embossed, cornerRadius: cornerRadius, peak: peak)
  }
}

private struct OverFrostedPictureKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
  /// What's inside lies on the new page's frosted picture (`NewPageFrost`: a Dew Agent chat's tab, the Agents hub's pages):
  /// `EmbossedCardBackground` there is white glass a step off the page, not the frame's tint.
  /// Set where `PaneCards` lays a frosted page; cleared inside the composer's menus, whose rows keep their look.
  var overFrostedPicture: Bool {
    get { self[OverFrostedPictureKey.self] }
    set { self[OverFrostedPictureKey.self] = newValue }
  }
}

/// The bottom of a key, on Lazy Search's highlighted row and the selected page rows (2026-11-25), from the
/// landing page's keys (site.css `.btn.light` / `.btn`: its bottom rim, half the page's 3 pt
/// depth, in light and dark): the key's side showing below the face (slate in light, black in dark) and a line pressed in
/// along the face's bottom (the foot). In dark the foot is on the page rows only (`darkFoot`; 2026-11-27: light's
/// bottom rim in dark as well, look A); Lazy Search's face stays flat in dark. It goes under the page
/// rows' emboss (`EmbossedEdges`), which keeps the light along the top and the shadow: the only new part is the bottom.
/// The side is drawn outside the face only, so glass never shows it through.
struct KeyEdge: ViewModifier {
  /// Off, the content is left alone (same identity, so turning it on or off doesn't restart the content's animations).
  var isOn = true
  var cornerRadius: CGFloat
  /// How far the side shows below the face (the landing page's is 3).
  var depth: CGFloat = 1.5
  /// The foot in dark too (the page rows); light always has it.
  var darkFoot = false
  @Environment(\.colorScheme) private var colorScheme

  func body(content: Content) -> some View {
    let dark = colorScheme == .dark
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    content
      .overlay {
        // A dark foot, never a white one: a white foot joined the emboss's light round the right end into one rim, and
        // a fade toward the bottom lost to a flat face.
        if isOn && (!dark || darkFoot) {
          shape.fill(Color.black.opacity(EmbossMetrics.keyFootOpacity(dark: dark)))
            .maskedOutside(reach: 4) { shape.offset(y: -2) }
            .clipShape(shape)
            .allowsHitTesting(false)
        }
      }
      .background {
        if isOn {
          shape.fill(dark ? Color.black.opacity(0.55) : Color(red: 30 / 255, green: 40 / 255, blue: 70 / 255).opacity(0.24))
            .offset(y: depth)
            .maskedOutside(reach: depth + 2) { shape }
            .allowsHitTesting(false)
        }
      }
  }
}

extension View {
  /// `KeyEdge`: a key's side and pressed foot under a raised face; pair it with `embossed`.
  func keyEdge(_ isOn: Bool = true, cornerRadius: CGFloat, depth: CGFloat = 1.5, darkFoot: Bool = false) -> some View {
    modifier(KeyEdge(isOn: isOn, cornerRadius: cornerRadius, depth: depth, darkFoot: darkFoot))
  }
}
