import AppKit
import DewCore
import SwiftUI

/// An agent's question to the person, asked the way Dew asks (`ContentModalCard` and its buttons, as a site's permission
/// question): Dew Agent's card in its panel and the banner any agent puts on a page (`dew ask-human`) are this one card.
/// The agent's words are shown as they are (never as Markdown: no link of theirs becomes clickable here).
///
/// Keys: the buttons' own (Return for the main one unless it's off, Esc for the other), with their key caps. A question
/// comes up on its own, so they answer only while the person isn't typing: not while a page or a text field has the
/// keyboard. In the card's reply field, Return is the main button and Esc the other.
struct AgentAskCard: View {
  let title: String
  var text: String?
  var colour: Color
  /// An address to show in full under the text.
  var url: URL?
  /// A path on the Mac to show in full under the text (a folder Dew Agent asks to read).
  var path: String?
  /// A message the step would send (Dew Agent's to another agent): the main thing to read, so whole, at the body's size and
  /// full contrast, in a box of its own that scrolls past about ten lines.
  var message: String?
  /// The message is code (a command, a diff): monospaced, a size smaller.
  var messageIsCode = false
  /// What else there is to know, behind a small ⓘ under the message (where it goes, what the agent can do).
  var info: String?
  /// Dew's tooltip on the inline card's title (a sign-in card's page address).
  var titleHelp: String?
  @State private var showsInfo = false
  /// Options to pick from (`ask_person`'s): chips, one press answers with it. The reply field stays for anything else.
  var options: [String] = []
  var onOption: (String) -> Void = { _ in }
  /// The reply field, when the agent asked for one.
  var reply: Binding<String>?
  var replyID = "agent.question.reply"
  /// What VoiceOver says when the card comes up ("Dew Agent needs you: Let Dew Agent click “Place order”?").
  var announcement: String?
  /// As wide as it's given, its two buttons side by side (Dew Agent's card in its chat, 2026-11-06); else the skinny
  /// card with its buttons stacked (the page's banner).
  var fillsWidth = false
  /// Its buttons one above another even when it fills the width: three answers with long names ("Allow for this
  /// chat") don't fit side by side in the chat.
  var stacksButtons = false
  /// `ContentModalCard.titleFits`: Dew Agent's cards.
  var titleFits = false
  /// `ContentModalCard.footer`: a switch row under the buttons.
  var footer: ContentModalSwitch?
  /// An inline card's quiet line under its buttons: a question about later cards and its two answers (a sign-in card's
  /// "Let auto mode allow sign-ins you ask for?"). The card's own answer stays its buttons'.
  var offer: AgentAskOffer?
  /// The card's icon: a raised hand, or a site card's site (its favicon, else a globe).
  var icon: ContentModalIcon = .icon("hand.raised.fill")
  /// The icon's colour when it isn't the agent's (a site card's globe: neutral, the site's own place).
  var iconColour: Color?
  /// In a chat's column (Dew Agent's card): one leading edge with the conversation, the hand and
  /// the title on one line, the question in the answer's size, the buttons at the trailing end, the corners and surface
  /// of the chat's field under it. Off: Dew's centred prompt (the page's banner).
  var inline = false
  /// `inline`: a quiet link at the leading end of the buttons' row (an outside agent's question: "Show the page").
  var leadingLink: InlineLink?
  /// `inline`, with no surface or padding of its own: inside a card that is its surface (a run's card on the live wall).
  var bare = false
  /// Drawn inside another of Dew Agent's cards (a job's row): carved in (`AgentInsetCardWell`), not a second raised glass
  /// inside the first (glass doesn't work for a question dropping down on the job card's glass).
  var inset = false
  let buttons: [ContentModalButton]

  struct InlineLink {
    let title: String
    let id: String
    let action: () -> Void
  }
  @Environment(Palette.self) private var palette

  /// A bare card's buttons' widest (side by side, each the same width).
  static let bareButtonWidth: CGFloat = 140

  private var textWidth: CGFloat? { fillsWidth ? nil : 220 }

  private func messageText(_ message: String) -> some View {
    Text(verbatim: message)
      .font(messageIsCode ? .system(size: 12, design: .monospaced) : .body)
      .foregroundStyle(.primary)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
      .textSelection(.enabled)
      .padding(.horizontal, 12)
      .padding(.vertical, 10)
  }

  var body: some View {
    Group {
      if inline { inlineCard } else { modalCard }
    }
    .background(ContentKeyMonitor { event in
      guard let window = event.window, !AgentAskCard.personIsTyping(in: window) else { return false }
      for button in buttons where !button.triggerShortcuts.isEmpty && event.matches(keyCapTokens: button.triggerShortcuts) {
        button.action()
        return true
      }
      return false
    })
    .onAppear { if let announcement { Self.announce(announcement) } }
  }

  private var modalCard: some View {
    ContentModalCard(title: title, icon: icon, iconColor: iconColour ?? colour, buttons: buttons, contentSpacing: 0,
                     width: fillsWidth ? nil : Metrics.modalWidthSkinny, buttonsSideBySide: fillsWidth && !stacksButtons,
                     titleFits: titleFits, footer: footer) {
      VStack(spacing: 12) {
        if let text, !text.isEmpty {
          Text(verbatim: text)
            .foregroundStyle(.secondary)
            .font(.body)
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.center)
            .frame(width: textWidth)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .e2eFrame("agent.ask.text")
        }
        if let url {
          Text(verbatim: url.absoluteString)
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
            .lineLimit(3)
            .multilineTextAlignment(.center)
            .textSelection(.enabled)
            .frame(width: textWidth)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
        }
        if let path {
          // In full: it's where a title's shortened name is shown whole (a deep folder takes a few lines).
          Text(verbatim: path)
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
            .lineLimit(8)
            .truncationMode(.middle)
            .multilineTextAlignment(.center)
            .textSelection(.enabled)
            .frame(width: textWidth)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .e2eFrame("agent.ask.path")
        }
        if let message, !message.isEmpty {
          // Whole at its own height when it fits (about ten lines at most); else the same text scrolls in a box as tall
          // as there's room for. Never taller: a box that wouldn't shrink made the card outgrow a short panel,
          // squeezing the chat above it to nothing, which then stayed blank until the panel was resized.
          CappedHeight(height: 220, minimum: 64) {
            ViewThatFits(in: .vertical) {
              messageText(message)
              ScrollView { messageText(message) }
            }
          }
          .layoutPriority(-1)
          .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
          .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
          .frame(width: textWidth)
          .frame(maxWidth: fillsWidth ? .infinity : nil)
          .accessibilityLabel("Message: \(message)")
          .e2eFrame("agent.ask.message")
        }
        if let info, !info.isEmpty {
          VStack(spacing: 6) {
            Button { showsInfo.toggle() } label: {
              Image(systemName: showsInfo ? "info.circle.fill" : "info.circle").font(.system(size: 13))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .dewToolTip("More about this")
            .accessibilityLabel(showsInfo ? "Less about this" : "More about this")
            .e2eFrame("agent.ask.info")
            if showsInfo {
              Text(verbatim: info)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.center)
                .frame(width: textWidth)
                .frame(maxWidth: fillsWidth ? .infinity : nil)
                .e2eFrame("agent.ask.infoText")
            }
          }
        }
        if !options.isEmpty {
          AskOptionFlow(spacing: 6) {
            ForEach(options, id: \.self) { option in
              Button { onOption(option) } label: { Text(verbatim: option) }
                .buttonStyle(AskOptionStyle(accent: colour, background: Color.clear))
                .accessibilityIdentifier("agent.ask.option.\(option)")
                .e2eFrame("agent.ask.option.\(option)")
            }
          }
          .frame(width: fillsWidth ? nil : 240)
          .frame(maxWidth: fillsWidth ? .infinity : nil)
          .accessibilityElement(children: .contain)
          .accessibilityLabel("Options")
        }
        if let reply {
          TextField(options.isEmpty ? "Reply (optional)" : "Something else (optional)", text: reply)
            .textFieldStyle(.roundedBorder)
            // With options, Return on an empty field isn't an answer: one of them is.
            .onSubmit { if options.isEmpty || !reply.wrappedValue.isEmpty { buttons.first { $0.role == .mainAction }?.action() } }
            .onExitCommand { buttons.first { $0.role == .cancelAction }?.action() }
            .accessibilityIdentifier(replyID)
            .e2eFrame(replyID)
        }
      }
      .padding(.top, 18)
    }
  }

  /// `inline`: the card in a chat's column.
  private var inlineCard: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .firstTextBaseline, spacing: 7) {
        // The accent, as the hand on its row in the sidebar: one colour means "needs you" everywhere. A site card shows
        // its site instead (favicon, else a neutral globe). Bare (inside a card that says it needs you), none.
        if !bare {
        Group {
          switch icon {
          case .icon(let name):
            Image(systemName: name)
              .font(.system(size: 13, weight: .semibold))
              .foregroundStyle(iconColour ?? palette.accent)
          case .image:
            ContentIconPrime(icon: icon, size: 14)
              .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
          }
        }
        .accessibilityHidden(true)
        }
        Text(verbatim: title)
          .font(.system(size: bare ? 13 : AgentAskCard.inlineTitleSize, weight: bare ? .regular : .semibold))
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityAddTraits(.isHeader)
          .dewToolTip(titleHelp ?? "")
          .e2eFrame("agent.ask.title")
      }
      if let text, !text.isEmpty {
        Text(verbatim: text)
          .font(.system(size: AgentAskCard.inlineTextSize))
          .foregroundStyle(.primary)
          .fixedSize(horizontal: false, vertical: true)
          .e2eFrame("agent.ask.text")
      }
      // The exact words a message to another agent sends (Your agents), in a box of their own, and what's behind its ⓘ:
      // as the modal card shows them.
      if let message, !message.isEmpty {
        CappedHeight(height: 220, minimum: 64) {
          ViewThatFits(in: .vertical) {
            messageText(message)
            ScrollView { messageText(message) }
          }
        }
        .layoutPriority(-1)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
        .frame(maxWidth: .infinity)
        .accessibilityLabel("Message: \(message)")
        .e2eFrame("agent.ask.message")
      }
      if let info, !info.isEmpty {
        // With a row of two buttons, the ⓘ waits at its leading end (no line of its own); its words open above the row.
        if infoInRow {
          if showsInfo { infoText(info) }
        } else {
          VStack(alignment: .leading, spacing: 6) {
            infoButton
            if showsInfo { infoText(info) }
          }
        }
      }
      if let url {
        Text(verbatim: url.absoluteString)
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
          .lineLimit(3)
          .textSelection(.enabled)
      }
      if let path {
        Text(verbatim: path)
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
          .lineLimit(8)
          .truncationMode(.middle)
          .textSelection(.enabled)
          .e2eFrame("agent.ask.path")
      }
      if !options.isEmpty {
        HStack(alignment: .center, spacing: 8) {
          AskOptionFlow(spacing: 6) {
            ForEach(options, id: \.self) { option in
              Button { onOption(option) } label: { Text(verbatim: option) }
                // A veil, as the start screen's examples: the same "pick one" look.
              .buttonStyle(AskOptionStyle(accent: colour, background: Color.primary.opacity(0.06)))
                .accessibilityIdentifier("agent.ask.option.\(option)")
                .e2eFrame("agent.ask.option.\(option)")
            }
          }
          .accessibilityElement(children: .contain)
          .accessibilityLabel("Options")
          // The options answer it: a lone way out (Skip) is a quiet word at the end of their row, not a button under them.
          if let skip = loneCancel {
            Spacer(minLength: 8)
            Button(action: skip.action) {
              HStack(spacing: 6) {
                // Readable on the card in light as in dark: grey on the glass read as off.
                Text(skip.title).foregroundStyle(Color.primary.opacity(0.72)).font(.system(size: 13))
                // Its key beside it, quieter.
                AgentEscCap()
              }
              .padding(.horizontal, 6)
              .frame(height: 26)
              .contentShape(Rectangle())
            }
            .buttonStyle(.dewPlain)
            .accessibilityIdentifier(skip.testID ?? "promptModal.button.\(skip.title)")
            .e2eFrame(skip.testID ?? "promptModal.button.\(skip.title)")
          }
        }
      }
      if loneCancel != nil, !options.isEmpty {
        EmptyView()
      } else if stacksButtons {
        stackedButtons.padding(.top, 4)
      } else if bare, !buttons.isEmpty {
        // Inside a narrow card (the live wall's): side by side, each half the card's width (the rule: buttons
        // that sit together are side by side at one width), never one above another.
        // At most `bareButtonWidth` each, on the card's trailing edge (half a wide card made them
        // web-page wide).
        HStack(spacing: 8) {
          Spacer(minLength: 0)
          ForEach(Array(rowButtons.enumerated()), id: \.offset) { _, button in
            if button.role == .mainAction {
              ContentModalActionButton(button: button, minWidth: 0).frame(maxWidth: Self.bareButtonWidth)
            } else {
              AgentDialogDecline(button: button, fills: true).frame(maxWidth: Self.bareButtonWidth)
            }
          }
        }
        .padding(.top, 2)
      } else if !buttons.isEmpty {
        // One row while it fits (three answers too: an agent's Allow, Allow for this session and Deny), else one above
        // another (outside threads' climb, 2026-11-24).
        ViewThatFits(in: .horizontal) {
          buttonRow
          stackedButtons
        }
        .padding(.top, 4)
      }
      if let offer { offerLine(offer) }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(bare ? 0 : 14)
    // A switch row under it (a site card's "Let auto mode decide sites"), inside the same surface.
    .modifier(InlineFooter(footer: footer))
    .background { if !bare { if inset { AgentInsetCardWell() } else { AgentInlineCardSurface() } } }
  }

  /// macOS order, the main one last, at the trailing end; as wide as the widest needs, together. Only the main one is
  /// filled: every other answer is drawn as the way out is (one main button per card).
  private var buttonRow: some View {
    HStack(spacing: 8) {
      if infoInRow { infoButton }
      if let leadingLink {
        // The hub's quiet chip, not a blue or underlined link (one accent colour on the card, nothing like a web page).
        Button(leadingLink.title, action: leadingLink.action)
          .buttonStyle(AskLinkChipStyle())
          .accessibilityIdentifier(leadingLink.id)
          .e2eFrame(leadingLink.id)
      }
      Spacer(minLength: 0)
      ContentModalButtonRow(spacing: 8) {
        ForEach(Array(rowButtons.enumerated()), id: \.offset) { _, button in
          // The way out as the agents' dialogs draw it: never looking switched off.
          // All as wide as the widest (the same spacing on every Dew Agent card, a short Skip included).
          if button.role == .mainAction { ContentModalActionButton(button: button, minWidth: 0) } else { AgentDialogDecline(button: button, fills: true) }
        }
      }
      // Each as wide as the widest title needs ("Don't allow" with its esc cap), never cut, at least the usual width.
      .frame(minWidth: CGFloat(buttons.count) * AgentAskCard.inlineButtonWidth + CGFloat(buttons.count - 1) * 8)
      .fixedSize()
    }
  }

  /// macOS's order in a row: the way out first, the main one last, the others between in the agent's order.
  private var rowButtons: [ContentModalButton] {
    func rank(_ button: ContentModalButton) -> Int { button.role == .mainAction ? 2 : button.role == .cancelAction ? 0 : 1 }
    return buttons.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
  }

  /// One above another, the main one first and filled, the others as the way out.
  private var stackedButtons: some View {
    VStack(spacing: 6) {
      ForEach(Array(buttons.enumerated()), id: \.offset) { _, button in
        if button.role == .mainAction || !inline {
          ContentModalActionButton(button: button, minWidth: 0)
        } else {
          AgentDialogDecline(button: button, fills: true).frame(height: AgentAskCard.inlineButtonHeight)
        }
      }
    }
  }

  /// `inline`, two buttons side by side: the ⓘ goes at the row's leading end.
  private var infoInRow: Bool {
    inline && !(info ?? "").isEmpty && !buttons.isEmpty && !stacksButtons && !(loneCancel != nil && !options.isEmpty)
  }

  private var infoButton: some View {
    Button { showsInfo.toggle() } label: {
      Image(systemName: showsInfo ? "info.circle.fill" : "info.circle").font(.system(size: 13))
    }
    .buttonStyle(.plain)
    .foregroundStyle(.secondary)
    .dewToolTip("More about this")
    .accessibilityLabel(showsInfo ? "Less about this" : "More about this")
    .e2eFrame("agent.ask.info")
  }

  private func infoText(_ info: String) -> some View {
    Text(verbatim: info)
      .font(.caption)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
      .e2eFrame("agent.ask.infoText")
  }

  /// `offer`: under a dashed line, as a ticket's tear (1 pt, 3 on and 3 off, the primary at 10 %), its question (12 pt,
  /// the primary at 72 %), then at the trailing end its switch (small, the accent while on, as Settings' switches, design rule K21) and its ✕
  /// (11 pt, the chat's `.tabAction` icon button). The question wraps before the switch moves.
  // Design exception A5, K3: an offer about later cards is a line of its own, not in Allow's ⌄, and its answers a
  // switch and a ✕, not a second row of 128 pt buttons (design rule X11).
  private func offerLine(_ offer: AgentAskOffer) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      AgentAskTearLine()
        .stroke(Color.primary.opacity(0.1), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        .frame(height: 1)
        .accessibilityHidden(true)
      HStack(alignment: .center, spacing: 10) {
        Text(verbatim: offer.text)
          .font(.system(size: 12))
          .foregroundStyle(Color.primary.opacity(0.72))
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
          .e2eFrame("agent.ask.offer.text")
        Toggle(isOn: Binding(get: { offer.isOn }, set: { offer.setOn($0) })) {}
          .toggleStyle(.switch)
          .controlSize(.small)
          .tint(palette.accent)
          .labelsHidden()
          .dewToolTip(offer.switchHelp ?? "")
          .accessibilityLabel(offer.text)
          .accessibilityIdentifier("agent.ask.offer.switch")
          .e2eFrame("agent.ask.offer.switch")
        Button(action: offer.dismiss) { Image(systemName: "xmark").font(.system(size: 11)) }
          .buttonStyle(.tabAction)
          .dewToolTip(offer.dismissHelp ?? "")
          .accessibilityLabel(offer.dismissHelp ?? "Dismiss")
          .accessibilityIdentifier("agent.ask.offer.dismiss")
          .e2eFrame("agent.ask.offer.dismiss")
      }
    }
    .padding(.top, 2)
    .accessibilityElement(children: .contain)
    .e2eFrame("agent.ask.offer")
  }

  /// The card's one button is its way out (Skip), and options answer it.
  private var loneCancel: ContentModalButton? {
    guard inline, !options.isEmpty, buttons.count == 1, buttons[0].role == .cancelAction else { return nil }
    return buttons[0]
  }

  static let inlineTitleSize: CGFloat = 14
  /// The answer's size.
  static var inlineTextSize: CGFloat { 14 }
  static let inlineButtonWidth: CGFloat = 128
  /// Dew's dialog buttons' height (`ContentModalActionButton`).
  static let inlineButtonHeight: CGFloat = 40

  /// Said by VoiceOver at once, over what it was reading: the person is needed. Quote marks aren't read out.
  static func announce(_ text: String) {
    let spoken = text.replacingOccurrences(of: "“", with: "").replacingOccurrences(of: "”", with: "")
    NSAccessibility.post(element: NSApp.mainWindow ?? NSApp as Any, notification: .announcementRequested,
                         userInfo: [.announcement: spoken, .priority: NSAccessibilityPriorityLevel.high.rawValue])
  }

  /// The keyboard is in a page (its view sits in a `BrowserContainerView`) or in a text field or view (a field's
  /// editor, Dew Agent's own field): the person's keys are theirs.
  static func personIsTyping(in window: NSWindow) -> Bool {
    guard let responder = window.firstResponder else { return false }
    if responder is NSText { return true }
    var view = responder as? NSView
    while let current = view {
      if current is BrowserContainerView { return true }
      view = current.superview
    }
    return false
  }
}

/// The surface of a card in a chat's column: the chat field's, its corners, outline and shadow.
extension AgentAskCard { typealias InlineCardSurface = AgentInlineCardSurface }

/// Dew Agent's cards' surface in the chat, shared with the setup's receipt and the job card: Dew's embossed glass, as the
/// suggestions, the "now" list and the setup's card.
struct AgentInlineCardSurface: View {
  var body: some View { EmbossedCardBackground(cornerRadius: FolderMetrics.cardCornerRadius) }
}

/// A card inside another card's glass (a worker's question dropping down under a job's row): carved in like a folder's
/// card (`FolderCardSlice`), never a second raised glass on the first. The folder card's fill, the same soft shadow
/// just inside its top and left edges, and the same thin light just inside its bottom edge (keep in step with
/// `FolderCardSlice`); the page rows' corners, as it sits inside the job card's inset rather than on the frame.
struct AgentInsetCardWell: View {
  @Environment(Palette.self) private var palette
  @Environment(\.colorScheme) private var colorScheme

  static let cornerRadius: CGFloat = Metrics.tabRowCornerRadius

  var body: some View {
    let dark = colorScheme == .dark
    let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
    shape
      .fill(palette.frameHighlight.opacity(0.6))
      .overlay {
        shape.stroke(Color.black.opacity(dark ? 0.55 : 0.13), lineWidth: 3)
          .blur(radius: 1.6)
          .offset(x: 0.6, y: 1.1)
          .mask(shape)
        shape.strokeBorder(LinearGradient(colors: [.white.opacity(0), .white.opacity(dark ? 0.09 : 0.6)],
                                          startPoint: .center, endPoint: .bottom), lineWidth: 0.75)
          .mask(shape)
      }
      .allowsHitTesting(false)
  }
}

/// `AgentAskCard.offer`: a question about later cards (12 pt, quiet), its switch and its ✕.
struct AgentAskOffer {
  var text: String
  var isOn: Bool
  var setOn: (Bool) -> Void
  var dismiss: () -> Void
  /// What hovering the switch says (what it turns on), and the ✕.
  var switchHelp: String?
  var dismissHelp: String?
}

/// The offer's tear line: one horizontal line through the middle of its frame, stroked dashed.
struct AgentAskTearLine: Shape {
  func path(in rect: CGRect) -> Path {
    Path { $0.move(to: CGPoint(x: rect.minX, y: rect.midY)); $0.addLine(to: CGPoint(x: rect.maxX, y: rect.midY)) }
  }
}

/// `AgentAskCard.footer` under an inline card's content, in its surface.
private struct InlineFooter: ViewModifier {
  let footer: ContentModalSwitch?
  func body(content: Content) -> some View {
    VStack(spacing: 0) {
      content
      if let footer { ContentModalSwitchRow(row: footer).padding(.horizontal, 14).padding(.bottom, 10) }
    }
  }
}

/// Offers its content at most `height`, and at least `minimum` (about three lines: some of a message always shows, and
/// scrolls, in a very short panel), and takes the content's own size: a frame with a maximum would stretch a short
/// message's box to that maximum.
private struct CappedHeight: Layout {
  var height: CGFloat
  var minimum: CGFloat = 0

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let offered = max(min(proposal.height ?? height, height), minimum)
    return subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: offered)) ?? .zero
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
  }
}

/// The options' chips in rows, wrapping at the card's width.
private struct AskOptionFlow: Layout {
  var spacing: CGFloat = 6

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
    let width = rows.map { $0.width }.max() ?? 0
    let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1))
    return CGSize(width: min(width, proposal.width ?? width), height: height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    var y = bounds.minY
    for row in arrange(width: bounds.width, subviews: subviews) {
      var x = bounds.minX
      for index in row.items {
        let size = subviews[index].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height))
        x += min(size.width, bounds.width) + spacing
      }
      y += row.height + spacing
    }
  }

  private func arrange(width: CGFloat, subviews: Subviews) -> [(items: [Int], width: CGFloat, height: CGFloat)] {
    var rows: [(items: [Int], width: CGFloat, height: CGFloat)] = []
    var current: (items: [Int], width: CGFloat, height: CGFloat) = ([], 0, 0)
    for index in subviews.indices {
      let size = subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil))
      let w = min(size.width, width)
      if !current.items.isEmpty, current.width + spacing + w > width {
        rows.append(current)
        current = ([], 0, 0)
      }
      current.width += (current.items.isEmpty ? 0 : spacing) + w
      current.height = max(current.height, size.height)
      current.items.append(index)
    }
    if !current.items.isEmpty { rows.append(current) }
    return rows
  }
}

/// An option's chip: its words on a rounded `background`, ringed in `accent` while pressed.
/// The quiet chip a card's leading link is drawn as (one accent colour on the card, nothing like a web page).
private struct AskLinkChipStyle: ButtonStyle {
  static let height: CGFloat = 24

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 12, weight: .medium))
      .foregroundStyle(Color.primary.opacity(0.85))
      .lineLimit(1)
      .padding(.horizontal, 10)
      .frame(height: Self.height)
      .background { EmbossedCardBackground(cornerRadius: Self.height / 2) }
      .opacity(configuration.isPressed ? 0.7 : 1)
      .contentShape(Capsule())
      .dewButtonPointer()
  }
}

private struct AskOptionStyle: ButtonStyle {
  let accent: Color
  let background: Color

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 12.5, weight: .medium))
      .padding(.horizontal, 10)
      .padding(.vertical, 7)
      .background(background, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
      .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
        .stroke(configuration.isPressed ? accent : Color.primary.opacity(0.1), lineWidth: 1))
      .scaleEffect(configuration.isPressed ? 0.97 : 1)
      .contentShape(Rectangle())
      .dewButtonPointer()
  }
}
