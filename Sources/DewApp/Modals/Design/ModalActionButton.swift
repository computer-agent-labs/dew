import DewCore
import SwiftUI

/// One modal button: design-system `ActionButtonStyle` plus keycap hints ("return" for
/// the main action, "esc" for cancel; other buttons show theirs on hover). Skinny modals reserve an invisible copy of
/// the hints on the leading side to keep the title centred.
struct ModalActionButtonView: View {
  @Environment(Palette.self) private var palette: Palette?
  @Environment(\.commandEnvironment) private var env
  let button: ModalButton
  let skinny: Bool
  /// Injected after the button's own action (sensitive operations dismiss after acting).
  var afterAction: (() -> Void)?
  @State private var hovering = false

  private var triggerShortcuts: [String] { button.triggerShortcuts }

  @ViewBuilder private var hints: some View {
    if hovering || [.mainAction, .cancelAction].contains(button.style), !triggerShortcuts.isEmpty {
      HStack(spacing: 0) {
        ForEach(Array(ShortcutModifiers.menuOrdered(triggerShortcuts).enumerated()), id: \.offset) { _, token in
          KeycapView(token: token, highlighted: hovering, size: 17, style: .actionButton(button.style))
        }
      }
    }
  }

  var body: some View {
    let button = Button {
      // A Cancel that closes the modal is a cancel as Esc is: back to the mini-window it was opened from (`ModalCenter`).
      if self.button.style == .cancelAction, let modals = env?.modals {
        modals.cancelling { self.button.action(); afterAction?() }
      } else {
        self.button.action()
        afterAction?()
      }
    } label: {
      HStack(spacing: 0) {
        if skinny {
          hints.opacity(0).padding(.trailing, 5).frame(minWidth: 0).layoutPriority(-1)
          Spacer(minLength: 0)
        }
        if let icon = self.button.icon {
          IconGlyph(icon: icon, font: .system(size: 12), size: 15).frame(width: 20, height: 15)
        }
        Text(self.button.title).lineLimit(1)
        if skinny { Spacer(minLength: 0) }
        hints.padding(.leading, 5)
      }
      .frame(maxWidth: skinny ? .infinity : nil)
    }
    .frame(minWidth: skinny ? 200 : nil, maxWidth: skinny ? .infinity : nil)
    .buttonStyle(ActionButtonStyle(self.button.style))
    .cmdHover { hovering = $0 }
    .e2eFrame("modal.button.\(self.button.title)")

    // Only the keys the hint shows press it: before, every button but Cancel took ⏎, so ⏎ deleted archived workspaces
    // for good (no hint on the red button), picked between two buttons, and pressed "Mark subpages as done" (⌥D).
    if let shortcut = Self.keyboardShortcut(for: triggerShortcuts) {
      button.keyboardShortcut(shortcut)
    } else {
      button
    }
  }

  /// Keycap tokens (`["return"]`, `["option", "D"]`) as a SwiftUI shortcut; nil when they name no single key.
  static func keyboardShortcut(for tokens: [String]) -> KeyboardShortcut? {
    var modifiers: EventModifiers = []
    var key: KeyEquivalent?
    for token in tokens {
      switch token.lowercased() {
      case "command": modifiers.insert(.command)
      case "option": modifiers.insert(.option)
      case "control": modifiers.insert(.control)
      case "shift": modifiers.insert(.shift)
      case "return": key = .return
      case "esc", "escape": key = .escape
      case "space": key = .space
      case "arrow.up", "↑": key = .upArrow
      case "arrow.down", "↓": key = .downArrow
      case "arrow.left", "←": key = .leftArrow
      case "arrow.right", "→": key = .rightArrow
      case let other where other.count == 1: key = KeyEquivalent(Character(other))
      default: return nil
      }
    }
    guard let key else { return nil }
    if modifiers.isEmpty, key == .return { return .defaultAction }
    if modifiers.isEmpty, key == .escape { return .cancelAction }
    return KeyboardShortcut(key, modifiers: modifiers)
  }
}
