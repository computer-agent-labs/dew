import DewCore
import SwiftUI

/// The standard alert/dialog template: icon, title, optional keycaps, markdown body, custom content and
/// buttons. Both read from the left as Arc's dialogs do, the icon inline before the title, and put their buttons in one
/// row against the right edge (`ModalButtonRow`). `skinny` = 300 pt, widened up to 460 pt to hold its
/// row and its title on one line (`ModalCardWidth`); `wide` = 590 pt.
enum ModalDialogStyle: Equatable {
  case skinny, wide
  var width: CGFloat { self == .skinny ? 300 : 590 }
}

struct ModalDialogView<Content: View>: View {
  typealias Style = ModalDialogStyle

  @Environment(Palette.self) private var palette: Palette?
  @Environment(\.modalCardRoom) private var cardRoom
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
    let card = VStack(spacing: 20) {
      ModalDialogPageContent(icon: icon, iconColor: iconColor, title: title, text: text, style: style, keyboardShortcuts: keyboardShortcuts,
                             horizontalFlipIcon: horizontalFlipIcon)
      content().modalCardIdealWidthZero(style == .skinny)
      if !contentHasButtons { buttonRow }
    }
    .padding(.vertical, style == .wide ? 35 : 20)
    .padding(.horizontal, style == .wide ? 40 : 20)
    Group {
      if style == .skinny {
        ModalCardWidth(base: style.width, room: cardRoom) { card }
      } else {
        card.frame(width: style.width)
      }
    }
    .background {  // the Lazy Search glass from macOS 26 (2026-10-29)
      if LiquidGlass.isAvailable { PanelGlass(cornerRadius: 18, rimInset: showBorder ? 1 : 0) } else { theme.background }
    }
    .modifier(OptionalPanelOverlay(show: showBorder, cornerRadius: 18))
  }

  @ViewBuilder private var buttonRow: some View {
    switch style {
    case .skinny:
      // One row against the right edge (`ModalButtonRow`); stacked as before when it doesn't fit even widened.
      ViewThatFits(in: .horizontal) {
        row
        VStack(spacing: 8) {
          ForEach(Array(buttons.enumerated()), id: \.element.id) { index, button in
            ModalActionButtonView(button: button, skinny: true, afterAction: afterButtonAction)
              .padding(.bottom, buttons.count > 2 && index == buttons.count - 2 && button.style != .cancelAction ? 7 : 0)
          }
        }
      }
      // A lone button doesn't widen the card (`TwinPromptCard`: only a row of two or more).
      .frame(minWidth: 0, idealWidth: buttons.count < 2 ? 0 : nil, maxWidth: .infinity)
    case .wide:
      ViewThatFits(in: .horizontal) {
        row
        wideRowFromTheLeft
      }
    }
  }

  /// The buttons in one row against the right edge, the main rightmost (`ModalButtonRow`).
  private var row: some View {
    ModalButtonRow(roles: buttons.map(\.style)) {
      ForEach(buttons) { button in
        ModalActionButtonView(button: button, skinny: false, inRow: true, afterAction: afterButtonAction)
      }
    }
  }

  /// A wide dialog's row as before, when the right-edge row doesn't fit: from the left (2 pt out), 8 apart.
  private var wideRowFromTheLeft: some View {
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

/// Icon + title + keycaps + markdown text, read from the left as Arc's dialogs (2026-11-28): the icon inline before the title, centred on its row (skinny: 30 pt, the title 40 pt in; wide: 40 pt, 2
/// pt out, the title 52 pt in; `TwinPromptCard`, `TwinWideDialog`), the title and text over the card's whole inside.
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

  private var hasTitle: Bool { !(title ?? "").isEmpty }
  /// The icon before the title on its row: a skinny card's always (`TwinPromptCard.inlineIcon`), a wide dialog's when
  /// it has a title (`TwinWideDialog.inlineIcon`).
  private var inlineIcon: Bool { icon != nil && (style == .skinny || hasTitle) }
  /// The icon's box and the gap after it, before an inline title.
  private var iconRoom: CGFloat { style == .wide ? 52 : 40 }

  @ViewBuilder private var iconGlyph: some View {
    if let icon {
      let wide = style == .wide
      IconGlyph(icon: icon, color: iconColor ?? theme.accent,
                font: wide ? .system(size: 35).bold() : .system(size: 30, weight: .semibold), size: wide ? 40 : 30)
        .scaleEffect(x: horizontalFlipIcon ? -1 : 1)
    }
  }

  var body: some View {
    let wide = style == .wide
    VStack(alignment: .leading, spacing: 0) {
      ZStack(alignment: .top) {
        if icon != nil, !inlineIcon {
          iconGlyph
            .padding(.top, 10)
        }
      }
      .padding(.bottom, 12)
      .padding(.leading, wide ? -2 : 0)

      VStack(alignment: .leading, spacing: 8) {
        if inlineIcon || hasTitle {
          HStack(alignment: .center, spacing: 0) {
            if inlineIcon {
              iconGlyph
                .frame(width: wide ? 40 : 30, height: wide ? 40 : 30)
                .offset(x: wide ? -2 : 0)
                .frame(width: iconRoom, alignment: .leading)
            }
            if let title, hasTitle {
              Text(title)
                .font(.title.bold())
                .multilineTextAlignment(.leading)
            }
          }
          // A skinny card widens to keep its title on one line (`ModalCardWidth`).
          .frame(minWidth: 0, idealWidth: wide ? 0 : ModalTitleWidth.ideal(title, iconRoom: inlineIcon ? iconRoom : 0), maxWidth: .infinity,
                 alignment: .leading)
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
          .multilineTextAlignment(.leading)
          .padding(.vertical, 18)
          .modalCardIdealWidthZero(alignment: .leading)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
