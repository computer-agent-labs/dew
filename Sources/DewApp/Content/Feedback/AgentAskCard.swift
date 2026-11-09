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
  let buttons: [ContentModalButton]

  private var textWidth: CGFloat? { fillsWidth ? nil : 220 }

  var body: some View {
    ContentModalCard(title: title, icon: .icon("hand.raised.fill"), iconColor: colour, buttons: buttons, contentSpacing: 0,
                     width: fillsWidth ? nil : Metrics.modalWidthSkinny, buttonsSideBySide: fillsWidth && !stacksButtons,
                     titleFits: titleFits) {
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
        if let reply {
          TextField("Reply (optional)", text: reply)
            .textFieldStyle(.roundedBorder)
            .onSubmit { buttons.first { $0.role == .mainAction }?.action() }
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
