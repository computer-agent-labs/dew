import DewCore
import SwiftUI

/// A button of a modal card.
struct ContentModalButton: Identifiable {
  var id: String { title }
  var title: String
  var icon: String?
  var role: ActionButtonStyle.Role
  /// Key caps to show; empty → "return" for main, "esc" for cancel.
  var keyboardShortcuts: [String] = []
  var shortcutEnabled = true
  var action: () -> Void

  var triggerShortcuts: [String] {
    guard shortcutEnabled else { return [] }
    guard keyboardShortcuts.isEmpty else { return keyboardShortcuts }
    switch role {
    case .mainAction: return ["return"]
    case .cancelAction: return ["esc"]
    default: return []
    }
  }
}

/// The standard alert/dialog template, skinny variant:
/// 300 wide, padding 20, `VStack(spacing: 20)` of [icon · title · markdown text] → custom content → full-width
/// action buttons; `palette.background` with the 18 pt panel overlay.
struct ContentModalCard<Content: View>: View {
  @Environment(Palette.self) private var palette

  var title: String?
  var icon: ContentModalIcon?
  var iconColor: Color?
  var text: String?
  var keyboardShortcuts: [String] = []
  var buttons: [ContentModalButton] = []
  /// Old `ModalContent.horizontalFlipIcon`.
  var iconFlipped = false
  /// Gap from the text to `content` when the content continues the text (a permission prompt's "This website would
  /// like to:" and its list); nil: the text keeps its own bottom padding and the content sits a section below.
  var contentSpacing: CGFloat?
  @ViewBuilder var content: () -> Content

  var body: some View {
    VStack(spacing: 20) {
      VStack(spacing: contentSpacing ?? 20) {
        ContentModalPageContent(icon: icon, iconColor: iconColor, title: title, text: text, keyboardShortcuts: keyboardShortcuts,
                                iconFlipped: iconFlipped, textBottomPadding: contentSpacing == nil ? 18 : 0)
        content()
      }
      if !buttons.isEmpty {
        VStack(spacing: 8) {
          ForEach(Array(buttons.enumerated()), id: \.offset) { index, button in
            ContentModalActionButton(button: button)
              .padding(.bottom, buttons.count > 2 && index == buttons.count - 2 && button.role != .cancelAction ? 7 : 0)
          }
        }
      }
    }
    .padding(.vertical, 20)
    .padding(.horizontal, 20)
    .frame(width: Metrics.modalWidthSkinny)
    .background {  // the Lazy Search glass from macOS 26, like the app's dialogs (2026-10-29)
      if LiquidGlass.isAvailable { PanelGlass(cornerRadius: 18, rimInset: 1) } else { palette.background }
    }
    .panelOverlay(showShadow: false, showOverlay: true, cornerRadius: 18)
  }
}

extension ContentModalCard where Content == EmptyView {
  init(title: String? = nil, icon: ContentModalIcon? = nil, iconColor: Color? = nil, text: String? = nil,
       keyboardShortcuts: [String] = [], buttons: [ContentModalButton] = [], iconFlipped: Bool = false) {
    self.init(title: title, icon: icon, iconColor: iconColor, text: text, keyboardShortcuts: keyboardShortcuts, buttons: buttons,
              iconFlipped: iconFlipped) { EmptyView() }
  }
}

/// `ModalViewPageContent` (skinny): icon 30 semibold in the accent (top 10, bottom 12), `.title.bold()` title,
/// optional key caps, markdown body in secondary (vertical padding 18), 220 wide.
struct ContentModalPageContent: View {
  @Environment(Palette.self) private var palette
  let icon: ContentModalIcon?
  var iconColor: Color?
  let title: String?
  let text: String?
  var keyboardShortcuts: [String] = []
  var iconFlipped = false
  var textBottomPadding: CGFloat = 18

  private var keyCapStyle: ContentKeyCapView.Style {
    if keyboardShortcuts == ["command", ";"] { return .plain }
    return keyboardShortcuts.contains("shift") || keyboardShortcuts.contains("arrow.right") ? .secondary : .primary
  }

  var body: some View {
    VStack(alignment: .center, spacing: 0) {
      ZStack(alignment: .top) {
        if let icon {
          ContentIconPrime(icon: icon, color: iconColor ?? palette.accent, font: .system(size: 30, weight: .semibold), size: 30)
            .scaleEffect(x: iconFlipped ? -1 : 1, y: 1)
            .padding(.top, 10)
        }
      }
      .padding(.bottom, 12)

      VStack(alignment: .center, spacing: 8) {
        if let title, !title.isEmpty {
          Text(title)
            .font(.title.bold())
            .multilineTextAlignment(.center)
        }
        ContentKeyCapRow(keys: keyboardShortcuts, style: keyCapStyle)
      }

      if let text, !text.isEmpty {
        Text(LocalizedStringKey(text))
          .foregroundStyle(.secondary)
          .font(.body.weight(.regular))
          .fixedSize(horizontal: false, vertical: true)
          .multilineTextAlignment(.center)
          .padding(.top, 18)
          .padding(.bottom, textBottomPadding)
      }
    }
    .frame(width: 220)
  }
}

/// `ModalView.ActionButton` (skinny): full width (min 200), optional 15 pt icon, one-line title, key-cap hints
/// ("return" / "esc" always for main / cancel, others on hover) mirrored invisibly on the left to keep the title
/// centred. Keyboard triggering is done by the presenting view's key monitor.
struct ContentModalActionButton: View {
  let button: ContentModalButton
  @State private var hovering = false

  @ViewBuilder
  private var shortcuts: some View {
    if hovering || [.mainAction, .cancelAction].contains(button.role), !button.triggerShortcuts.isEmpty {
      HStack(spacing: 0) {
        ForEach(Array(button.triggerShortcuts.enumerated()), id: \.offset) { _, key in
          ContentKeyCapView(keyboardShortcut: key, highlighted: hovering, size: 17, style: .actionButton(button.role))
        }
      }
    }
  }

  var body: some View {
    Button(action: button.action) {
      HStack(spacing: 0) {
        shortcuts
          .opacity(0)
          .padding(.trailing, 5)
          .frame(minWidth: 0)
          .layoutPriority(-1)

        Spacer(minLength: 0)

        if let icon = button.icon {
          ContentIconPrime(icon: .icon(icon), font: .system(size: 12), size: 15)
            .frame(width: 20, height: 15)
        }

        Text(button.title)
          .lineLimit(1)

        Spacer(minLength: 0)

        shortcuts
          .padding(.leading, 5)
      }
      .frame(maxWidth: .infinity)
    }
    .frame(minWidth: 200, maxWidth: .infinity)
    .buttonStyle(ActionButtonStyle(button.role))
    .onHover { hovering = $0 }
    .accessibilityIdentifier("promptModal.button.\(button.title)")
    .e2eFrame("promptModal.button.\(button.title)")
  }
}

extension ContentModalButton {
  /// `ConfirmationRequest.Button.Style` → modal button role.
  static func role(for style: ConfirmationRequest.Button.Style) -> ActionButtonStyle.Role {
    switch style {
    case .main: return .mainAction
    case .secondary: return .secondaryAction
    case .cancel: return .cancelAction
    case .danger: return .mildDanger
    }
  }
}
