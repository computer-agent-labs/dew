import DewCore
import SwiftUI

/// An outside agent's ask as a dialog over the page in front: the permission to control a
/// site, a file to give a site, turning agents on. One leading edge, as Dew Agent's card in its chat: the asker's icon beside
/// the title, a notice that must be read first (an unsigned or updated app), what
/// the answer lets it do, then the two choices most people need, the safe one as easy as the main one: "Don't allow"
/// (esc) quiet and the main one filled, at the trailing end. Everything shows at once (no "More
/// choices" fold; then "3 buttons at the bottom right"): rarer answers are in the main button's list (a split button, as
/// the mini-window's "Keep in ⌄"), where the answer applies is a button beside it; what an answer's "session" means,
/// where it isn't what anyone would guess, is a small line above the buttons. No button answers Return.
struct AgentDialogCard<Extra: View>: View {
  @Environment(Palette.self) private var palette
  @Environment(\.colorScheme) private var colorScheme
  /// Inside a card at a window's top right (`NeedsYouCard`, `CornerPageCard`): that card's title says who asks and what
  /// for, so this card's own icon tile and title aren't drawn again, and what the answer lets it do is the card's 12 pt
  /// body line (the corner cards' climb). Its chat card and its dialog are unchanged.
  @Environment(\.agentDialogBare) private var bare

  /// Drawn bare inside a corner card.
  private var inCorner: Bool { inline && bare }
  let icon: ContentModalIcon
  var iconColor: Color?
  let title: String
  /// Read before anything else: that an app changed since it opened, or that it isn't signed.
  var notice: String?
  /// What an answer lets it do (markdown: **bold** for the broad parts).
  var text: String?
  /// A list under it (the files a site would be given): its heading, the items, and how many more.
  var list: AgentDialogList?
  /// The main choice and the way out (`.mainAction` and `.cancelAction`). The main one may carry a list of the rarer
  /// answers (`ContentModalButton.more`: a split button).
  let buttons: [ContentModalButton]
  /// How long a "session" lasts, where that needs saying.
  var footnote: String?
  /// In a chat's column (an outside agent's ask in its chat in Agents): the chat's card surface and leading
  /// edge, as wide as the column, its title and text at the chat cards' sizes; clicks only, no Return or Esc (a chat can
  /// hold several, and the person may be typing).
  var inline = false
  /// In the button row, between the way out and the main choice: where the answer applies.
  @ViewBuilder var extra: () -> Extra

  /// Room for three buttons in a row (the way out, where, and the main choice with its list) inside the 24 pt inset.
  static var width: CGFloat { 524 }
  /// The text's column (at the full 476 pt it left "as you." on a line of its own).
  static var textWidth: CGFloat { 440 }
  /// Around the card's contents.
  static var inset: CGFloat { 24 }
  static var titleSize: CGFloat { 15 }
  static var textSize: CGFloat { 13 }

  private var main: ContentModalButton? { buttons.first { $0.role == .mainAction } }
  private var decline: ContentModalButton? { buttons.first { $0.role == .cancelAction } }

  /// The way out, where it applies, and the main choice, on the trailing edge.
  private var buttonRow: some View {
    HStack(spacing: 0) {
      Spacer(minLength: 0)
      // The safe choice as tall as the main one: neither reads as the lesser.
      HStack(spacing: 10) {
        if let decline { AgentDialogDecline(button: decline) }
        extra()
        answersMain
      }
      .fixedSize(horizontal: false, vertical: true)
    }
  }

  /// The way out and the main choice, without where it applies.
  @ViewBuilder private var answers: some View {
    if let decline { AgentDialogDecline(button: decline) }
    answersMain
  }

  /// Never narrower than the way out beside it.
  @ViewBuilder private var answersMain: some View {
    if let main { ContentModalActionButton(button: main, minWidth: 88).fixedSize(horizontal: true, vertical: false) }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if !inCorner { heading }
      details
    }
    .modifier(AgentDialogChrome(inline: inline, buttons: buttons))
  }

  /// The asker's icon tile and the title.
  private var heading: some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      ContentIconPrime(icon: icon, color: iconColor ?? palette.accent, font: .system(size: 15, weight: .medium), size: 20)
        // Every asker's icon is a tile: an agent's own mark, or the plain symbol on a light fill; a hairline keeps its
        // edge on a card of the same light colour.
        .background {
          if case .image = icon {} else {
            RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(0.09))
          }
        }
        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.5))
        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 4 }
        .accessibilityHidden(true)
      Text(verbatim: title)
        .font(.system(size: inline ? AgentAskCard.inlineTitleSize : Self.titleSize, weight: .semibold))
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityAddTraits(.isHeader)
        .e2eFrame("contentModal.title")
    }
}

/// Everything under the title: the notice, what an answer lets it do, a list, the footnote, the answers.
@ViewBuilder private var details: some View {
    if let notice {
      Text(verbatim: notice)
        .font(.system(size: inCorner ? 12 : Self.textSize, weight: .medium))
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, inCorner ? 0 : 14)
        .e2eFrame("agentDialog.notice")
    }
    if let text {
      Text(LocalizedStringKey(text))
        .font(.system(size: inCorner ? 12 : inline ? AgentAskCard.inlineTextSize : Self.textSize))
        .foregroundStyle(.primary.opacity(0.85))
        .lineSpacing(inCorner ? 1 : 3)
        .fixedSize(horizontal: false, vertical: true)
        // A reading column narrower than the button row, so a line doesn't run on to leave one word below it.
        .frame(maxWidth: Self.textWidth, alignment: .leading)
        .padding(.top, notice == nil ? (inCorner ? 0 : 12) : (inCorner ? 6 : 10))
        .e2eFrame("agentDialog.text")
    }
    if let list {
      VStack(alignment: .leading, spacing: 3) {
        if let heading = list.heading {
          Text(verbatim: heading).font(.system(size: 12)).foregroundStyle(.secondary).padding(.bottom, 2)
        }
        ForEach(Array(list.items.enumerated()), id: \.offset) { _, item in
          Text(verbatim: item).font(.system(size: Self.textSize)).lineLimit(1).truncationMode(.middle)
        }
        if let more = list.more { Text(verbatim: more).font(.system(size: 12)).foregroundStyle(.secondary) }
      }
      .padding(.vertical, 8)
      .padding(.horizontal, 10)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
      .padding(.top, text == nil ? 14 : 10)
      .e2eFrame("agentDialog.list")
    }

    // Read before deciding: how long a session lasts.
    if let footnote {
      Text(verbatim: footnote)
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 12)
        .e2eFrame("agentDialog.footnote")
    }

    Group {
      if inCorner {
        // On a corner card (design rule K3): the way out and the main answer side by side at one width, at least 128 each, its ⌄
        // inside it, trailing.
        CornerAnswerPair() {
          if let decline { AgentDialogDecline(button: decline, fills: true) }
          if let main { ContentModalActionButton(button: main, minWidth: 0, splitPadding: NeedsYouPlacement.splitPadding) }
        }
      } else if inline {
        // A narrow chat (a page beside it): where it applies on a line of its own above the two answers.
        ViewThatFits(in: .horizontal) {
          buttonRow
          VStack(alignment: .trailing, spacing: 8) {
            extra()
            HStack(spacing: 10) { answers }
          }
          .frame(maxWidth: .infinity, alignment: .trailing)
        }
      } else {
        buttonRow
      }
    }
    .padding(.top, inline ? (inCorner ? 10 : 14) : 22)
  }
}

/// A corner card's way out and main answer (`NeedsYouPlacement.pairWidths`, design rule K3): one width filling the row, never under
/// the wider one's words or 128, 8 apart; where two of that don't fit, the main answer keeps its words and the way out takes the
/// rest. Both as tall as the taller.
private struct CornerAnswerPair: Layout {
  private func widths(_ subviews: Subviews, in width: CGFloat) -> [CGFloat] {
    let ideals = subviews.map { $0.sizeThatFits(.unspecified).width }
    switch ideals.count {
    case 0: return []
    case 1: return [min(width, max(NeedsYouPlacement.buttonMin, ideals[0]))]
    default:
      let pair = NeedsYouPlacement.pairWidths(decline: ideals[0], main: ideals[1], in: width)
      return [pair.decline, pair.main]
    }
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let height = subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
    let widths = widths(subviews, in: proposal.width ?? .infinity)
    let needed = widths.reduce(0, +) + NeedsYouPlacement.buttonSpacing * CGFloat(max(0, widths.count - 1))
    return CGSize(width: proposal.width ?? needed, height: height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let widths = widths(subviews, in: bounds.width)
    var x = bounds.maxX - widths.reduce(0, +) - NeedsYouPlacement.buttonSpacing * CGFloat(max(0, widths.count - 1))
    for (subview, width) in zip(subviews, widths) {
      subview.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: width, height: bounds.height))
      x += width + NeedsYouPlacement.buttonSpacing
    }
  }
}

/// `AgentDialogCard`'s surface: the dialog's raised solid card with its keys, or a chat's card (`inline`).
private struct AgentDialogChrome: ViewModifier {
  let inline: Bool
  let buttons: [ContentModalButton]
  @Environment(Palette.self) private var palette
  @Environment(\.colorScheme) private var colorScheme
  /// Inside a needs-you card (`NeedsYouCard`): the inline layout on the card's own chrome, no surface of its own.
  @Environment(\.agentDialogBare) private var bare

  func body(content: Content) -> some View {
    if inline, bare {
      content.frame(maxWidth: .infinity, alignment: .leading)
    } else if inline {
      // The chat's other asks' surface and inside (`AgentAskCard`'s inline card).
      content
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { AgentInlineCardSurface() }
    } else {
      content
        .padding(AgentDialogCard<EmptyView>.inset)
        .frame(width: AgentDialogCard<EmptyView>.width, alignment: .leading)
        // A solid card that follows the theme (the update card's, 2026-11-17): a busy page never shows through what
        // asks for access to it. Raised with the page rows' downward shadow.
        .background {
          let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
          // In dark, a step above the app's darkest grey, so it isn't a black slab beside the sidebar.
          shape.fill(palette.background).overlay(shape.fill(Color.white.opacity(colorScheme == .dark ? 0.05 : 0)))
        }
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
        .shadow(color: .black.opacity(0.18), radius: 12, y: 6)
        .modalKeyHandling(buttons)
    }
  }
}

extension AgentDialogCard where Extra == EmptyView {
  init(icon: ContentModalIcon, iconColor: Color? = nil, title: String, notice: String? = nil, text: String? = nil,
       list: AgentDialogList? = nil, buttons: [ContentModalButton], footnote: String? = nil, inline: Bool = false) {
    self.init(icon: icon, iconColor: iconColor, title: title, notice: notice, text: text, list: list, buttons: buttons,
              footnote: footnote, inline: inline) { EmptyView() }
  }
}

/// `AgentDialogCard.list`: a heading ("From ~/Desktop/Shots"), the items, and "and 2 more".
struct AgentDialogList {
  var heading: String?
  var items: [String]
  var more: String?
}

/// The way out, as quiet as the main choice is loud but never looking switched off: its title in the label's colour
/// with its esc cap, on a light fill.
struct AgentDialogDecline: View {
  let button: ContentModalButton
  /// As wide as its place in a row of equal buttons (Dew Agent's cards), its words centred; else as wide as its words.
  var fills = false
  /// Small enough for a title's line (Edit's card in Dew Agent's chat): a little shorter, a little narrower.
  var compact = false
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    Button(action: button.action) {
      HStack(spacing: 8) {
        Text(button.title).font(.system(size: 13, weight: .medium))
        // Its key only when Esc answers it: an agent's own prompt (Deny) takes clicks only.
        if button.triggerShortcuts.contains("esc") { AgentEscCap() }
      }
      .padding(.horizontal, compact ? 9 : 12)
      .frame(maxWidth: fills ? .infinity : nil, minHeight: compact ? 24 : 28, maxHeight: compact ? nil : .infinity)
      // A step off the card in both themes (dark's card is a step lighter than the darkest grey).
      .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.07)))
      .contentShape(Rectangle())
    }
    .buttonStyle(.dewPlain)
    // Whole, never cut: the safe choice reads as plainly as the main one.
    .fixedSize(horizontal: !fills, vertical: false)
    .accessibilityIdentifier(button.testID ?? "promptModal.button.\(button.title)")
    .e2eFrame(button.testID ?? "promptModal.button.\(button.title)")
  }
}

/// The icon an outside agent's ask shows: a known agent's own mark (`KnownAgent.logoAsset`),
/// else the plain terminal symbol, in the label's colour: an app or program can't borrow an agent's look by its name.
enum AgentAskIcon {
  @MainActor static func icon(for agent: AgentIdentity) -> ContentModalIcon {
    // Dew Agent's sparkle, in its purple (`colour`), as on its marker and chat.
    if AgentPermissions.isDewAgent(agent) { return .icon("sparkle") }
    if let asset = KnownAgent.logoAsset(for: agent), let image = NSImage(named: asset) { return .image(image) }
    // Filled, at the weight of an agent's own mark beside it.
    return .icon("apple.terminal.fill")
  }

  @MainActor static func colour(for agent: AgentIdentity) -> Color? {
    if AgentPermissions.isDewAgent(agent) { return .dewAgent }
    return KnownAgent.logoAsset(for: agent) == nil ? .secondary : nil
  }
}

/// The esc key beside a way out, as a plain word in the label's quieter colour (no key caps on
/// buttons).
struct AgentEscCap: View {
  var body: some View {
    ButtonShortcutText(tokens: ["esc"])
  }
}
