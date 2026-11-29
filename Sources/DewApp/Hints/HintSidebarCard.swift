import DewCore
import SwiftUI

/// Renders either Dew's custom symbol assets (e.g. `dew.tidyBroom`, `dew.clutterBox`) or an SF Symbol in accent ink.
/// Uses an alpha mask for SF Symbols so multi-layer glyphs keep full accent contrast inside non-activating glass panels.
struct HintIconView: View {
  let name: String
  var size: CGFloat = 12.5
  let color: Color
  /// A page's own icon in full colour (its favicon) in the glyph's place, as a page row draws it (design rule I3); nil: the glyph.
  var image: NSImage? = nil

  /// `name` for the Dew mark (`DewMarkGlyph`): a page whose favicon isn't at hand, never a globe (design rule I3).
  static let dewMark = "dew.mark"

  var body: some View {
    if let image {
      Image(nsImage: image)
        .resizable()
        .interpolation(.high)
        .aspectRatio(contentMode: .fit)
        .frame(width: size + 2, height: size + 2)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.faviconCornerRadius, style: .continuous))
    } else if name == Self.dewMark {
      DewMarkGlyph(size: size + 2)
    } else if name == "dew.tidyBroom" {
      DewImage.symbol(.tidyBroom)
        .resizable()
        .renderingMode(.template)
        .aspectRatio(contentMode: .fit)
        .frame(width: size + 2, height: size + 2)
        .foregroundStyle(color)
    } else if name == "dew.clutterBox" {
      ClutterBoxGlyph(open: false, size: size + 2)
        .foregroundStyle(color)
    } else {
      Image(systemName: name)
        .font(.system(size: size, weight: .semibold))
        .hidden()
        .overlay {
          color.mask {
            Image(systemName: name)
              .font(.system(size: size, weight: .semibold))
          }
        }
    }
  }
}

/// Unified Update-Style Strip interior shared by sidebar footer tips, anchored next-to-button tips,
/// beside-Lazy-Search row tips, and Mini Window tips; and the needs-you cards at a window's top right, which
/// pass a ✕ for the check (`trailing`), a page's favicon for the glyph, and their answers (`below`).
///
/// A tip never times out (2026-11-27). Its holder gives the whole tip "Turn off tips" on a right-click and as a
/// VoiceOver action (`turnOffTipsMenu`); nothing on the tip shows it.
struct HintA2StripBody: View {
  /// What sits at the title line's trailing end.
  enum Trailing {
    /// The tip's embossed check circle (`gotIt`), "Got it" to VoiceOver (design rules K11, X4).
    case gotIt
    /// The toast's dismiss (design rule X10: `multiply` 13 semibold in the secondary colour, no plate), running `gotIt`: a card that
    /// is closed, not "got". `id` is its accessibility and E2E id.
    case close(label: String, id: String)
  }

  let icon: String
  var iconImage: NSImage? = nil
  let title: String
  let bodyParts: [HintTextPart]
  let ink: HintInk
  var mastered: Bool = false
  var gotIt: () -> Void = {}
  var trailing: Trailing = .gotIt
  /// The body's most lines (nil: as many as it takes, as a tip's).
  var bodyLineLimit: Int? = nil
  /// What goes under the body (a needs-you card's answers), at the strip's width.
  var below: AnyView? = nil
  /// The title's most lines: one, as every tip's; nil for a page's question, which names its site whole (a long host
  /// can't hide its end).
  var titleLineLimit: Int? = 1
  /// The title's E2E frame id, where a test reads it.
  var titleID: String? = nil
  /// Drawn on the title's line just before its trailing control (a needs-you card's ↗ Go to it); none on a tip.
  var titleAccessory: AnyView? = nil
  @State private var hoveringGotIt = false
  @Environment(Palette.self) private var palette
  @Environment(\.colorScheme) private var colorScheme

  init(model: HintCardModel, ink: HintInk, mastered: Bool = false, gotIt: @escaping () -> Void = {}) {
    self.init(icon: model.icon, title: model.title, bodyParts: model.bodyParts, ink: ink, mastered: mastered, gotIt: gotIt)
  }

  init(icon: String, iconImage: NSImage? = nil, title: String, bodyParts: [HintTextPart], ink: HintInk, mastered: Bool = false,
       gotIt: @escaping () -> Void = {}, trailing: Trailing = .gotIt, bodyLineLimit: Int? = nil, below: AnyView? = nil,
       titleLineLimit: Int? = 1, titleID: String? = nil, titleAccessory: AnyView? = nil) {
    self.icon = icon
    self.iconImage = iconImage
    self.title = title
    self.bodyParts = bodyParts
    self.ink = ink
    self.mastered = mastered
    self.gotIt = gotIt
    self.trailing = trailing
    self.bodyLineLimit = bodyLineLimit
    self.below = below
    self.titleLineLimit = titleLineLimit
    self.titleID = titleID
    self.titleAccessory = titleAccessory
  }

  /// "Turn off tips" on the tip's right-click and VoiceOver's action.
  static let turnOffTitle = "Turn off tips"
  static let turnOffIcon = "lightbulb.slash"

  var body: some View {
    let dark = colorScheme == .dark
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 6) {
        HintIconView(name: icon, size: 12, color: ink.discInk, image: iconImage)
        Text(verbatim: title)
          .font(DewFont.display(13.5, weight: .bold))
          .foregroundStyle(ink.title)
          .lineLimit(titleLineLimit)
          .fixedSize(horizontal: false, vertical: titleLineLimit == nil)
          .modifier(OptionalE2EFrame(id: titleID))
        Spacer(minLength: 4)
        if let titleAccessory { titleAccessory }
        switch trailing {
        case .gotIt:
          Button(action: gotIt) {
            // Mirrors UpdateReadyCard's embossed accent-tinted glass circle; fills solidly on mastery celebration.
            Image(systemName: "checkmark")
              .font(.system(size: 10.5, weight: .bold))
              .foregroundStyle(mastered ? ink.mainLabel : ink.discInk)
              .frame(width: 22, height: 22)
              .background {
                if mastered {
                  Circle().fill(ink.mainFill)
                } else {
                  ZStack {
                    Circle().fill(Color.white.opacity(dark ? (hoveringGotIt ? 0.10 : 0.06) : (hoveringGotIt ? 0.56 : 0.42)))
                    Circle().fill(palette.accent.opacity(hoveringGotIt ? 0.34 : 0.22))
                  }
                  .embossed(cornerRadius: 11)
                }
              }
              .scaleEffect(hoveringGotIt ? 1.05 : 1)
              .animation(.easeOut(duration: Motion.duration(0.12)), value: hoveringGotIt)
          }
          .buttonStyle(.dewPlain)
          // Pointer action: none — a tip card's checkmark lights under the pointer, with the hand (`HintPointer`)
          .onHover {
            hoveringGotIt = $0
            HintPointer.button($0)
          }
          .onChange(of: hoveringGotIt) { _, now in if HintChecks.enabled { HintChecks.buttonHover["main"] = now } }
          .accessibilityLabel("Got it")
          .accessibilityIdentifier("hint.card.gotIt")
          .e2eFrame("hint.card.gotIt")
        case .close(let label, let id):
          // The toast's own dismiss (design rules K9, X10), on the title's line: no plate, the secondary colour.
          Button(action: gotIt) {
            Image(systemName: "multiply")
              .font(.system(size: 13, weight: .semibold))
              .foregroundStyle(Color.secondary.opacity(0.9))
              // The check's height, so the title line sits as a tip's does; at its trailing edge, on the buttons' edge
              // below it (the corner cards' climb).
              .frame(width: 22, height: 22, alignment: .trailing)
              .contentShape(Rectangle())
          }
          .buttonStyle(.dewPlain)
          .accessibilityLabel(label)
          .accessibilityIdentifier(id)
          .e2eFrame(id)
        }
      }
      // A card with nothing to say past its title (a device chooser's) draws no empty line; every tip has a body.
      if !bodyParts.isEmpty {
        HintBodyText(parts: bodyParts, ink: ink.body, size: 12, lineLimit: bodyLineLimit)
      }
      if let below { below }
    }
  }
}

/// `e2eFrame` where an id is given (a needs-you card's title), nothing otherwise (every tip).
private struct OptionalE2EFrame: ViewModifier {
  let id: String?

  func body(content: Content) -> some View {
    if let id { content.e2eFrame(id) } else { content }
  }
}

extension View {
  /// A tip's right-click and VoiceOver action, "Turn off tips", over the whole tip (its padding too). Always there,
  /// only what's in it changes (nothing once the tip is learned, or without `turnOffTips`), so the tip keeps its
  /// identity, its ✓ and its hover when it's learned.
  func turnOffTipsMenu(_ turnOffTips: (() -> Void)?, mastered: Bool) -> some View {
    let action = mastered ? nil : turnOffTips
    return self
      // Pointer action: tip-menu
      .contextMenu {
        if let action {
          Button(HintA2StripBody.turnOffTitle, systemImage: HintA2StripBody.turnOffIcon, action: action)
        }
      }
      .accessibilityActions {
        if let action { Button(HintA2StripBody.turnOffTitle, action: action) }
      }
  }
}

/// Sidebar-footer and Mini-Window tip strip drawn on Dew's `EmbossedCardBackground` (sibling of `UpdateReadyCard`).
struct SidebarTipCardView: View {
  let model: HintCardModel
  var gotIt: () -> Void = {}
  var turnOffTips: (() -> Void)?
  @Environment(Palette.self) private var palette
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let ink = HintInk.onGlass(palette, increasedContrast: contrast == .increased)
    HintA2StripBody(model: model, ink: ink, mastered: model.mastered, gotIt: gotIt)
      .padding(.horizontal, 11)
      .padding(.vertical, 9)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background { EmbossedCardBackground() }
      .contentShape(Rectangle())
      .accessibilityElement(children: .contain)
      .accessibilityLabel("Tip: \(model.title)")
      .turnOffTipsMenu(turnOffTips, mastered: model.mastered)
      .accessibilityIdentifier("sidebar.tipCard")
      .e2eFrame("sidebar.tipCard")
  }
}

/// Compact A2-styled card placed beside a matching Lazy Search row (Site Search or Hindsight),
/// or above the bar (`side == nil`) on narrow windows.
struct LazySearchSideTipCard: View {
  let model: HintCardModel
  var side: Edge? = .leading
  var tipY: CGFloat = 22
  var gotIt: () -> Void = {}
  var turnOffTips: (() -> Void)?
  @Environment(Palette.self) private var palette
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let ink = HintInk.onGlass(palette, increasedContrast: contrast == .increased)
    let tip: HintCardTip? = side != nil ? .centered(tipY) : nil
    let shape = HintCardShape(side: side, tip: tip)
    HintA2StripBody(model: model, ink: ink, gotIt: gotIt)
      .frame(width: 244, alignment: .leading)
      .padding(.horizontal, 11)
      .padding(.vertical, 9)
      .padding(side.map { Edge.Set($0) } ?? [], HintCardMetrics.tipLength)
      .clipShape(shape)
      .background {
        ZStack {
          shape.fill(Color.black)
            .shadow(color: Color.black.opacity(0.18), radius: 14, y: 6)
            .maskedOutside(reach: HintCardShadow.reach) { shape.fill(Color.black) }
          HintCardSurface(shape: shape, stage: .shown)
        }
      }
      .contentShape(shape)
      .overlay(alignment: .topLeading) {
        if side == .leading {
          Color.clear
            .frame(width: 2, height: 2)
            .e2eFrame("lazySearch.sideTipBeak")
            .padding(.top, max(0, tipY - 1))
            .allowsHitTesting(false)
        }
      }
      .accessibilityElement(children: .contain)
      .accessibilityLabel("Tip: \(model.title)")
      .turnOffTipsMenu(turnOffTips, mastered: false)
      .accessibilityIdentifier("lazySearch.sideTip")
  }
}
