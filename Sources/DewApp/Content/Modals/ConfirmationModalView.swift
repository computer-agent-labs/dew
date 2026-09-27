import DewCore
import SwiftUI

/// "Sensitive operation" confirmation. Each button's own
/// `action` already performs the effect and dismisses the modal (`app.modals.remove`/`dismissModal()`), so this
/// view only renders the card and wires Return/Esc — it never dismisses on its own. Zero buttons (e.g. the
/// "Quitting Dew?" nudge) render just the icon/title/text, removed externally.
struct ConfirmationModalView: View {
  let request: ConfirmationRequest

  private var buttons: [ContentModalButton] {
    request.buttons.map { button in
      ContentModalButton(title: button.title, role: ContentModalButton.role(for: button.style),
                         keyboardShortcuts: button.keyboardShortcut ?? [], action: button.action)
    }
  }

  var body: some View {
    ContentModalCard(title: request.title, icon: .icon(request.icon), text: request.message, buttons: buttons, iconFlipped: request.flipsIcon)
      .modalKeyHandling(buttons)
      .accessibilityIdentifier("modal.confirmation")
  }
}
