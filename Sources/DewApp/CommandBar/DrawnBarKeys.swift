import AppKit
import DewCore
import SwiftUI

/// The command bar's key caps (`BarKeys`) drawn in one pass: the same keys, look and press as `BarKeycap`'s views, as one
/// `Canvas` per strip of keys. Each cap was some twenty views (its glyph, the glass top's gradient, rim and tint, the
/// emboss's blurred shadow, its two light lines in a `GeometryReader`, the key's side, an offset, an animation), and a
/// ⌘K row carries one to three of them: about 4 ms of ⌘K's card layout, 8 ms where an assistive app reads the window
/// (Raycast, a password manager, a window manager), and 1 ms for each chip in the field (a row-cost probe,
/// 2026-11-16). `DEW_COMMAND_ROWS_OLD=1` keeps the views.
///
/// Each glyph's size is measured once, as SwiftUI lays the old glyph view out, and kept (`GlyphSizes`): the strip is as
/// wide and its glyphs sit where the views put them. VoiceOver reads the same glyphs as before
/// (`accessibilityRepresentation`).
enum CommandBarKeys {
  /// Off with `DEW_COMMAND_ROWS_OLD=1` (the views, as before). Flipped in process by the E2E test of both arms.
  @MainActor static var drawn = ProcessInfo.processInfo.environment["DEW_COMMAND_ROWS_OLD"] != "1"

  /// The cap's glyph as `BarKeycap` set it, for measuring and for VoiceOver.
  @ViewBuilder static func glyph(_ face: KeyGlyph.Face) -> some View {
    switch face {
    case .symbol(let symbol):
      Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
    case .text(let text):
      Text(text).font(.system(size: 11, weight: .medium, design: .rounded))
    }
  }

  /// Glyph sizes as SwiftUI lays them out, measured once per glyph and display scale (fonts are fixed points here; a
  /// size rounds to the scale's pixels, as the view's did in its window).
  @MainActor enum GlyphSizes {
    private static var sizes: [String: CGSize] = [:]

    static func size(_ face: KeyGlyph.Face, scale: CGFloat) -> CGSize {
      let key: String
      switch face {
      case .symbol(let symbol): key = "\(scale) symbol:" + symbol
      case .text(let text): key = "\(scale) text:" + text
      }
      if let size = sizes[key] { return size }
      let size = NSHostingView(rootView: glyph(face).fixedSize().environment(\.displayScale, scale)).fittingSize
      sizes[key] = size
      return size
    }
  }

  /// A cap's top (`BarKeycap`: the glyph with 5 pt each side, at least 20 × 18) and the travel its side shows under it.
  static let travel: CGFloat = 2
  static let spacing: CGFloat = 4
  static func capSize(_ glyph: CGSize) -> CGSize { CGSize(width: max(20, glyph.width + 10), height: max(18, glyph.height)) }
}

/// One strip of keys (`BarKeys`) drawn: per key its side, the emboss's shadow, the glass top, its tint and rim, the
/// emboss's light and its glyph, in that order, as `BarKeycap`'s views stack them. A press (`pressed`) animates as the
/// views did: the top travels down onto the side on the same spring, its emboss fades out and its tint fades in.
struct DrawnBarKeys: View {
  @Environment(\.displayScale) private var displayScale
  let tokens: [String]
  var emphasized = false
  var pressed: Set<String> = []
  /// The colour on a pressed key's glass.
  var tint: Color? = nil

  var body: some View {
    let faces = tokens.map { KeyGlyph.face(for: $0) }
    let glyphs = faces.map { CommandBarKeys.GlyphSizes.size($0, scale: displayScale) }
    let caps = glyphs.map(CommandBarKeys.capSize)
    let width = caps.reduce(0) { $0 + $1.width } + CommandBarKeys.spacing * CGFloat(max(0, caps.count - 1))
    let height = (caps.map(\.height).max() ?? 18) + CommandBarKeys.travel
    Color.clear
      .frame(width: width, height: height)
      .modifier(KeyStripDrawing(faces: faces, glyphs: glyphs, caps: caps, tint: tint,
                                state: KeyStripState(presses: tokens.map { pressed.contains($0) ? 1 : 0 }, emphasis: emphasized ? 1 : 0)))
      // As `BarKeycap`: a press goes down and comes back up on its spring; a change of emphasis alone (the highlight moving
      // to another row) is instant.
      .animationWrapper(.spring(response: 0.22, dampingFraction: 0.82), value: pressed)
      .accessibilityRepresentation {
        HStack(spacing: CommandBarKeys.spacing) {
          ForEach(Array(faces.enumerated()), id: \.offset) { _, face in CommandBarKeys.glyph(face) }
        }
      }
  }
}

/// What animates in a strip: each key's press (0 up, 1 down) and the strip's emphasis (0 quiet, 1 emphasized).
struct KeyStripState: VectorArithmetic {
  var presses: [Double]
  var emphasis: Double

  static var zero: KeyStripState { KeyStripState(presses: [], emphasis: 0) }

  /// A missing press is 0, as in `+` and `-`.
  static func == (a: KeyStripState, b: KeyStripState) -> Bool {
    a.emphasis == b.emphasis
      && (0..<max(a.presses.count, b.presses.count)).allSatisfy { i in
        (i < a.presses.count ? a.presses[i] : 0) == (i < b.presses.count ? b.presses[i] : 0)
      }
  }

  private static func combine(_ a: KeyStripState, _ b: KeyStripState, _ op: (Double, Double) -> Double) -> KeyStripState {
    let n = max(a.presses.count, b.presses.count)
    let presses = (0..<n).map { i in op(i < a.presses.count ? a.presses[i] : 0, i < b.presses.count ? b.presses[i] : 0) }
    return KeyStripState(presses: presses, emphasis: op(a.emphasis, b.emphasis))
  }

  static func + (a: KeyStripState, b: KeyStripState) -> KeyStripState { combine(a, b, +) }
  static func - (a: KeyStripState, b: KeyStripState) -> KeyStripState { combine(a, b, -) }
  mutating func scale(by rhs: Double) {
    presses = presses.map { $0 * rhs }
    emphasis *= rhs
  }
  var magnitudeSquared: Double { presses.reduce(emphasis * emphasis) { $0 + $1 * $1 } }
}

/// The drawing, over the strip's frame (`content`); animatable, so a press moves on its spring frame by frame.
nonisolated private struct KeyStripDrawing: ViewModifier, Animatable {
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.displayScale) private var displayScale
  let faces: [KeyGlyph.Face]
  let glyphs: [CGSize]
  let caps: [CGSize]
  let tint: Color?
  var state: KeyStripState

  var animatableData: KeyStripState {
    get { state }
    set { state = newValue }
  }

  /// Room round the strip for the emboss's blurred shadow (shifted 1.25 pt down, blurred 1.5 pt).
  private static let bleed: CGFloat = 6

  func body(content: Content) -> some View {
    let dark = colorScheme == .dark
    let scale = max(1, displayScale)
    let (faces, glyphs, caps, tint, state) = (faces, glyphs, caps, tint, state)
    return content.overlay {
      Canvas { context, _ in
        let b = Self.bleed
        // The emphasis: the views' glyph colour (primary at 85 %, else secondary) and the whole key's opacity (1, else 85 %).
        let emphasis = min(1, max(0, state.emphasis))
        var x = b
        for (i, face) in faces.enumerated() {
          let cap = caps[i]
          let press = i < state.presses.count ? state.presses[i] : 0
          let shown = min(1, max(0, press))
          // As the views were laid out: each cap's edges on whole pixels.
          let left = (x * scale).rounded() / scale
          let right = ((x + cap.width) * scale).rounded() / scale
          var ctx = context
          ctx.opacity = 0.85 + 0.15 * emphasis
          // The key's side, the full height of the cap and its travel.
          let side = CGRect(x: left, y: b, width: right - left, height: cap.height + CommandBarKeys.travel)
          ctx.fill(RoundedRectangle(cornerRadius: 5.5, style: .continuous).path(in: side), with: .color(Color.black.opacity(dark ? 0.4 : 0.14)))
          // The top, down by its press.
          let top = CGRect(x: left, y: b + CommandBarKeys.travel * press, width: right - left, height: cap.height)
          let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
          EmbossedEdges.drawShadow(in: ctx, rect: top, cornerRadius: 5, dark: dark, opacity: 1 - shown)
          ctx.fill(shape.path(in: top), with: .linearGradient(
            Gradient(colors: [Color.white.opacity(dark ? 0.17 : 0.95), Color.white.opacity(dark ? 0.06 : 0.55)]),
            startPoint: CGPoint(x: top.midX, y: top.minY), endPoint: CGPoint(x: top.midX, y: top.maxY)))
          if let tint, shown > 0 {
            var tinted = ctx
            tinted.opacity *= shown
            tinted.fill(shape.path(in: top), with: .color(tint.opacity(dark ? 0.55 : 0.45)))
          }
          // `strokeBorder`: the line inside the edge.
          ctx.stroke(RoundedRectangle(cornerRadius: 4.75, style: .continuous).path(in: top.insetBy(dx: 0.25, dy: 0.25)),
                     with: .color(Color.primary.opacity(dark ? 0.1 : 0.08)), lineWidth: 0.5)
          EmbossedEdges.drawLight(in: ctx, rect: top, cornerRadius: 5, dark: dark, opacity: 1 - shown)
          // The glyph, centred on the top at rest as its frame centred it, on whole pixels; then down with the top.
          let g = glyphs[i]
          let rest = CGPoint(x: ((top.midX - g.width / 2) * scale).rounded() / scale,
                             y: ((b + cap.height / 2 - g.height / 2) * scale).rounded() / scale)
          let origin = CGPoint(x: rest.x, y: rest.y + CommandBarKeys.travel * press)
          // Its colour: secondary; primary at 85 % emphasized; in between while the emphasis animates.
          let ink: Color
          if emphasis <= 0 {
            ink = Color.secondary
          } else if emphasis >= 1 {
            ink = Color.primary.opacity(0.85)
          } else {
            let from = Color.secondary.resolve(in: context.environment), to = Color.primary.opacity(0.85).resolve(in: context.environment)
            let t = Float(emphasis)
            ink = Color(Color.Resolved(red: from.red + (to.red - from.red) * t, green: from.green + (to.green - from.green) * t,
                                       blue: from.blue + (to.blue - from.blue) * t, opacity: from.opacity + (to.opacity - from.opacity) * t))
          }
          Self.drawGlyph(face, at: origin, context: ctx, ink: ink)
          x += cap.width + CommandBarKeys.spacing
        }
      }
      // A symbol's glyph takes its size from the font, as `BarKeycap`'s `Image` did.
      .font(.system(size: 10, weight: .semibold))
      .padding(-Self.bleed)
      .allowsHitTesting(false)
    }
  }

  /// The glyph at its own size, its top-left at `origin` (where its view's frame put it).
  private static func drawGlyph(_ face: KeyGlyph.Face, at origin: CGPoint, context: GraphicsContext, ink: Color) {
    switch face {
    case .symbol(let symbol):
      var image = context.resolve(Image(systemName: symbol))
      image.shading = .color(ink)
      context.draw(image, at: origin, anchor: .topLeading)
    case .text(let text):
      context.draw(context.resolve(Text(text).font(.system(size: 11, weight: .medium, design: .rounded)).foregroundStyle(ink)), at: origin, anchor: .topLeading)
    }
  }
}
