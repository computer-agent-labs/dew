import AppKit
import DewCore
import SwiftUI

// The Tips cards: one card in two sizes, built from Dew's own parts. The hint card is
// the small size, the tour's the large one (`TourCardView`); both are this file's pieces.
// - The surface is a toast's: Dew's Liquid Glass (`FrameGlass`) tinted with `palette.background` (65 % light / 85 %
//   dark / Ink glass in incognito) and the rows' emboss. No rim, no gradient, no rail.
// - The title is the setup's face (the brand font bold, `SetupTitle`), the words the system's, as on the setup's steps.
// - The last row is the same on both sizes (`HintActions`): the quiet action as words at the left ("Later", "Skip
//   tour"), the main one a small flat button at the right ("Got it!", "Show me", "Done"): the setup's pair.
// - The glyph sits in a small disc at the top right, softly in the card's colour; done, the disc fills and shows a ✓.
// Also: the playful names, the tooltip's tip toward the control (the tour: a line to a ring), key caps in the
// sentence, 300 pt wide so a card sits beside a sidebar row.

/// Where a card is in its life: what its entrance and exit animate between (`HintStageEffect`).
enum HintStage: Equatable {
  /// Placed, before its entrance.
  case hidden
  case shown
  /// Fading out: dismissed or withdrawn.
  case leaving
  /// The person just did what it teaches: a ✓ takes the words' place for a moment.
  case mastered
  /// Then it shrinks toward its control ("going home").
  case home
}

/// The colours a card's parts are drawn in, on its glass.
struct HintInk {
  var title: Color
  var body: Color
  /// The main button ("Got it!", "Show me", "Done") and the ✓'s disc: the fill and what sits on it.
  var mainFill: Color
  var mainLabel: Color
  /// The quiet action ("Later", "Skip tour").
  var quietLabel: Color
  /// The glyph on its soft disc: the card's colour, where it reads.
  var discInk: Color

  /// On the frame's glass, for a card whose colour is `colour` (the accent; a tour step's): the labels' ink, the colour
  /// on the main button with `onAccentFill` on it.
  @MainActor
  static func onGlass(_ palette: Palette, colour: Color? = nil, increasedContrast: Bool) -> HintInk {
    let colour = colour ?? palette.accent
    return HintInk(title: .primary, body: Color.primary.opacity(increasedContrast ? 1 : 0.8), mainFill: colour,
                   mainLabel: onAccentFill(palette, on: colour, increasedContrast: increasedContrast),
                   quietLabel: Color.primary.opacity(increasedContrast ? 1 : 0.7),
                   discInk: colour.readable(on: palette.background, minimum: increasedContrast ? 7 : 3))
  }

  /// Ink on a part filled with the accent or a tour step's colour ("Got it!", "Start browsing", the glyph, the ✓):
  /// `Color.staticBackground` in Magic mode (outside incognito, where `palette.background` tints with the wallpaper or
  /// page colour and turned button labels purple), and `palette.background` everywhere else (Light, Dark, Auto, Custom
  /// themes, and incognito). With Increase Contrast its lightness moves until it reads at 7:1 on `fill`
  /// (`Color.readable`); the fill is never reshaded.
  @MainActor
  static func onAccentFill(_ palette: Palette, on fill: Color? = nil, increasedContrast: Bool = false) -> Color {
    let base = palette.setting == .magic && !palette.incognito ? Color.staticBackground : palette.background
    return increasedContrast ? base.readable(on: fill ?? palette.accent, minimum: 7) : base
  }
}

/// A card's title face: the setup's (the brand font bold), or the toasts' rounded bold (`HintLook.titleFace`).
enum HintType {
  static func title(_ size: CGFloat) -> Font {
    HintLook.titleFace == .rounded ? .system(size: size, weight: .bold, design: .rounded) : DewFont.display(size, weight: .bold)
  }

  /// The same face for measuring (`HintCardView.titleLines`).
  static func titleNSFont(_ size: CGFloat) -> NSFont {
    let system = NSFont.systemFont(ofSize: size, weight: .bold)
    if HintLook.titleFace == .rounded {
      return system.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? system
    }
    DewFont.registerBundledFonts()
    return NSFont(name: DewFont.brandPostScriptName(for: .bold), size: size) ?? system
  }
}

struct HintCardView: View {
  let model: HintCardModel
  var side: Edge?
  var tip: HintCardTip?
  var stage: HintStage = .shown
  /// Snapshots only: what's under the card in the main window, drawn under its glass (`HintPresenter.backdrop`).
  var backdrop: NSImage?
  var gotIt: () -> Void = {}
  var later: () -> Void = {}
  var turnOffTips: (() -> Void)?

  @Environment(Palette.self) private var palette
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.animationPolicy) private var policy

  /// The glyph's disc, and the ✓'s.
  static let disc: CGFloat = 26

  var body: some View {
    let ink = HintInk.onGlass(palette, increasedContrast: contrast == .increased)
    let shape = HintCardShape(side: side, tip: tip)
    let celebrating = stage == .mastered || stage == .home
    HintA2StripBody(model: model, ink: ink, mastered: celebrating, gotIt: gotIt)
      .frame(width: 244, alignment: .leading)
      .padding(.horizontal, 11)
      .padding(.vertical, 9)
      .padding(side.map { Edge.Set($0) } ?? [], HintCardMetrics.tipLength)
      .clipShape(shape)
      // The words come in over the glass, which is there from the first frame (`HintCardSurface`).
      .modifier(HintAppears(stage: stage))
      .background { HintCardSurface(shape: shape, backdrop: backdrop, stage: stage) }
      .contentShape(shape)
      .animation(policy(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.32, dampingFraction: 0.62)), value: celebrating)
      .accessibilityElement(children: .contain)
      .accessibilityLabel("Tip")
      .turnOffTipsMenu(turnOffTips, mastered: celebrating)
      .accessibilityIdentifier("hint.card")
  }
}

/// A card's last row, the same on both sizes: the quiet action as words at the left, the main one a small flat button
/// at the right (the setup's pair: `SignInCardButtonStyle` `quiet` and `action`).
/// The card's second button says "Later".
struct HintActions: View {
  struct Action {
    var title: String
    /// Its accessibility and E2E id (`hint.card.gotIt`, `tour.card.skip` …).
    var id: String
    var perform: () -> Void
  }

  var quiet: Action?
  var main: Action?
  let ink: HintInk
  /// Both actions at the row's right (the tour's dots are at its left then): `HintLook.footer`.
  var grouped = false
  /// One main action across the whole row, with no quiet one (the tour's last card).
  var wide = false
  @Environment(\.colorSchemeContrast) private var contrast

  /// The quiet action's ink and type (`HintLook.quiet`).
  private var quietLook: (colour: Color, size: CGFloat, weight: Font.Weight) {
    if contrast == .increased { return (ink.quietLabel, 13, .medium) }
    switch HintLook.quiet {
    case .now: return (ink.quietLabel, 13, .medium)
    // Regular, not medium: the weight marks quiet from loud, with no new size. 60 %, not the 50 % that
    // was judged: that was about 3.2 : 1 on a light card, and these words are the way out of a card; this is about
    // 4.5 : 1.
    case .light: return (Color.primary.opacity(0.6), 13, .regular)
    case .small: return (Color.primary.opacity(0.55), 12, .medium)
    }
  }

  var body: some View {
    if wide, quiet == nil {
      mainButton
    } else {
      row
    }
  }

  private var row: some View {
    HStack(spacing: grouped ? 16 : 12) {
      if grouped {
        Spacer(minLength: 0)
        mainButton
        quietButton
      } else {
        quietButton
        Spacer(minLength: 0)
        mainButton
      }
    }
    .frame(height: HintButtonStyle.height)
  }

  @ViewBuilder private var quietButton: some View {
    if let quiet {
      Button(quiet.title, action: quiet.perform)
        .buttonStyle(HintLinkStyle(colour: quietLook.colour, size: quietLook.size, weight: quietLook.weight))
        .accessibilityIdentifier(quiet.id)
        .e2eFrame(quiet.id)
    }
  }

  @ViewBuilder private var mainButton: some View {
    if let main {
      Button(action: main.perform) { Text(main.title).lineLimit(1) }
        .buttonStyle(HintButtonStyle(fill: ink.mainFill, label: ink.mainLabel, wide: wide))
        .accessibilityIdentifier(main.id)
        .e2eFrame(main.id)
    }
  }
}

/// A glyph on a small disc: a hint's or a tour step's glyph on a soft one (`soft`: a little of the card's colour,
/// flat; in a dark window added to what's under it, so it is lit instead of sitting on the glass as a brown coin), the ✓ of a hint just done on a filled one (the setup's badges, the permission guide's "done").
struct HintDisc: View {
  let glyph: String
  var weight: Font.Weight = .bold
  let fill: Color
  let ink: Color
  var soft = false
  /// The glyph alone, a little larger, with no disc under it.
  var bare = false
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let dark = colorScheme == .dark
    Image(systemName: glyph)
      .font(.system(size: bare ? 15 : 12, weight: weight))
      .foregroundStyle(ink)
      .frame(width: HintCardView.disc, height: HintCardView.disc)
      .background {
        if bare {
          EmptyView()
        } else if soft {
          Circle().fill(fill.opacity(contrast == .increased ? 0.24 : dark ? 0.2 : 0.16)).blendMode(dark ? .plusLighter : .normal)
        } else {
          Circle().fill(fill)
        }
      }
  }
}

/// A card's background: a toast's (`ToastCardBackground`), in the card's shape: Dew's Liquid Glass (`FrameGlass`)
/// tinted with `palette.background` (65 % light / 85 % dark / Ink glass in incognito) and the rows' emboss, and
/// nothing else. No rim, no gradient or colour wash (no gradients; 2026-11-17: no all-round
/// contact line on raised cards). In full screen, with Reduce Transparency, or where our glass can't draw, the fill is
/// solid `palette.background` (with a 0.5 pt inner hairline in light mode; dark already has `HintEmboss`'s white
/// hairline).
///
/// The glass and its tint (`FrameGlass`) are there, whole, from the entrance's first frame (fading
/// the glass let the page's sharp text show through, and keeping the fill inside `FrameGlass` lets Increase Contrast's
/// edge draw over the tint); `HintEmboss` and the words fade in over it (`HintAppears`).
struct HintCardSurface: View {
  let shape: HintCardShape
  var backdrop: NSImage?
  var stage: HintStage = .shown
  /// Design rule G7's card outline (1 pt primary 5 %) on light glass (a needs-you card over a white page); dark glass has
  /// `HintEmboss`'s white hairline and the solid fallback its own stroke, so neither gets a second line. Off: every tip.
  var outline = false
  /// The glass's tint in light mode, when not the app's (a needs-you card over any page: measured over a busy page,
  /// the app's 65 % missed, so its tint is the dark mode's 85 %). Nil: the app's, as every tip.
  var lightFillOpacity: Double? = nil
  /// How many HSLuv lightness levels the glass's tint sits under the theme's in light mode, so a card reads off a white
  /// page in its tint, not with a wash or a shadow (a needs-you card, design rule C11: the corner cards' climb). 0: the
  /// theme's own, as every tip.
  var lightTintDarken: Double = 0
  /// With `lightTintDarken`: the tint's hue turned this far (HSLuv degrees), so the step down stays a warm cream rather
  /// than going peach (the corner cards' climb). 0: the theme's hue.
  var lightTintHueShift: Double = 0
  /// Dark glass's hairline as design rule G7's card outline (1 pt primary 5 %) instead of the tips' 16 % rim (a needs-you card).
  var darkOutline = false
  @Environment(Palette.self) private var palette
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  var body: some View {
    let solid = !palette.glassFrame || reduceTransparency || MaxGlass.drawsFlat
    ZStack {
      if !solid {
        ZStack {
          if let backdrop { Image(nsImage: backdrop).resizable().clipShape(shape) }
          FrameGlass(fill: colorScheme != .dark && lightTintDarken > 0 && !palette.incognito
                       ? palette.background.darken(by: lightTintDarken, invertInDarkMode: false)
                         .rotateHue(by: NeedsYouPlacement.lightTintHueShift(on: palette.background.rgba(for: NSAppearance(named: .aqua)!),
                                                                            lightTintHueShift))
                       : palette.background, shape: shape,
                     fillOpacity: palette.incognito ? InkGlass.glassFillOpacity : colorScheme == .dark ? nil : lightFillOpacity)
        }
        // No fade: glass and tint appear whole on frame 0.
        .opacity(stage == .hidden ? 0 : 1)
        .animation(nil, value: stage)
        Color.clear
          .modifier(HintEmboss(shape: shape, darkRim: darkOutline ? (0.05, 2) : (0.16, 1.5)))
          .modifier(HintAppears(stage: stage))
        if outline, colorScheme != .dark {
          shape.stroke(Color.primary.opacity(0.05), lineWidth: 2)
            .clipShape(shape)
            .modifier(HintAppears(stage: stage))
        }
      } else {
        shape.fill(palette.background)
          .overlay {
            if colorScheme != .dark {
              // 0.5 pt inner hairline in light solid fallback (dark already has HintEmboss's white hairline).
              shape.stroke(Color.primary.opacity(0.3), lineWidth: 1)
                .clipShape(shape)
            }
          }
          .modifier(HintEmboss(shape: shape))
          .modifier(HintAppears(stage: stage))
      }
    }
    .allowsHitTesting(false)
  }
}

/// What comes in over a card's glass at its entrance: its fill and tint, its words, its outline. Faster than the
/// card's settling, so the card reads as whole before it has stopped moving.
struct HintAppears: ViewModifier {
  let stage: HintStage
  @Environment(\.animationPolicy) private var policy

  static let time = 0.14

  func body(content: Content) -> some View {
    content
      .opacity(stage == .hidden ? 0 : 1)
      .animation(policy(.easeOut(duration: Self.time)), value: stage)
  }
}

/// The page rows' emboss (`EmbossedEdges`) on a card's outline, tip included: the thin light just inside the edge
/// along the top and down the right side, and the quiet shadow outside it, down and a little right. The rows' own
/// modifier draws a plain rounded rectangle, so its light would cut across a tip's foot.
struct HintEmboss: ViewModifier {
  let shape: HintCardShape
  /// The dark card's hairline round its whole outline: white this strong (the tips' 16 %), 1.5 pt cut to 0.75 inside;
  /// a needs-you card's is design rule G7's outline, 1 pt at 5 % (`HintCardSurface.darkOutline`), so it doesn't read as a light
  /// ring round the card and the emboss's light stays the top and right's (design rule G2; the corner cards' climb).
  var darkRim: (opacity: Double, width: CGFloat) = (0.16, 1.5)
  @Environment(\.colorScheme) private var colorScheme

  /// The tip's part of the card (and a hair of the edge it stands on): left without the light. On so small a shape
  /// the light covered most of it, so the tip came out paler than the card and dissolved into a light sidebar; unlit, it has the body's colour.
  private func tipRect(in size: CGSize) -> CGRect? {
    guard let side = shape.side, let tip = shape.tip else { return nil }
    let m = HintCardMetrics.self
    let along = side == .top || side == .bottom ? size.width : size.height
    let span: ClosedRange<CGFloat>
    switch tip {
    case .centered(let c): span = (c - m.tipHalfWidth - 1)...(c + m.tipHalfWidth + 1)
    case .corner(let atEnd): span = atEnd ? (along - m.tailLength - 1)...(along + 1) : -1...(m.tailLength + 1)
    }
    let depth = m.tipLength + 1.5
    switch side {
    case .top: return CGRect(x: span.lowerBound, y: -1, width: span.upperBound - span.lowerBound, height: depth + 1)
    case .bottom: return CGRect(x: span.lowerBound, y: size.height - depth, width: span.upperBound - span.lowerBound, height: depth + 1)
    case .leading: return CGRect(x: -1, y: span.lowerBound, width: depth + 1, height: span.upperBound - span.lowerBound)
    case .trailing: return CGRect(x: size.width - depth, y: span.lowerBound, width: depth + 1, height: span.upperBound - span.lowerBound)
    }
  }

  func body(content: Content) -> some View {
    let dark = colorScheme == .dark
    // The rows' light; a touch more of it in a dark window, where a card's edges are further apart than a row's and
    // the row's 20 % didn't show.
    let peak = dark ? 0.28 : 0.55
    content
      .background {
        shape.fill(Color.black.opacity(dark ? 0.45 : 0.115))
          .blur(radius: 1.5)
          .offset(x: 0.75, y: 1.25)
          .maskedOutside(reach: 8) { shape.fill(Color.black) }
      }
      .overlay {
        if dark {
          // Crisp hairline around the full outline, tail included, so dark cards and pointers separate cleanly from a dark sidebar.
          shape.stroke(Color.white.opacity(darkRim.opacity), lineWidth: darkRim.width)
            .clipShape(shape)
        }
      }
      .overlay {
        GeometryReader { g in
          // A line twice the light's width on the outline, cut to its inner half: 0.75 pt just inside the edge.
          let inner = shape
          inner.stroke(LinearGradient(stops: EmbossedEdges.lightStops(for: g.size, peak: peak), startPoint: .topLeading,
                                      endPoint: .bottomTrailing), lineWidth: 1.5)
            .clipShape(inner)
            // The top and the right side only: what's above the diagonal from the top left to the bottom right.
            .mask {
              Path { path in
                path.move(to: CGPoint(x: -20, y: -20))
                path.addLine(to: CGPoint(x: g.size.width + 20, y: -20))
                path.addLine(to: CGPoint(x: g.size.width + 20, y: g.size.height + 20))
                path.addLine(to: CGPoint(x: g.size.width, y: g.size.height))
                path.addLine(to: CGPoint(x: 0, y: 0))
                path.closeSubpath()
              }
              .subtracting(tipRect(in: g.size).map { Path($0) } ?? Path())
            }
        }
      }
  }
}

/// The card's words with their key caps in the sentence: words and caps flow and wrap together (`HintFlow`), the caps
/// of one shortcut never part, and a cap never leaves the punctuation that follows it. Grows as tall as the text needs; nothing is ever cut.
struct HintBodyText: View {
  let parts: [HintTextPart]
  var alignment: HorizontalAlignment = .leading
  var ink: Color
  /// The key caps' fill, when not the accent (a tour step's colour).
  var keyFill: Color?
  var size: CGFloat = 13
  /// At most this many lines, the rest cut at the end (a needs-you card's body); for words alone (no key caps or
  /// icons), drawn at the flow's own line height. Nil: as many as it takes, nothing cut, as every tip.
  var lineLimit: Int? = nil
  @Environment(Palette.self) private var palette
  @Environment(\.colorSchemeContrast) private var contrast

  private enum Piece: Hashable {
    case word(String)
    case emphasis(String)
    case keys([String])
    case icon(String)
  }

  /// Pieces that stay together on a line: a word; a shortcut's key caps with whatever is written right against them
  /// ("⌘ ⇧ K," is one piece; the word before it may end the line above, as before any word); the words inside
  /// “quotes” (what the person is asked to type); and a mark with no letters in it (✨, ✓.) with the word before it,
  /// so one never starts a line by itself.
  private var runs: [[Piece]] {
    var runs: [[Piece]] = []
    // The next piece is written against the last one (no space between them).
    var joins = false
    // Inside “…”: the next word stays on the line with the last one, a space between them.
    var quoted = false
    func add(_ piece: Piece) {
      if joins, !runs.isEmpty { runs[runs.count - 1].append(piece) } else { runs.append([piece]) }
    }
    // Key caps and a control's icon stay on the line with the word before them ("press ⌘↑", "its ⋯"), unless that
    // word ends a sentence (a line that began with a key cap read as ragged, and left
    // "edit it." alone on the last line).
    func addKeeping(_ piece: Piece) {
      if !joins, let last = runs.last, !Self.endsSentence(last), Self.endsWithWord(last) {
        runs[runs.count - 1].append(.word(" "))
        runs[runs.count - 1].append(piece)
      } else {
        add(piece)
      }
    }
    func addWords(_ text: String, emphasized: Bool) {
      guard !text.isEmpty else { return }
      if text.hasPrefix(" ") { joins = false }
      for word in text.split(separator: " ", omittingEmptySubsequences: true).map(String.init) {
        let mark = !word.contains { $0.isLetter || $0.isNumber }
        let piece: Piece = emphasized ? .emphasis(word) : .word(word)
        if !joins, !runs.isEmpty, quoted || mark {
          runs[runs.count - 1].append(emphasized ? .emphasis(" " + word) : .word(" " + word))
        } else {
          add(piece)
        }
        joins = false
        if let open = word.lastIndex(of: "“") {
          quoted = !word[open...].contains("”")
        } else if word.contains("”") {
          quoted = false
        }
      }
      joins = !text.hasSuffix(" ")
    }
    for part in parts {
      switch part {
      case .text(let text):
        addWords(text, emphasized: false)
      case .emphasis(let text):
        addWords(text, emphasized: true)
      case .keys(let keys):
        guard !keys.isEmpty else { continue }
        addKeeping(.keys(keys))
        joins = true
      case .icon(let name):
        addKeeping(.icon(name))
        joins = true
      }
    }
    return runs
  }

  private static func endsWithWord(_ run: [Piece]) -> Bool {
    switch run.last {
    case .word, .emphasis: true
    default: false
    }
  }

  /// The run's last word with letters in it ends a sentence ("you." in "you. ✨", "two”." in "“page two”.").
  private static func endsSentence(_ run: [Piece]) -> Bool {
    for piece in run.reversed() {
      let word: String
      switch piece {
      case .word(let w), .emphasis(let w): word = w
      default: continue
      }
      guard word.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
      let bare = word.trimmingCharacters(in: CharacterSet(charactersIn: " ”’\"')"))
      return bare.hasSuffix(".") || bare.hasSuffix("?") || bare.hasSuffix("!")
    }
    return false
  }

  /// The parts as one run of words, when they're nothing else (`lineLimit`'s drawing).
  private var wordsOnly: [(String, Bool)]? {
    var words: [(String, Bool)] = []
    for part in parts {
      switch part {
      case .text(let text): words.append((text, false))
      case .emphasis(let text): words.append((text, true))
      case .keys, .icon: return nil
      }
    }
    return words
  }

  /// 18.5 pt lines on 13 pt words (20 was airy over five lines); a line with key caps still clears.
  private var lineHeight: CGFloat { (size * 1.42 * 2).rounded() / 2 }

  var body: some View {
    let font = Font.system(size: size)
    let emphasisFont = Font.system(size: size, weight: .semibold)
    let emphasisInk = (keyFill ?? palette.accent).readable(on: palette.background, minimum: contrast == .increased ? 7 : Contrast.text)
    if let lineLimit, let words = wordsOnly {
      // The flow's line height as the text's line spacing: the same lines, cut after `lineLimit`.
      let natural = NSFont.systemFont(ofSize: size)
      let spacing = max(0, lineHeight - ceil(natural.ascender - natural.descender + natural.leading))
      words.reduce(Text(verbatim: "")) { text, word in
        text + Text(verbatim: word.0).font(word.1 ? emphasisFont : font).foregroundColor(word.1 ? emphasisInk : ink)
      }
      .lineSpacing(spacing)
      .lineLimit(lineLimit)
      .multilineTextAlignment(alignment == .center ? .center : .leading)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .center))
    } else {
      flow(font: font, emphasisFont: emphasisFont, emphasisInk: emphasisInk)
    }
  }

  private func flow(font: Font, emphasisFont: Font, emphasisInk: Color) -> some View {
    let space = (size * 0.25).rounded()
    // Only balance centred copy (e.g. finale); left-aligned cards and toasts fill their full text column naturally.
    return HintFlow(alignment: alignment, spacing: space, lineHeight: lineHeight, balanced: alignment == .center) {
      ForEach(Array(runs.enumerated()), id: \.offset) { _, run in
        HStack(spacing: 0) {
          ForEach(Array(run.enumerated()), id: \.offset) { _, piece in
            switch piece {
            case .word(let word):
              Text(word).font(font).foregroundStyle(ink).fixedSize()
            case .emphasis(let word):
              Text(word).font(emphasisFont).foregroundStyle(emphasisInk).fixedSize()
            case .keys(let keys):
              HStack(spacing: HintLook.keycap == .glass ? 3 : 0) {
                ForEach(Array(ShortcutModifiers.menuOrdered(keys).enumerated()), id: \.offset) { _, key in
                  HintKeyCap(key: key, size: size + 5, colour: keyFill)
                }
              }
              .accessibilityElement(children: .ignore)
              .accessibilityLabel(Text(verbatim: KeycapView.spokenKeys(keys)))
            case .icon(let name):
              // The control's own icon, as its button lights on hover: the ⋯ as the workspace's title has it (bold,
              // upright dots), a row's ✓.
              Image(systemName: name == "done" ? "checkmark" : "ellipsis").rotationEffect(.degrees(name == "done" ? 0 : -90))
                .font(.system(size: size, weight: .bold))
                .foregroundStyle(ink)
                .frame(width: size + 7, height: size + 7)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(ink.opacity(0.1)))
                .padding(.horizontal, 2)
                .accessibilityLabel(name == "done" ? "check mark" : "More")
            }
          }
        }
        .layoutValue(key: HintSentenceEnd.self, value: Self.endsSentence(run))
        .layoutValue(key: HintIsSingleWord.self, value: run.count == 1 && Self.endsWithWord(run))
      }
    }
    .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .center))
    .accessibilityElement(children: .combine)
  }
}

/// A key cap in a card's words: filled with the card's colour (`solid`, as Dew's key caps are), a tint of it with
/// coloured ink, or neutral (`HintLook.keycap`).
struct HintKeyCap: View {
  let key: String
  let size: CGFloat
  /// The card's colour, when not the accent.
  var colour: Color?
  @Environment(Palette.self) private var palette
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let colour = colour ?? palette.accent
    switch HintLook.keycap {
    case .glass:
      HintGlassKey(key: key, height: size, more: contrast == .increased)
    case .solid:
      DewKeyCap(key: key, size: size, fill: colour)
    case .tint:
      DewKeyCap(key: key, size: size, fill: colour.opacity(0.15),
                   ink: colour.readable(on: palette.background, minimum: contrast == .increased ? 7 : Contrast.text))
    case .neutral:
      let more = contrast == .increased
      DewKeyCap(key: key, size: size, fill: Color.primary.opacity(more ? 0.14 : 0.08), ink: Color.primary.opacity(more ? 1 : 0.85),
                   hairline: Color.primary.opacity(more ? 0.45 : 0.14))
    }
  }
}

/// A key of Lazy Search's glass (`BarKeycap`: lit from above, embossed as the selected page row, its side showing under
/// it), clear like Lazy Search's at rest: no tint. The same room round the glyph on all four sides, measured on what
/// shows of it (a letter's cap height, not its line), so it's square for a letter; and its face is centred on the line,
/// so a line through the middle of the words runs through the middle of the key. The side is drawn under the face and
/// takes no room, so it never moves the face off that line.
struct HintGlassKey: View {
  let key: String
  /// The face's height.
  let height: CGFloat
  var more = false
  @Environment(\.colorScheme) private var colorScheme

  /// How much of the key's side shows under its face.
  private static let travel: CGFloat = 1.5

  var body: some View {
    let dark = colorScheme == .dark
    let glyph = (height * 0.58).rounded()
    // What shows of a letter: its cap height (an SF Symbol of the same size stands about as tall).
    let shown = NSFont.systemFont(ofSize: glyph, weight: .semibold).capHeight
    let room = ((height - shown) / 2 * 2).rounded() / 2
    let radius = (height * 0.28).rounded()
    let face = RoundedRectangle(cornerRadius: radius, style: .continuous)
    Group {
      switch KeyGlyph.face(for: key) {
      case .symbol(let symbol):
        Image(systemName: symbol).font(.system(size: glyph, weight: .semibold))
      case .text(let text):
        let bracket = text == "[" || text == "]"
        Text(text)
          .font(.system(size: bracket ? glyph + 1 : glyph, weight: bracket ? .bold : .semibold, design: .rounded))
          .baselineOffset(bracket ? 1 : 0)
          .fixedSize()
      }
    }
    .foregroundStyle(Color.primary.opacity(more ? 1 : 0.85))
    .frame(height: shown)
    .padding(room)
    .frame(minWidth: shown + room * 2)
    .background {
      face.fill(LinearGradient(colors: [Color.white.opacity(dark ? 0.22 : 0.95), Color.white.opacity(dark ? 0.10 : 0.62)],
                               startPoint: .top, endPoint: .bottom))
        .overlay { face.strokeBorder(Color.primary.opacity(more ? 0.4 : dark ? 0.16 : 0.10), lineWidth: more ? 1 : 0.5) }
        .embossed(cornerRadius: radius)
        .background {
          RoundedRectangle(cornerRadius: radius + 0.5, style: .continuous)
            .fill(Color.black.opacity(dark ? 0.24 : 0.10))
            .offset(y: Self.travel)
        }
    }
    .fixedSize()
  }
}

/// A piece of a card's words ends a sentence (`HintFlow` likes to break a centred line there).
struct HintSentenceEnd: LayoutValueKey {
  static let defaultValue = false
}

/// A run is a single plain word (no inline keycaps or icon), used by `HintFlow` to prevent single-word widow lines.
struct HintIsSingleWord: LayoutValueKey {
  static let defaultValue = false
}

/// Lays words and key caps out like a paragraph: left to right, wrapping at the proposed width, each line `lineHeight`
/// tall (or its tallest piece) with the pieces centred on it, the lines aligned to `alignment`. `balanced` (centred
/// words): the lines break after a sentence where they can, and are otherwise made as even as their number allows, so
/// a centred sentence never leaves one word, or a lone mark, on its last line.
struct HintFlow: Layout {
  var alignment: HorizontalAlignment = .leading
  var spacing: CGFloat
  var lineHeight: CGFloat
  var balanced = false

  private struct Line {
    var items: [(index: Int, size: CGSize)] = []
    var width: CGFloat = 0
    var height: CGFloat = 0
  }

  /// The pieces' sizes on whole points: a word measures a fraction differently at another display scale, and a line
  /// that just fits must break the same way where the card is measured as where it's drawn.
  private func sizes(_ subviews: Subviews) -> [CGSize] {
    subviews.map { subview in
      let fitted = subview.sizeThatFits(.unspecified)
      return CGSize(width: ceil(fitted.width), height: ceil(fitted.height))
    }
  }

  private func wrap(_ sizes: [CGSize], width: CGFloat) -> [Line] {
    var lines: [Line] = [Line(height: lineHeight)]
    for (index, size) in sizes.enumerated() {
      var line = lines[lines.count - 1]
      let lead = line.items.isEmpty ? 0 : spacing
      if !line.items.isEmpty, line.width + lead + size.width > width {
        lines.append(Line(height: lineHeight))
        line = lines[lines.count - 1]
        line.items = [(index, size)]
        line.width = size.width
      } else {
        line.items.append((index, size))
        line.width += lead + size.width
      }
      line.height = max(line.height, size.height)
      lines[lines.count - 1] = line
    }
    return lines
  }

  /// The lines at `width`. Balanced: in no more lines than `width` takes, broken after a sentence's end where the
  /// widths allow (`ends`: the pieces that end one), and of those at the narrowest width, where the lines are most even.
  /// Unbalanced (left-aligned cards and toasts): fills the full width while pulling one word down when the last line
  /// would otherwise be a lone single-word widow.
  private func lines(_ sizes: [CGSize], ends: [Bool], singleWords: [Bool], width: CGFloat) -> [Line] {
    var full = wrap(sizes, width: width)
    if !balanced, width.isFinite, full.count > 1,
       let last = full.last, last.items.count == 1,
       let only = last.items.first, only.index < singleWords.count, singleWords[only.index],
       full[full.count - 2].items.count >= 2 {
      let prevIdx = full.count - 2
      if let pulled = full[prevIdx].items.last,
         pulled.size.width + spacing + only.size.width <= width {
        full[prevIdx].items.removeLast()
        full[prevIdx].width = full[prevIdx].items.reduce(0) { $0 + $1.size.width }
          + CGFloat(max(0, full[prevIdx].items.count - 1)) * spacing
        full[prevIdx].height = full[prevIdx].items.reduce(lineHeight) { max($0, $1.size.height) }
        full[full.count - 1].items.insert(pulled, at: 0)
        full[full.count - 1].width = pulled.size.width + spacing + only.size.width
        full[full.count - 1].height = max(lineHeight, max(pulled.size.height, only.size.height))
      }
    }
    guard balanced, width.isFinite, full.count > 1 else { return full }
    var low = sizes.map(\.width).max() ?? 0, narrowest = width
    while narrowest - low > 1 {
      let middle = ((low + narrowest) / 2).rounded()
      if wrap(sizes, width: middle).count <= full.count { narrowest = middle } else { low = middle }
    }
    var best = wrap(sizes, width: narrowest), bestScore = sentenceBreaks(best, ends)
    var candidate = narrowest + 2
    while candidate <= width {
      let lines = wrap(sizes, width: candidate)
      let score = sentenceBreaks(lines, ends)
      if lines.count <= full.count, score > bestScore { (best, bestScore) = (lines, score) }
      candidate += 2
    }
    return best
  }

  /// How many of the lines (but the last) end where a sentence does.
  private func sentenceBreaks(_ lines: [Line], _ ends: [Bool]) -> Int {
    lines.dropLast().filter { line in line.items.last.map { $0.index < ends.count && ends[$0.index] } ?? false }.count
  }

  private func ends(_ subviews: Subviews) -> [Bool] { subviews.map { $0[HintSentenceEnd.self] } }
  private func singleWords(_ subviews: Subviews) -> [Bool] { subviews.map { $0[HintIsSingleWord.self] } }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width ?? .infinity
    let laid = lines(sizes(subviews), ends: ends(subviews), singleWords: singleWords(subviews), width: width)
    let widest = laid.map(\.width).max() ?? 0
    return CGSize(width: width.isFinite ? max(width, widest) : widest, height: laid.reduce(0) { $0 + $1.height })
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    var y = bounds.minY
    for line in lines(sizes(subviews), ends: ends(subviews), singleWords: singleWords(subviews), width: bounds.width) {
      var x = bounds.minX
      switch alignment {
      case .center: x += (bounds.width - line.width) / 2
      case .trailing: x += bounds.width - line.width
      default: break
      }
      for item in line.items {
        subviews[item.index].place(at: CGPoint(x: x, y: y + (line.height - item.size.height) / 2), proposal: ProposedViewSize(item.size))
        x += item.size.width + spacing
      }
      y += line.height
    }
  }
}

/// A card's main button, the setup's main action in small (`SignInCardButtonStyle` `action`): as wide as its words,
/// flat in the card's colour, pressed a touch smaller. Flat fills: no gradients and no glow (rule).
struct HintButtonStyle: ButtonStyle {
  static let height: CGFloat = 34
  /// The last card's one action, across the card as the setup's Continue (2026-11-22).
  static let wideHeight: CGFloat = 40
  var fill: Color
  var label: Color
  var wide = false

  func makeBody(configuration: Configuration) -> some View {
    HintButtonBody(configuration: configuration, style: self)
  }
}

private struct HintButtonBody: View {
  let configuration: ButtonStyleConfiguration
  let style: HintButtonStyle
  @State private var hovering = false

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    configuration.label
      .font(.system(size: 13, weight: .semibold))
      .foregroundStyle(style.label)
      .padding(.horizontal, 16)
      .frame(maxWidth: style.wide ? .infinity : nil)
      .frame(height: style.wide ? HintButtonStyle.wideHeight : HintButtonStyle.height)
      .background {
        // Flat: no shadow in the button's colour.
        shape.fill(style.fill).opacity(hovering || configuration.isPressed ? 0.9 : 1)
      }
      .contentShape(shape)
      .scaleEffect(configuration.isPressed ? 0.97 : 1)
      .animation(.easeOut(duration: Motion.duration(0.12)), value: configuration.isPressed)
      .animation(.easeOut(duration: Motion.duration(0.12)), value: hovering)
      // Pointer action: none — a tip card's button lights under the pointer, with the hand (`HintPointer`)
      .onHover {
        hovering = $0
        HintPointer.button($0)
      }
      .onChange(of: hovering) { _, now in if HintChecks.enabled { HintChecks.buttonHover["main"] = now } }
  }
}

/// A card's quiet action ("Later", "Skip tour"), the setup's quiet one: words, with a faint fill under the pointer.
struct HintLinkStyle: ButtonStyle {
  let colour: Color
  var size: CGFloat = 13
  var weight: Font.Weight = .medium

  func makeBody(configuration: Configuration) -> some View {
    HintLinkBody(configuration: configuration, colour: colour, size: size, weight: weight)
  }
}

private struct HintLinkBody: View {
  let configuration: ButtonStyleConfiguration
  let colour: Color
  var size: CGFloat = 13
  var weight: Font.Weight = .medium
  @State private var hovering = false

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    configuration.label
      .font(.system(size: size, weight: weight))
      .foregroundStyle(colour)
      .lineLimit(1)
      .padding(.horizontal, 8)
      .frame(height: HintButtonStyle.height)
      .background(shape.fill(Color.primary.opacity(configuration.isPressed ? 0.12 : hovering ? 0.07 : 0)))
      // The words line up with the card's text column; the fill reaches past it.
      .padding(.horizontal, -8)
      .contentShape(Rectangle())
      .animation(.easeOut(duration: Motion.duration(0.12)), value: hovering)
      // Pointer action: none — a tip card's button lights under the pointer, with the hand (`HintPointer`)
      .onHover {
        hovering = $0
        HintPointer.button($0)
      }
      .onChange(of: hovering) { _, now in if HintChecks.enabled { HintChecks.buttonHover["quiet"] = now } }
  }
}

/// A card's entrance and exit, on the card (in its panel) and on its shadow (in the main window), so the two move as
/// one. No pop on a bouncy spring: `settle` starts 4 % larger and eases down to size from its
/// tip's point, so the card grows out of its control, with no bounce; `rise` comes up 6 pt; `fade` only fades. In, the
/// card's glass is there at once and the rest comes in over it (`HintAppears`), so this fades only what has no glass
/// (`fadesIn`: the shadow). Leaving, the whole card fades a touch smaller; mastered, it shrinks back to its control.
/// With Reduce Motion or animations off, nothing moves: fades only.
struct HintStageEffect: ViewModifier {
  let stage: HintStage
  /// Where the card is tied to its control, in its unit square (`HintPlacement.home`).
  var home: UnitPoint = .center
  var fadesIn = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.animationPolicy) private var policy

  func body(content: Content) -> some View {
    let moves = policy.enabled && !reduceMotion
    let entrance = HintLook.entrance
    var scale: CGFloat = 1, rise: CGFloat = 0
    if moves {
      switch stage {
      case .hidden:
        if entrance == .settle { scale = HintCardMetrics.settleScale }
        if entrance == .rise { rise = HintCardMetrics.rise }
      case .leaving: scale = 0.97
      case .home: scale = 0.2
      case .shown, .mastered: break
      }
    }
    let gone = stage == .leaving || stage == .home
    return content
      .modifier(HintFadesIn(stage: stage, on: fadesIn))
      .scaleEffect(scale, anchor: stage == .leaving ? .center : home)
      .offset(y: rise)
      .opacity(gone ? 0 : 1)
  }

  /// The animation a change to `stage` runs with.
  @MainActor
  static func animation(to stage: HintStage) -> Animation {
    let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    switch stage {
    case .shown:
      if reduceMotion || HintLook.entrance == .fade { return .easeOut(duration: 0.22) }
      return HintLook.entrance == .rise ? .spring(response: 0.45, dampingFraction: 0.86) : .timingCurve(0.2, 0.8, 0.2, 1, duration: settleTime)
    case .home: return reduceMotion ? .easeOut(duration: 0.2) : .easeIn(duration: 0.3)
    case .hidden, .leaving, .mastered: return .easeOut(duration: 0.16)
    }
  }

  /// How long the card takes to settle (about a quarter of a second, the words in before that).
  static let settleTime = 0.26
}

/// The entrance's fade for what has no glass of its own (the card's shadow in the window).
private struct HintFadesIn: ViewModifier {
  let stage: HintStage
  let on: Bool

  func body(content: Content) -> some View {
    if on { content.modifier(HintAppears(stage: stage)) } else { content }
  }
}
