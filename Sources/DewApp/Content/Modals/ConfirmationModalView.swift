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
    if request.items.isEmpty {
      ContentModalCard(title: request.title, icon: .icon(request.icon), text: request.message, buttons: buttons, iconFlipped: request.flipsIcon)
        .modalKeyHandling(buttons)
        .accessibilityIdentifier("modal.confirmation")
    } else {
      ContentModalCard(title: request.title, icon: .icon(request.icon), text: request.message.isEmpty ? nil : request.message,
                       buttons: buttons, iconFlipped: request.flipsIcon, contentSpacing: 12) {
        ConfirmationItemsView(items: request.shownItems.items, more: request.shownItems.more)
      }
      .modalKeyHandling(buttons)
      .accessibilityIdentifier("modal.confirmation")
    }
  }
}

/// The confirmation's list, left-aligned from the card's edge (the permission prompts' rows): an icon, a title on one
/// line, its detail under it; past `ConfirmationRequest.shownItemLimit` rows, "and N more" in the titles' column.
private struct ConfirmationItemsView: View {
  let items: [ConfirmationRequest.Item]
  let more: Int

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(Array(items.enumerated()), id: \.offset) { _, item in
        HStack(alignment: .top, spacing: 8) {
          Image(systemName: item.icon)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(width: 20, height: 18)
          VStack(alignment: .leading, spacing: 2) {
            Text(item.title)
              .font(.body)
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .truncationMode(.tail)
            if let detail = item.detail {
              Text(detail)
                .font(.callout)
                .foregroundStyle(.tertiary)
            }
          }
        }
      }
      if more > 0 {
        Text("and \(more) more")
          .font(.body)
          .foregroundStyle(.tertiary)
          .padding(.leading, 28)
          .accessibilityIdentifier("modal.confirmation.more")
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
