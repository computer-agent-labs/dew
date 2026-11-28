import AppKit
import DewCore
import SwiftUI

// The signed-out window: the window is the card, 940 × 560 of glass. The left column has the logo, "welcome
// home", the ways to sign in and the footer; the right side shows the app (`SignInAppPreview`). `SignInModalView` fills
// the column for each step of the sign-in.

/// How far the card has come in: the first-launch intro's moment (way 3; `SignInIntro`), one clock for every part. It
/// reaches the card's views through the environment (`signInReveal`); at rest (no intro, or once it's over) everything
/// is in place.
struct SignInCardReveal: Equatable {
  var frame = IntroFrame.settled

  static let shown = SignInCardReveal()

  var isComplete: Bool { frame.isFinished }

  /// `part` at this moment.
  func state(_ part: IntroPart) -> IntroRevealState {
    isComplete ? .shown : IntroTiming.current.state(part, at: frame.signTime)
  }
}

extension EnvironmentValues {
  @Entry var signInReveal = SignInCardReveal.shown
  /// The intro is still playing on the card: for a view that needs only that, not each frame (`SetupAppPreview`'s clip).
  @Entry var signInIntroPlaying = false
  /// The line's place in the card ("welcome home", unmoved): the name lines up with it on the ripple's glass.
  @Entry var signInIntroTitleFrame = CGRect.zero
  /// The intro playing on the card, if one is: its Get started (`SignInWelcomeButton`).
  @Entry var signInIntroModel: SignInIntroModel?
}

/// The line's place in the card, up to the card for the name (`signInIntroTitleFrame`).
struct SignInIntroTitleFrameKey: PreferenceKey {
  static let defaultValue = CGRect.zero
  static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
    let next = nextValue()
    if next != .zero { value = next }
  }
}

extension View {
  /// `part` of the sign-in card as far in as the intro has brought it (`SignInCardReveal`): faded, scaled, moved and
  /// blurred until it's in.
  func signInReveal(_ part: IntroPart) -> some View { modifier(SignInRevealModifier(part: part)) }

  /// The name or the line written large on the ripple's glass, gliding to its place in the column.
  func signInIntroGlide(_ word: SignInIntroWord) -> some View { modifier(SignInIntroGlide(word: word)) }

  /// The white type's soft shadow while it's on the ripple's glass, for its brighter parts; gone as the ink turns.
  func signInIntroInkShadow() -> some View { modifier(SignInIntroInkShadow()) }
}

private struct SignInIntroInkShadow: ViewModifier {
  @Environment(\.signInReveal) private var reveal

  func body(content: Content) -> some View {
    if !reveal.isComplete {
      let timing = IntroTiming.current
      content.shadow(color: .black.opacity(timing.inkShadowOpacity * timing.inkShadow(at: reveal.frame.rippleTime)), radius: 3, y: 1)
    } else {
      content
    }
  }
}

private struct SignInRevealModifier: ViewModifier {
  let part: IntroPart
  @Environment(\.signInReveal) private var reveal

  func body(content: Content) -> some View {
    let state = reveal.state(part)
    content
      .opacity(state.opacity)
      .scaleEffect(state.scale)
      .offset(x: state.dx, y: state.dy)
      .blur(radius: state.blur)
  }
}

enum SignInIntroWord { case name, title }

/// Starts larger at its spot on the ripple's glass (`IntroTiming.nameY`/`titleY`, card points) and glides to where the
/// column puts it.
private struct SignInIntroGlide: ViewModifier {
  let word: SignInIntroWord
  @Environment(\.signInReveal) private var reveal
  @Environment(\.signInIntroTitleFrame) private var titleFrame
  @Environment(\.signInIntroModel) private var model
  /// Its place in the card, unmoved (read outside the move).
  @State private var frame = CGRect.zero

  func body(content: Content) -> some View {
    let timing = IntroTiming.current
    let m = reveal.isComplete ? 1 : timing.glide(at: reveal.frame.signTime)
    let middle = Metrics.signInWindowSize.width / 2
    // The name's left edge on the line's (the mark over "welcome", the line on one row on the glass), whatever the
    // wordmark's length; `nameX` until the line has a place.
    let lineWidth = titleFrame.width + SignInWelcomeTitle.oneRowExtra()
    let nameX = titleFrame == .zero ? timing.nameX
      : middle - lineWidth * timing.titleScale / 2 + frame.width * timing.nameScale / 2
    let scale = word == .name ? timing.nameScale : timing.titleScale
    // `nameY` was tuned for a 22 pt logo: a taller one rises by its extra height, so its bottom keeps its gap to the line.
    let nameY = timing.nameY - max(0, frame.height - 22) * scale / 2
    let to = word == .title ? CGPoint(x: middle, y: timing.titleY)
      : timing.dewType >= 0 ? dewPlace(timing, middle: middle, nameY: nameY, scale: scale)
      : CGPoint(x: nameX, y: nameY)
    let k = scale + (1 - scale) * m
    let center = CGPoint(x: frame.midX + (to.x - frame.midX) * (1 - m), y: frame.midY + (to.y - frame.midY) * (1 - m))
    ringRevealed(content, center: center, scale: k)
      .scaleEffect(k)
      .offset(x: (to.x - frame.midX) * (1 - m), y: (to.y - frame.midY) * (1 - m))
      .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SignInCardMetrics.space)) } action: { frame = $0 }
      .preference(key: SignInIntroTitleFrameKey.self, value: word == .title ? frame : .zero)
  }

  /// The mark and "Dew" on the glass (`IntroTiming.dewType`): the mark alone at the glass's middle, the pair kept centred
  /// as "Dew" types in beside it, then rising to its place above the line, centred too.
  private func dewPlace(_ timing: IntroTiming, middle: CGFloat, nameY: CGFloat, scale: CGFloat) -> CGPoint {
    let t = reveal.frame.writeTime
    // What isn't typed yet, right of the mark: the pair shifts right by half of it, so what shows is centred.
    let untyped = max(0, frame.width - SignInLogo.cardTile) * (1 - timing.dewTyped(at: t))
    let glassMiddle = Metrics.signInWindowSize.height / 2
    return CGPoint(x: middle + untyped / 2 * scale, y: glassMiddle + (nameY - glassMiddle) * timing.dewLift(at: t))
  }

  /// The name in where the ring wiping the glass's dew has passed (`IntroTiming.nameByRing`): a disc from the card's
  /// middle as wide as the ring, soft-edged as its wipe, in the name's own space (drawn at `center`, `scale` times its
  /// size).
  /// The name masked by the ring (the line isn't: a mask would cut it where its one row reaches past its frame).
  @ViewBuilder private func ringRevealed(_ content: Content, center: CGPoint, scale: CGFloat) -> some View {
    if word == .name {
      content.mask { ringMask(center: center, scale: scale) }
    } else {
      content
    }
  }

  /// Reaching past the name's frame (by `Self.maskRoom`), so its shadows aren't cut. Hidden while the intro plays until
  /// the ring and the name's place are both known (`IntroNameMask`).
  @ViewBuilder private func ringMask(center: CGPoint, scale: CGFloat) -> some View {
    let room = Self.maskRoom
    let card = Metrics.signInWindowSize
    // The card's middle in the name's space.
    let c = CGPoint(x: frame.width / 2 + (card.width / 2 - center.x) / scale,
                    y: frame.height / 2 + (card.height / 2 - center.y) / scale)
    let far = [CGPoint(x: 0, y: 0), CGPoint(x: frame.width, y: 0), CGPoint(x: 0, y: frame.height),
               CGPoint(x: frame.width, y: frame.height)].map { hypot($0.x - c.x, $0.y - c.y) }.max()!
    switch IntroNameMask.at(isComplete: reveal.isComplete, nameByRing: IntroTiming.current.nameByRing,
                            rippleTime: reveal.frame.rippleTime, ring: model?.ring, scale: scale,
                            reach: frame.width > 0 ? far + room : nil) {
    case .open:
      Color.black.padding(-room)
    case .hidden:
      Color.clear
    case let .ring(r, soft):
      RadialGradient(stops: [.init(color: .black, location: max(0, (r - soft) / r)), .init(color: .clear, location: 1)],
                     center: UnitPoint(x: (c.x + room) / (frame.width + 2 * room), y: (c.y + room) / (frame.height + 2 * room)),
                     startRadius: 0, endRadius: r)
        .padding(-room)
    }
  }

  private static let maskRoom: CGFloat = 16
}

/// The card's left column, and its coordinate space (the card's: the window's).
enum SignInCardMetrics {
  static let columnWidth: CGFloat = 310
  static let space = "signInCard"
}

/// The sign-in modal in the app (`SignInModalView`): the card's column on its own, 310 pt with 35 either side and 32
/// above and below, at a fixed height (`ModalLayout.signInSize`), in the dialogs' corners (design rule K8).
enum SignInModalMetrics {
  static let inset: CGFloat = 35
  static let verticalInset: CGFloat = 32
  /// Above and below the step alone, in a window too short for the whole card.
  static let compactInset: CGFloat = 24
  static let height = ModalLayout.signInSize.height
  static let cornerRadius: CGFloat = 18
}

/// The card's colours. The spark's strokes are the brand's mandarin, raspberry and fig from the design system's catalog,
/// their light values in both appearances (as the approved images); the actions are flat mandarin (
/// no gradients on buttons and actions), the design system's own, so deeper in light and softer in dark like the rest of
/// the app.
enum SignInCardColors {
  static let mandarin = BrandColor.mandarin.color(dark: false)
  static let raspberry = BrandColor.raspberry.color(dark: false)
  static let fig = BrandColor.fig.color(dark: false)
  /// The arrow's, the main actions' and the setup's controls' fill (the radios, checks, switches, step and badges).
  static let accent = BrandColor.mandarin.color
  /// What sits on `accent` (labels, the arrow, checks): the window's background (2026-10-30): paper in light, ink on
  /// dark's softer mandarin.
  static let onAccent = Color.staticBackground
}

/// The card's layout: the left column (logo at the top, `middle` between, the footer at the bottom) and `slot` on the
/// right, on the window's glass.
struct SignInCard<Middle: View, Slot: View>: View {
  /// The window's corners (`WindowCorners`): the card is the window.
  let cornerRadius: CGFloat
  @ViewBuilder let middle: Middle
  @ViewBuilder let slot: Slot
  @State private var titleFrame = CGRect.zero
  @Environment(\.signInReveal) private var reveal

  var body: some View {
    HStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 0) {
        SignInLogo().signInIntroInkShadow().signInIntroGlide(.name).padding(.top, 37)
        Spacer()
        middle
        Spacer()
        SignInFooter().signInReveal(.footer)
      }
      .frame(width: SignInCardMetrics.columnWidth)
      .padding(.horizontal, 34)
      .padding(.vertical, 30)
      .onPreferenceChange(SignInIntroTitleFrameKey.self) { titleFrame = $0 }
      .environment(\.signInIntroTitleFrame, titleFrame)
      slot
        .padding(20)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .coordinateSpace(.named(SignInCardMetrics.space))
    .background {
      SignInIntroGlass(cornerRadius: cornerRadius)
        .environment(\.maxGlassOverDesktop, true)   // the card is the window, right on the desktop
    }
    // In the window's corners (in the intro, dark showed a square hairline and lighter corner wedges otherwise).
    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    // In the intro only its Get started takes a click (the rest is still out of sight), and only it is a screen
    // reader's: the fields under the intro would be read out unseen.
    .allowsHitTesting(reveal.isComplete)
    .accessibilityHidden(!reveal.isComplete)
    .overlay { SignInWelcomeButton() }
  }
}

/// The welcome's Get started (2026-11-03): under "welcome home" on the intro's glass, while the light waits on
/// the wall; pressed (or Return), the intro plays on to the sign-in (`SignInIntro.resume`). Paper on the gold glass, as
/// the card's own buttons' paper and ink.
struct SignInWelcomeButton: View {
  /// Its middle, in card points: under the line on the glass.
  static let centerY: CGFloat = 378
  static let size = CGSize(width: 200, height: 40)
  @Environment(\.signInReveal) private var reveal
  @Environment(\.signInIntroModel) private var model
  @State private var hovering = false

  var body: some View {
    let shown = reveal.isComplete ? 0 : reveal.frame.welcome
    if shown > 0.001 {
      Button { model?.resume?() } label: {
        HStack(spacing: 7) {
          Text("Get started")
          // Leans on towards the sign-in under the pointer.
          Image(systemName: "arrow.right").font(.system(size: 12, weight: .semibold)).offset(x: hovering ? 2 : 0)
        }
      }
      .buttonStyle(Style(hovering: hovering))
      // Pointer action: none — the hover look
      .onHover { hovering = $0 }
      .opacity(shown)
      .offset(y: 8 * (1 - shown))
      .blur(radius: reveal.frame.holding ? 3 * (1 - shown) : 0)
      .allowsHitTesting(reveal.frame.holding)
      .position(x: Metrics.signInWindowSize.width / 2, y: Self.centerY)
      .e2eFrame("signin.getStarted")
    }
  }

  private struct Style: ButtonStyle {
    let hovering: Bool

    func makeBody(configuration: Configuration) -> some View {
      let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
      return configuration.label
        .font(.system(size: 14, weight: .semibold))
        .foregroundStyle(Color(red: 0.24, green: 0.15, blue: 0.08))
        .frame(width: SignInWelcomeButton.size.width, height: SignInWelcomeButton.size.height)
        .background {
          shape.fill(Color.white.opacity(hovering ? 1 : 0.9))
            .shadow(color: Color(red: 0.3, green: 0.15, blue: 0.02).opacity(0.25), radius: 10, y: 4)
        }
        .contentShape(shape)
        .opacity(configuration.isPressed ? 0.85 : 1)
        .scaleEffect(configuration.isPressed ? 0.985 : 1)
        // motion: as designed — the sign-in card belongs to the first-launch intro
        .animation(.easeOut(duration: 0.15), value: hovering)
        .dewButtonPointer()
    }
  }
}

/// The card's glass, and the preview's on it: the frame's fill (the static background, 65 % light / 85 % dark) in
/// regular Liquid Glass with a `GlassRim`, as `PanelGlass` does; the solid background before macOS 26. `shadow`: the
/// floating panel's shadow under it, for glass sitting on the card (`shadowRecipe`: the sign-in card's app preview,
/// which plays in the first-launch intro, keeps the intro's frozen one, `.intro`, design rule X8).
struct SignInGlass: View {
  let cornerRadius: CGFloat
  var shadow = false
  var shadowRecipe: GlassPanelShadowRecipe = .downward

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    ZStack {
      if LiquidGlass.isAvailable {
        FrameGlass(fill: .staticBackground, shape: shape)
          .overlay { GlassRim(cornerRadius: cornerRadius) }
      } else {
        shape.fill(Color.staticBackground)
          .overlay { shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 1) }
      }
    }
    .background { if shadow { GlassPanelShadow(shape: shape, recipe: shadowRecipe) } }
  }
}

/// The card's glass in the intro (`SignInCardReveal`): it comes in over the ripple's sheet (dark: its frost ahead of its
/// tint, so the desktop is frosted out before it darkens), a band of light crosses it, and the sunrise's glow lingers
/// low in it as the sheet leaves; all under the type. At rest, `SignInGlass`.
struct SignInIntroGlass: View {
  /// Zero's dark value, which the dark tint ends on (the card's ink in dark).
  private static let ink = BrandColor.zero.rgba(dark: true)
  let cornerRadius: CGFloat
  @Environment(\.signInReveal) private var reveal
  @Environment(\.colorScheme) private var colorScheme
  /// The intro played in this card: its last frame stays as it is, and the neutral frost comes in after it.
  @State private var introPlayed = false
  @State private var frostIn = false

  var body: some View {
    if reveal.isComplete {
      SignInGlass(cornerRadius: cornerRadius)
        .overlay {
          // At rest, the setup card's neutral glass.
          // The intro is left as it is: after it, the frost fades in rather than switching under the last frame.
          if SetupGlassLook.neutral {
            SetupNeutralFrost(cornerRadius: cornerRadius)
              .opacity(introPlayed && !frostIn ? 0 : 1)
              .onAppear {
                guard introPlayed else { return }
                withAnimation(.easeInOut(duration: 0.6)) { frostIn = true }
              }
          }
        }
    } else {
      let timing = IntroTiming.current
      let frame = reveal.frame
      let dark = colorScheme == .dark
      let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
      ZStack {
        if timing.glassRadial > 0, frame.glass < 1 {
          // Condensing from the words outward: a soft-edged disc that grows past the card's corners.
          SignInGlass(cornerRadius: cornerRadius)
            .mask {
              Circle().fill(.black).frame(width: 40 + 2600 * frame.glass, height: 40 + 2600 * frame.glass)
                .blur(radius: 70).position(x: Metrics.signInWindowSize.width / 2, y: 250)
            }
            .opacity(min(1, frame.glass * 2.5))
        } else if dark, timing.glassBlurLeadDark > 0, frame.glass < 1, LiquidGlass.isAvailable {
          // Both fading in together left the desktop showing through a grey card. The tint on its own ramp, passing
          // through a smoky violet (a neutral grey at half strength went olive over a violet desktop) to the ink.
          let tint = timing.darkTint(at: frame.rippleTime, glass: frame.glass), w = tint * tint
          let violet = (r: 0.26, g: 0.2, b: 0.45), ink = Self.ink
          shape.fill(Color.clear).liquidGlass(in: shape).opacity(frame.frost)
          shape.fill(Color(red: violet.r + (ink.r - violet.r) * w, green: violet.g + (ink.g - violet.g) * w,
                           blue: violet.b + (ink.b - violet.b) * w).opacity(Palette.glassFillOpacity(dark: true)))
            .opacity(tint)
          GlassRim(cornerRadius: cornerRadius).opacity(frame.glass)
        } else {
          SignInGlass(cornerRadius: cornerRadius).opacity(frame.glass)
        }
        if let band = timing.band(at: frame.rippleTime, dark: dark) {
          GeometryReader { proxy in
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .white.opacity(band.strength), location: 0.5),
                                   .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing)
              .frame(width: band.width, height: proxy.size.height * 2)
              .rotationEffect(.degrees(20))
              .offset(x: -300 + (proxy.size.width + 600) * band.position, y: -proxy.size.height / 2)
              .blendMode(.plusLighter)
          }
          .clipShape(shape)
        }
        let glow = timing.sunGlow(at: frame.rippleTime, dark: dark, glass: frame.glass)
        if glow.strength > 0.001 {
          let colors = glow.dark
            ? [Color(red: 1, green: 0.56, blue: 0.37), Color(red: 1, green: 0.56, blue: 0.37).opacity(0.3), .clear]
            : [Color(red: 1, green: 0.62, blue: 0.3), Color(red: 1, green: 0.45, blue: 0.4).opacity(0.5), .clear]
          RadialGradient(colors: colors, center: UnitPoint(x: timing.sunGlowX, y: timing.sunGlowY), startRadius: 0, endRadius: 520)
            .opacity(glow.strength)
            .blendMode(glow.dark ? .plusLighter : .normal)
            .clipShape(shape)
        }
      }
      .allowsHitTesting(false)
      .onAppear { introPlayed = true }
    }
  }
}

/// The Dew logo: the app's icon and its name. On the card it fills a 104 × 48.5 pt box at the column's top left:
/// a 42 pt tile, the name at 25 pt, its capitals' middle on the tile's. The tile's cream plate melts into the
/// glass, so a hairline and a soft shadow hold its edge. In the intro the mark spins and springs in, then the name comes
/// in beside it, written in the intro's ink.
struct SignInLogo: View {
  /// The card's tile.
  static let cardTile: CGFloat = 42
  var tile: CGFloat = Self.cardTile
  var nameSize: CGFloat = 25
  var spacing: CGFloat = 9
  @Environment(\.signInReveal) private var reveal
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    HStack(spacing: spacing) {
      if reveal.isComplete {
        mark
        name(Text(verbatim: "Dew").foregroundStyle(.primary))
      } else {
        let timing = IntroTiming.current
        let t = reveal.frame.writeTime
        // Brought in by the ring wiping the dew instead (`SignInIntroGlide`): in place from the start.
        let byRing = timing.nameByRing > 0
        let mark = byRing ? (rotation: 0, scale: 1, opacity: 1) : timing.mark(at: t)
        let word = byRing ? (opacity: 1, dx: 0, blur: 0, mask: nil) : timing.word(at: t)
        self.mark
          .rotationEffect(.degrees(mark.rotation))
          .scaleEffect(mark.scale)
          .opacity(mark.opacity)
        name(Text(inked))
          .modifier(SignInIntroWordReveal(word: word))
      }
    }
    .accessibilityElement(children: .combine)
  }

  private var mark: some View {
    let shape = RoundedRectangle(cornerRadius: tile * 0.225, style: .continuous)
    let dark = colorScheme == .dark
    return DewLogoImage().frame(width: tile, height: tile)
      .overlay { shape.strokeBorder(dark ? Color.white.opacity(0.14) : Color.black.opacity(0.07), lineWidth: 0.5) }
      .shadow(color: .black.opacity(dark ? 0.3 : 0.12), radius: tile / 24 + 0.6, y: tile / 40 + 0.3)
  }

  /// The name, its capitals centred on the tile (not its line box, which hangs below them).
  private func name(_ text: Text) -> some View {
    let capHeight = NSFont(name: DewFont.brandPostScriptName(for: .semibold), size: nameSize)?.capHeight ?? nameSize * 0.7
    return text.font(DewFont.display(nameSize, weight: .semibold))
      .alignmentGuide(VerticalAlignment.center) { $0[.firstTextBaseline] - capHeight / 2 }
  }

  /// The wordmark, each letter in its own ink (glyphs 1–7 of the wipe at most; the mark is 0).
  private var inked: AttributedString {
    var text = AttributedString()
    for (i, letter) in "Dew".enumerated() {
      var glyph = AttributedString(String(letter))
      let ink = SignInIntroInk.glyph(1 + i, reveal.frame, dark: colorScheme == .dark) ?? .primary
      // Typed in beside the mark once the ring has shown it (`IntroTiming.dewType`).
      glyph.foregroundColor = ink.opacity(IntroTiming.current.dewLetterOpacity(at: reveal.frame.writeTime, index: i))
      text += glyph
    }
    return text
  }
}

/// The name beside the mark coming in: wiped in (a soft edge sweeping across it) or, blurred and faded (nothing
/// hard-edged: a mask on a blurred word left an outline).
private struct SignInIntroWordReveal: ViewModifier {
  let word: (opacity: Double, dx: Double, blur: Double, mask: (Double, Double)?)

  func body(content: Content) -> some View {
    if let mask = word.mask {
      content
        .mask {
          LinearGradient(stops: [.init(color: .black, location: mask.0), .init(color: .clear, location: mask.1)],
                         startPoint: .leading, endPoint: .trailing)
        }
        .offset(x: word.dx)
        .blur(radius: word.blur)
    } else {
      content
        .compositingGroup()
        .blur(radius: word.blur)
        .opacity(word.opacity)
        .offset(x: word.dx)
    }
  }
}

/// The words' ink in the intro: white on the ripple's glass, turning to the card's text colour as its glass comes in
/// (light: white → black at the label's 85 %, glyph by glyph); dark keeps it white.
enum SignInIntroInk {
  static func color(_ ink: Double?, dark: Bool) -> Color? {
    guard let k = ink else { return nil }
    return dark ? Color.white.opacity(0.92) : Color(red: 1 - k, green: 1 - k, blue: 1 - k).opacity(1 - 0.15 * k)
  }

  /// Glyph `i`'s ink at `frame` (`IntroTiming.inkGlyph`); nil at rest: the text colour.
  static func glyph(_ i: Int, _ frame: IntroFrame, dark: Bool) -> Color? {
    guard frame.ink != nil else { return nil }
    return color(dark ? 0 : IntroTiming.current.inkGlyph(i, at: frame.rippleTime), dark: dark)
  }
}

/// "welcome home", on two lines, with the brand's three-stroke spark at its top right. In the intro it types itself in,
/// a letter at a time in the intro's ink, laid out as at rest from the first letter so nothing shifts; then the strokes
/// pop. On the intro's glass it's one row ("Dew", then "welcome home" on one line, then Get started), "home" beside
/// "welcome", centred where the two lines are; it drops to its own line as the words glide into place.
struct SignInWelcomeTitle: View {
  var size: CGFloat = 50
  @Environment(\.signInReveal) private var reveal
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    // 1 on the glass (one row), 0 in place (two lines).
    let row = reveal.isComplete ? 0 : 1 - IntroTiming.current.glide(at: reveal.frame.signTime)
    lettering
      .font(DewFont.display(size, weight: .bold))
      .lineSpacing(-size * 0.18)
      .fixedSize()
      .textRenderer(OneRow(row: row, space: Self.spaceWidth(size)))
      .overlay(alignment: .topTrailing) { SignInSpark(size: size).offset(x: Self.oneRowExtra(size) / 2 * row) }
      .accessibilityLabel(Text(verbatim: "welcome home"))
  }

  /// How far "home" still has to go at `row` (1 on one row, 0 in place), down and across (each 1 → 0): one arc, falling
  /// away from "welcome" first and swinging under it as it lands, so it never runs over it and never turns a corner.
  static func homeSlide(_ row: Double) -> (down: Double, across: Double) {
    let p = IntroEase.clamp01(1 - row)
    return (pow(1 - p, 3), 1 - p * p)
  }

  /// How much wider the line is on one row than on two: a space and "home".
  static func oneRowExtra(_ size: CGFloat = 50) -> CGFloat {
    spaceWidth(size) + width("home", size)
  }

  private static func spaceWidth(_ size: CGFloat) -> CGFloat { width(" ", size) }

  private static func width(_ text: String, _ size: CGFloat) -> CGFloat {
    guard let font = NSFont(name: DewFont.brandPostScriptName(for: .bold), size: size) else { return size * 0.3 * CGFloat(text.count) }
    return (text as NSString).size(withAttributes: [.font: font]).width
  }

  /// The second line beside the first (`row` 1) or under it (0), the row centred where the two lines are.
  private struct OneRow: TextRenderer {
    var row: Double
    let space: CGFloat

    var animatableData: Double {
      get { row }
      set { row = newValue }
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
      let lines = Array(layout)
      guard row > 0, lines.count == 2 else {
        for line in lines { context.draw(line) }
        return
      }
      let first = lines[0].typographicBounds, second = lines[1].typographicBounds
      let slide = SignInWelcomeTitle.homeSlide(row)
      // The row stays centred as it closes up, on the glide's own clock, so "welcome" only ever moves one way.
      let shift = -(space + second.width) / 2 * row
      var a = context
      a.translateBy(x: shift, y: 0)
      a.draw(lines[0])
      var b = context
      b.translateBy(x: shift + (first.width + space) * slide.across, y: (first.origin.y - second.origin.y) * slide.down)
      b.draw(lines[1])
    }
  }

  @ViewBuilder private var lettering: some View {
    if reveal.isComplete {
      Text(verbatim: "welcome\nhome").foregroundStyle(.primary)
    } else {
      Text(typed)
    }
  }

  /// Each letter in its own ink (glyphs 8–18 of the wipe), at its own fade.
  private var typed: AttributedString {
    let timing = IntroTiming.current
    var text = AttributedString()
    var index = 0
    for (line, word) in ["welcome", "home"].enumerated() {
      if line > 0 { text += AttributedString("\n") }
      for letter in word {
        var typed = AttributedString(String(letter))
        let ink = SignInIntroInk.glyph(8 + index, reveal.frame, dark: colorScheme == .dark) ?? .primary
        typed.foregroundColor = ink.opacity(timing.letterOpacity(at: reveal.frame.writeTime, index: index, line: line))
        text += typed
        index += 1
      }
    }
    return text
  }
}

/// One of the title's three strokes popping in.
private struct SignInIntroStroke: ViewModifier {
  let index: Int
  @Environment(\.signInReveal) private var reveal

  func body(content: Content) -> some View {
    let pop = reveal.isComplete ? (scale: 1.0, opacity: 1.0) : IntroTiming.current.stroke(at: reveal.frame.writeTime, index: index)
    content.scaleEffect(pop.scale).opacity(pop.opacity)
  }
}

/// The brand's three strokes at the top right of a hero line ("welcome home", setup's "you're in,"), for type of `size`.
/// In the sign-in intro they pop in one after another (`SignInIntroStroke`); everywhere else they're simply there.
struct SignInSpark: View {
  let size: CGFloat

  var body: some View {
    ZStack {
      Capsule().fill(SignInCardColors.fig).frame(width: size * 0.06, height: size * 0.22)
        .rotationEffect(.degrees(10)).offset(x: -size * 0.06, y: -size * 0.04)
        .modifier(SignInIntroStroke(index: 0))
      Capsule().fill(SignInCardColors.raspberry).frame(width: size * 0.06, height: size * 0.2)
        .rotationEffect(.degrees(55)).offset(x: size * 0.06, y: size * 0.04)
        .modifier(SignInIntroStroke(index: 1))
      Capsule().fill(SignInCardColors.mandarin).frame(width: size * 0.06, height: size * 0.16)
        .rotationEffect(.degrees(95)).offset(x: size * 0.1, y: size * 0.2)
        .modifier(SignInIntroStroke(index: 2))
    }
    .offset(x: size * 0.22, y: -size * 0.08)
    .accessibilityHidden(true)
  }
}

/// A step's heading in the column, where "welcome home" was ("Check your email").
struct SignInStepTitle: View {
  let text: String

  var body: some View {
    Text(text)
      .font(DewFont.display(30, weight: .bold))
      .foregroundStyle(.primary)
      .fixedSize(horizontal: false, vertical: true)
  }
}

/// A step's line under its title, grey ("You're in. This name goes on your Dew account.").
struct SignInStepText: View {
  let text: String

  var body: some View {
    Text(verbatim: text)
      .font(.system(size: 14))
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
  }
}

/// The column's buttons, full width: Google's light glass, Apple's black (white in dark), flat mandarin with an ink label
/// for a step's main action, and a quiet one for the rest. Setup's steps: `action`, the step's main action (40 pt,
/// semibold, a soft mandarin shadow; never faded), and `quiet`, plain text under it ("Start fresh", "Not now").
struct SignInCardButtonStyle: ButtonStyle {
  enum Kind { case google, apple, primary, secondary, action, quiet }
  let kind: Kind
  init(_ kind: Kind) { self.kind = kind }

  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.isEnabled) private var isEnabled

  @ViewBuilder
  func makeBody(configuration: Configuration) -> some View {
    Group {
      switch kind {
      case .action: action(configuration)
      case .quiet: quiet(configuration)
      default: card(configuration)
      }
    }
    .dewButtonPointer()
  }

  private func card(_ configuration: Configuration) -> some View {
    let dark = colorScheme == .dark
    let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
    return configuration.label
      .font(.system(size: 14, weight: .medium))
      .lineLimit(1)
      .frame(maxWidth: .infinity)
      .padding(.vertical, 10)
      .padding(.horizontal, 12)
      .foregroundStyle(foreground(dark: dark))
      .background {
        switch kind {
        case .apple:
          shape.fill(dark ? Color.white : Color.black)
        case .primary:
          shape.fill(SignInCardColors.accent)
        default:
          shape.fill(Color.white.opacity(dark ? 0.1 : 0.75))
            .overlay { shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 1) }
        }
      }
      .contentShape(shape)
      .opacity(isEnabled ? (configuration.isPressed ? 0.82 : 1) : 0.5)
      .scaleEffect(configuration.isPressed ? 0.985 : 1)
  }

  private func action(_ configuration: Configuration) -> some View {
    let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
    return configuration.label
      .font(.system(size: 14, weight: .semibold))
      .foregroundStyle(SignInCardColors.onAccent)
      .lineLimit(1)
      .frame(maxWidth: .infinity)
      .frame(height: 40)
      .background {
        // Flat: no shadow in the accent (no glow under action buttons).
        shape.fill(SignInCardColors.accent)
      }
      .contentShape(shape)
      .opacity(configuration.isPressed ? 0.85 : 1)
      .scaleEffect(configuration.isPressed ? 0.985 : 1)
  }

  private func quiet(_ configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 13, weight: .medium))
      .foregroundStyle(.secondary)
      .lineLimit(1)
      .frame(maxWidth: .infinity)
      .frame(height: 30)
      .contentShape(Rectangle())
      .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
  }

  private func foreground(dark: Bool) -> Color {
    switch kind {
    case .google, .secondary, .quiet: return .primary
    case .apple: return dark ? .black : .white
    case .primary, .action: return SignInCardColors.onAccent
    }
  }
}

/// A field in its well with the arrow that sends it (the email, a pasted link, a name).
struct SignInFieldRow<Field: View>: View {
  /// E2E ids of the field's well (a probe on a plain text field itself lands in the field's own scroll view) and of
  /// the arrow.
  let fieldID: String
  let buttonID: String
  var disabled = false
  /// A click in the well, around the field: focus it.
  var focus: () -> Void = {}
  let submit: () -> Void
  @ViewBuilder let field: Field
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let dark = colorScheme == .dark
    let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
    HStack(spacing: 8) {
      field
        .textFieldStyle(.plain)
        .font(.system(size: 14))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background {
          shape.fill(Color.primary.opacity(dark ? 0.08 : 0.05))
            .overlay { shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 1) }
            .contentShape(shape)
            .onTapGesture(perform: focus)
        }
        .e2eFrame(fieldID)
      Button(action: submit) {
        Image(systemName: "arrow.right")
          .font(.system(size: 14, weight: .semibold))
          .foregroundStyle(SignInCardColors.onAccent)
          .frame(width: 40, height: 38)
          .background { shape.fill(SignInCardColors.accent) }
          .contentShape(shape)
      }
      .buttonStyle(SignInPressStyle())
      .disabled(disabled)
      .accessibilityLabel(Text(verbatim: "Continue"))
      .e2eFrame(buttonID)
    }
  }
}

/// A press on a button that draws its own look (the arrow).
struct SignInPressStyle: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .opacity(isEnabled ? (configuration.isPressed ? 0.82 : 1) : 0.5)
      .scaleEffect(configuration.isPressed ? 0.97 : 1)
      .dewButtonPointer()
  }
}

/// "or", between the providers and the email.
struct SignInOrDivider: View {
  var body: some View {
    HStack(spacing: 8) {
      Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1)
      Text("or").font(.system(size: 12)).foregroundStyle(.secondary)
      Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1)
    }
  }
}

/// "© Computer Agent Labs, Inc. <year> · Privacy Policy" (the policy opens in the default browser: signed out, the app
/// has no pages to open it in; the modal in the app passes `open`, a page of its own).
struct SignInFooter: View {
  var open: (() -> Void)?

  var body: some View {
    HStack(spacing: 0) {
      Text(verbatim: "© Computer Agent Labs, Inc. \(Calendar.current.component(.year, from: Date())) · ")
      Button { if let open { open() } else { NSWorkspace.shared.open(DewURLs.privacyPolicy) } } label: {
        Text("Privacy Policy").underline()
      }
      .buttonStyle(.dewPlain)
      .e2eFrame("signin.privacyPolicy")
    }
    .font(.system(size: 11))
    .foregroundStyle(.secondary.opacity(0.8))
  }
}
