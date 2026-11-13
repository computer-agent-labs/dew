import DewCore
import SwiftUI

/// The standard alert/dialog template: icon, title, optional keycaps, markdown body, custom content and
/// buttons. `skinny` = 300 pt, centred; `wide` = 590 pt, leading-aligned.
enum ModalDialogStyle: Equatable {
  case skinny, wide
  var width: CGFloat { self == .skinny ? 300 : 590 }
}

struct ModalDialogView<Content: View>: View {
  typealias Style = ModalDialogStyle

  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }

  var title: String?
  var icon: IconSpec?
  var iconColor: Color?
  var text: String?
  var horizontalFlipIcon = false
  var keyboardShortcuts: [String] = []
  var buttons: [ModalButton] = []
  var style: Style = .skinny
  var showBorder = true
  /// The content ends with buttons of its own (the report sheets): no button row after it, and no 20 pt gap for one.
  var contentHasButtons = false
  /// Injected after every button (sensitive operations dismiss after acting).
  var afterButtonAction: (() -> Void)?
  @ViewBuilder var content: () -> Content

  var body: some View {
    let _ = assert(!contentHasButtons || buttons.isEmpty, "contentHasButtons: the content draws the buttons, so none are passed")
    VStack(spacing: 20) {
      ModalDialogPageContent(icon: icon, iconColor: iconColor, title: title, text: text, style: style, keyboardShortcuts: keyboardShortcuts,
                             horizontalFlipIcon: horizontalFlipIcon)
      content()
      if !contentHasButtons { buttonRow }
    }
    .padding(.vertical, style == .wide ? 35 : 20)
    .padding(.horizontal, style == .wide ? 40 : 20)
    .frame(width: style.width)
    .background {  // the Lazy Search glass from macOS 26 (2026-10-29)
      if LiquidGlass.isAvailable { PanelGlass(cornerRadius: 18, rimInset: showBorder ? 1 : 0) } else { theme.background }
    }
    .modifier(OptionalPanelOverlay(show: showBorder, cornerRadius: 18))
  }

  @ViewBuilder private var buttonRow: some View {
    switch style {
    case .skinny:
      VStack(spacing: 8) {
        ForEach(Array(buttons.enumerated()), id: \.element.id) { index, button in
          ModalActionButtonView(button: button, skinny: true, afterAction: afterButtonAction)
            .padding(.bottom, buttons.count > 2 && index == buttons.count - 2 && button.style != .cancelAction ? 7 : 0)
        }
      }
    case .wide:
      HStack(spacing: 8) {
        ForEach(Array(buttons.enumerated()), id: \.element.id) { index, button in
          if buttons.count > 2, index == buttons.count - 1, button.style == .cancelAction {
            Spacer(minLength: 0)
          }
          ModalActionButtonView(button: button, skinny: false, afterAction: afterButtonAction)
          if buttons.count <= 2, index == buttons.count - 1 {
            Spacer()
          }
        }
      }
      .padding(.leading, -2)
    }
  }
}

extension ModalDialogView where Content == EmptyView {
  init(title: String? = nil, icon: IconSpec? = nil, iconColor: Color? = nil, text: String? = nil, horizontalFlipIcon: Bool = false,
       keyboardShortcuts: [String] = [], buttons: [ModalButton] = [], style: Style = .skinny, afterButtonAction: (() -> Void)? = nil) {
    self.init(title: title, icon: icon, iconColor: iconColor, text: text, horizontalFlipIcon: horizontalFlipIcon, keyboardShortcuts: keyboardShortcuts,
              buttons: buttons, style: style, afterButtonAction: afterButtonAction) { EmptyView() }
  }
}

private struct OptionalPanelOverlay: ViewModifier {
  let show: Bool
  let cornerRadius: CGFloat
  func body(content: Content) -> some View {
    if show { content.panelOverlay(showOverlay: true, cornerRadius: cornerRadius) } else { content }
  }
}

/// Icon + title + keycaps + markdown text.
struct ModalDialogPageContent: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let icon: IconSpec?
  var iconColor: Color?
  let title: String?
  let text: String?
  var style: ModalDialogStyle = .skinny
  var keyboardShortcuts: [String] = []
  var horizontalFlipIcon = false

  private var keycapStyle: KeycapView.Style {
    if keyboardShortcuts == ["command", ";"] { return .plain }
    return keyboardShortcuts.contains("shift") || keyboardShortcuts.contains("arrow.right") ? .secondary : .primary
  }

  var body: some View {
    let wide = style == .wide
    VStack(alignment: wide ? .leading : .center, spacing: 0) {
      ZStack(alignment: .top) {
        if let icon {
          IconGlyph(icon: icon, color: iconColor ?? theme.accent,
                    font: wide ? .system(size: 35).bold() : .system(size: 30, weight: .semibold), size: wide ? 40 : 30)
            .scaleEffect(x: horizontalFlipIcon ? -1 : 1)
            .padding(.top, 10)
        }
      }
      .padding(.bottom, 12)
      .padding(.leading, wide ? -2 : 0)

      VStack(alignment: wide ? .leading : .center, spacing: 8) {
        if let title, !title.isEmpty {
          Text(title)
            .font(.title.bold())
            .multilineTextAlignment(wide ? .leading : .center)
        }
        if !keyboardShortcuts.isEmpty {
          HStack(spacing: 0) {
            ForEach(Array(ShortcutModifiers.menuOrdered(keyboardShortcuts).enumerated()), id: \.offset) { _, key in KeycapView(token: key, style: keycapStyle) }
          }
        }
      }

      if let text, !text.isEmpty {
        Text(LocalizedStringKey(text))
          .foregroundColor(.secondary)
          .font(.body.weight(.regular))
          .fixedSize(horizontal: false, vertical: true)
          .multilineTextAlignment(wide ? .leading : .center)
          .padding(.vertical, 18)
          .frame(maxWidth: wide ? .infinity : nil, alignment: .leading)
      }
    }
    .frame(maxWidth: wide ? .infinity : nil, alignment: .leading)
    .frame(width: wide ? nil : 220)
  }
}
