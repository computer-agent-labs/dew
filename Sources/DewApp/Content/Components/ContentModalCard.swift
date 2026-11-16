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
  /// The button's accessibility and E2E id when it isn't `promptModal.button.<title>` (an agent's question's).
  var testID: String?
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
  /// The card's width; nil: as wide as it's given (Dew Agent's question card spans its chat).
  var width: CGFloat? = Metrics.modalWidthSkinny
  /// Two buttons in one row, the main one on the right (macOS order), at equal widths, each with its key cap.
  var buttonsSideBySide = false
  /// The title in two lines at most, set smaller before it would be cut (Dew Agent's cards, whose names are shortened to
  /// fit and shown whole under it). Off: it wraps in full, as a page's prompt naming its site must.
  var titleFits = false
  @ViewBuilder var content: () -> Content

  var body: some View {
    VStack(spacing: 20) {
      VStack(spacing: contentSpacing ?? 20) {
        ContentModalPageContent(icon: icon, iconColor: iconColor, title: title, text: text, keyboardShortcuts: keyboardShortcuts,
                                iconFlipped: iconFlipped, textBottomPadding: contentSpacing == nil ? 18 : 0,
                                width: width == nil ? nil : 220, titleFits: titleFits)
        content()
      }
      if buttonsSideBySide, buttons.count == 2 {
        // In a row while both fit whole at one width; stacked (main on top) in a narrow panel.
        ViewThatFits(in: .horizontal) {
          ContentModalButtonRow(spacing: 8) {
            ForEach(Array(buttons.sorted { Self.rowOrder($0) < Self.rowOrder($1) }.enumerated()), id: \.offset) { _, button in
              ContentModalActionButton(button: button, minWidth: 0)
            }
          }
          VStack(spacing: 8) {
            ForEach(Array(buttons.enumerated()), id: \.offset) { _, button in ContentModalActionButton(button: button, minWidth: 0) }
          }
          // The narrowest panel: the titles whole, without their key caps (the keys still work).
          VStack(spacing: 8) {
            ForEach(Array(buttons.enumerated()), id: \.offset) { _, button in
              ContentModalActionButton(button: button, minWidth: 0, showsShortcuts: false)
            }
          }
        }
      } else if !buttons.isEmpty {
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
    .frame(width: width)
    .frame(maxWidth: width == nil ? .infinity : nil)
    .background {  // the Lazy Search glass from macOS 26, like the app's dialogs (2026-10-29)
      if LiquidGlass.isAvailable { PanelGlass(cornerRadius: 18, rimInset: 1) } else { palette.background }
    }
    .panelOverlay(showShadow: false, showOverlay: true, cornerRadius: 18)
  }
}

/// Buttons in a row at one width, the widest's: its ideal width is what that takes, so `ViewThatFits` picks the row only
/// when every title and key cap fits whole.
struct ContentModalButtonRow: Layout {
  var spacing: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let ideals = subviews.map { $0.sizeThatFits(.unspecified) }
    let count = CGFloat(subviews.count)
    let needed = (ideals.map(\.width).max() ?? 0) * count + spacing * max(0, count - 1)
    return CGSize(width: proposal.width ?? needed, height: ideals.map(\.height).max() ?? 0)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let count = CGFloat(subviews.count)
    let width = (bounds.width - spacing * max(0, count - 1)) / max(1, count)
    for (index, subview) in subviews.enumerated() {
      subview.place(at: CGPoint(x: bounds.minX + CGFloat(index) * (width + spacing), y: bounds.minY),
                    proposal: ProposedViewSize(width: width, height: bounds.height))
    }
  }
}

extension ContentModalCard {
  /// In a row: the main action last, on the right.
  static func rowOrder(_ button: ContentModalButton) -> Int { button.role == .mainAction ? 1 : 0 }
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
  /// nil: as wide as the card.
  var width: CGFloat? = 220
  /// `ContentModalCard.titleFits`.
  var titleFits = false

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
            .lineLimit(titleFits ? 2 : nil)
            .minimumScaleFactor(titleFits ? 0.6 : 1)
            .fixedSize(horizontal: false, vertical: titleFits)
            .e2eFrame("contentModal.title")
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
    .frame(width: width)
    .frame(maxWidth: width == nil ? .infinity : nil)
  }
}

/// `ModalView.ActionButton` (skinny): full width (min 200), optional 15 pt icon, one-line title, key-cap hints
/// ("return" / "esc" always for main / cancel, others on hover) mirrored invisibly on the left to keep the title
/// centred. Keyboard triggering is done by the presenting view's key monitor.
struct ContentModalActionButton: View {
  let button: ContentModalButton
  /// 0 in a row of two (`ContentModalCard.buttonsSideBySide`).
  var minWidth: CGFloat = 200
  /// Off where there's no room for them (`ContentModalCard.buttonsSideBySide` in the narrowest panel).
  var showsShortcuts = true
  @State private var hovering = false

  @ViewBuilder
  private var shortcuts: some View {
    if showsShortcuts, hovering || [.mainAction, .cancelAction].contains(button.role), !button.triggerShortcuts.isEmpty {
      HStack(spacing: 0) {
        ForEach(Array(ShortcutModifiers.menuOrdered(button.triggerShortcuts).enumerated()), id: \.offset) { _, key in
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
          .frame(minWidth: 0, idealWidth: 0)  // only centres the title: not part of what the button needs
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
    .frame(minWidth: minWidth, maxWidth: .infinity)
    .buttonStyle(ActionButtonStyle(button.role))
    // Pointer action: none — the hover look
    .onHover { hovering = $0 }
    .accessibilityIdentifier(button.testID ?? "promptModal.button.\(button.title)")
    .e2eFrame(button.testID ?? "promptModal.button.\(button.title)")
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
