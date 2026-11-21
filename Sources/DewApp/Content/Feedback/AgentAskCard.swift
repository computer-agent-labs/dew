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
  /// What else there is to know, behind a small ⓘ under the message (where it goes, what the agent can do).
  var info: String?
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
  /// Its buttons one above another even when it fills the width: three answers with long names ("Allow on this site for
  /// this chat") don't fit side by side in the chat.
  var stacksButtons = false
  /// `ContentModalCard.titleFits`: Dew Agent's cards.
  var titleFits = false
  /// `ContentModalCard.footer`: a switch row under the buttons.
  var footer: ContentModalSwitch?
  /// The card's icon: a raised hand, or a site card's site (its favicon, else a globe).
  var icon: ContentModalIcon = .icon("hand.raised.fill")
  /// The icon's colour when it isn't the agent's (a site card's globe: neutral, the site's own place).
  var iconColour: Color?
  let buttons: [ContentModalButton]

  private var textWidth: CGFloat? { fillsWidth ? nil : 220 }

  private func messageText(_ message: String) -> some View {
    Text(verbatim: message)
      .font(.body)
      .foregroundStyle(.primary)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
      .textSelection(.enabled)
      .padding(.horizontal, 12)
      .padding(.vertical, 10)
  }

  var body: some View {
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
