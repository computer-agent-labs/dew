import DewCore
import SwiftUI

/// One modal button: the modals' raised key (`ModalKeyButtonStyle`) plus keycap hints
/// ("return" for the main action, "esc" for cancel; other buttons show theirs on hover). Skinny modals reserve an
/// invisible copy of the hints on the leading side to keep the title centred.
struct ModalActionButtonView: View {
  @Environment(Palette.self) private var palette: Palette?
  @Environment(\.commandEnvironment) private var env
  let button: ModalButton
  let skinny: Bool
  /// In a modal's row (`ModalButtonRow`): its own width, or the whole of what the row gives it, the title 15 pt in and
  /// its hints 5 pt after it.
  var inRow = false
  /// Injected after the button's own action (sensitive operations dismiss after acting).
  var afterAction: (() -> Void)?
  @State private var hovering = false

  private var triggerShortcuts: [String] { button.triggerShortcuts }
  /// Hovered while it's on (an off key's hints don't light up: `TwinPromptCard.ActionButton.hovering`).
  private var lit: Bool { hovering && button.isEnabled }

  @ViewBuilder private var hints: some View {
    // Laid out even while hidden, so a button in a row keeps its hover-only keys' room (`TwinPromptCard.ActionButton`'s
    // caps): shown, they'd otherwise widen it and move the row.
    if !triggerShortcuts.isEmpty {
      HStack(spacing: 0) {
        ForEach(Array(ShortcutModifiers.menuOrdered(triggerShortcuts).enumerated()), id: \.offset) { _, token in
          KeycapView(token: token, highlighted: lit, size: 17, style: .actionButton(button.style))
        }
      }
      .opacity(lit || [.mainAction, .cancelAction].contains(button.style) ? 1 : 0)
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
      .frame(maxWidth: skinny || inRow ? .infinity : nil, alignment: inRow ? .leading : .center)
    }
    .frame(minWidth: skinny ? 200 : nil, maxWidth: skinny ? .infinity : nil)
    .buttonStyle(ModalKeyButtonStyle(self.button.style))
    .disabled(!self.button.isEnabled)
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

/// A modal's action button (2026-11-28): `ActionButtonStyle`'s role colours (accent main, grey cancel,
/// raspberry delete), type (13 pt semibold) and size (15 × 12 pt in, 40 tall) on the selected page row's raised key
/// (`TabRowView`'s pill): corners 8, the emboss (`EmbossedEdges`) and the key's bottom (`KeyEdge`, its foot in dark
/// too). Hovered, the role's hovered fill. Pressed, it goes flat, as a pressed row does: no emboss and no key's bottom,
/// the hovered fill a step lighter, and no shrink. Off: 50 %. Nothing it sits in may clip its shadow (design rule S7).
/// Only modals' buttons wear it (`TwinModalKeyFace` in the AppKit app); elsewhere `ActionButtonStyle` stays.
struct ModalKeyButtonStyle: ButtonStyle {
  var role: ActionButtonRole

  init(_ role: ActionButtonRole) {
    self.role = role
  }

  func makeBody(configuration: Configuration) -> some View {
    ModalKeyButtonBody(configuration: configuration, role: role)
      .dewButtonPointer()
  }
}

private struct ModalKeyButtonBody: View {
  @Environment(Palette.self) private var palette: Palette?
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.colorScheme) private var colorScheme
  let configuration: ButtonStyleConfiguration
  let role: ActionButtonRole
  @State private var pointerInside = false
  // Driven from `isPressed` via onChange so the press never blocks removal transitions (`StandardButtonStyle`'s).
  @State private var pressed = false

  var body: some View {
    let colors = ActionButtonStyle.colors(for: role, background: palette?.background ?? .staticBackground, accent: palette?.accent ?? .accentMain)
    let hovered = pointerInside && isEnabled
    let fill = pressed ? colors.hoveredBackground.highlighted(.low) : hovered ? colors.hoveredBackground : colors.background
    // A grey (untinted) face in light takes the emboss's full-white light (design rule G14), as Lazy Search's row.
    let peak: Double? = colorScheme == .light && Self.isNeutral(role, hovered: hovered) ? 1 : nil
    let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
    configuration.label
      .font(.system(size: 13, weight: .semibold))
      .foregroundStyle(hovered ? colors.hoveredForeground : colors.foreground)
      .padding(.horizontal, 15)
      .padding(.vertical, 12)
      .onChange(of: configuration.isPressed) { _, isPressed in
        pressed = isPressed
      }
      .background {
        // As `TabRowView`'s pill pairs them: the key's bottom under the emboss; pressed, flat with it.
        shape.fill(fill)
          .keyEdge(!pressed, cornerRadius: 8, darkFoot: true)
          .embossed(!pressed, cornerRadius: 8, peak: peak)
      }
      .contentShape(Rectangle())
      .opacity(isEnabled ? 1 : StandardButtonStyle.disabledOpacity)
      // Pointer action: none — the hover look
      .onHover { pointerInside = $0 }
      .animationWrapper(.interactiveSpring(), value: hovered)
      .animationWrapper(pressed ? .interactiveSpring() : .spring(response: 0.2, dampingFraction: 0.3), value: pressed)
  }

  /// Its face is the window's grey, not a colour: Cancel, and the surprise delete until hovered turns it red
  /// (`TwinModalKeyFace.isNeutral`).
  static func isNeutral(_ role: ActionButtonRole, hovered: Bool) -> Bool {
    role == .cancelAction || (role == .surpriseDanger && !hovered)
  }
}

extension View {
  /// A modal's action button look: the raised key (`ModalKeyButtonStyle`), or `ActionButtonStyle`'s flat fill where
  /// `raised` is off (a card that fills its width, as Dew Agent's Help card in the chat).
  @ViewBuilder
  func modalActionButtonStyle(_ role: ActionButtonRole, raised: Bool = true) -> some View {
    if raised { buttonStyle(ModalKeyButtonStyle(role)) } else { buttonStyle(ActionButtonStyle(role)) }
  }
}

/// Where a modal's action buttons sit (after Arc's dialogs), as `TwinModalButtonRow`: one row at
/// the buttons' own widths (whole points) against the right edge, 8 pt apart, cancels then the rest then the primaries,
/// the main last, so the main is rightmost. With three or more, when there are both, the extra choices go to the left
/// edge. Its ideal width is what the row needs, so a `ViewThatFits` falls back to the stack when it doesn't fit, and a
/// skinny card widens to hold it (`ModalCardWidth`).
struct ModalButtonRow: Layout {
  /// The buttons' roles, in their order.
  var roles: [ActionButtonRole]
  /// How far the row reaches past each side of the room it's given (the report sheet's 2 pt out).
  var outset: CGFloat = 0

  /// The widest a skinny card grows to hold its row, or its title on one line (`TwinModalButtonRow.widestCard`).
  static let widestCard: CGFloat = 460

  private static func isPrimary(_ role: ActionButtonRole) -> Bool { [.mainAction, .mildDanger, .touchIdAction].contains(role) }
  private static func isCancel(_ role: ActionButtonRole) -> Bool { [.cancelAction, .surpriseDanger].contains(role) }

  /// The width a row of buttons this wide needs (8 pt apart).
  static func rowWidth(_ widths: [CGFloat]) -> CGFloat { widths.reduce(0, +) + CGFloat(max(0, widths.count - 1)) * 8 }

  /// Each button's x in a row `inner` wide, in the buttons' own order (`TwinModalButtonRow.frames`).
  static func positions(widths: [CGFloat], roles: [ActionButtonRole], inner: CGFloat) -> [CGFloat] {
    let indices = Array(widths.indices)
    let role = { (i: Int) in i < roles.count ? roles[i] : .secondaryAction }
    let cancels = indices.filter { isCancel(role($0)) }
    // The main action last, so it's rightmost beside a danger (Cancel as the main, Save anyway).
    let primaries = indices.filter { isPrimary(role($0)) && role($0) != .mainAction } + indices.filter { role($0) == .mainAction }
    let others = indices.filter { !isCancel(role($0)) && !isPrimary(role($0)) }
    let split = widths.count >= 3 && !others.isEmpty && !primaries.isEmpty
    let left = split ? others : []
    let right = split ? cancels + primaries : cancels + others + primaries
    var xs = [CGFloat](repeating: 0, count: widths.count)
    var lx: CGFloat = 0
    for i in left {
      xs[i] = lx
      lx += widths[i] + 8
    }
    var rx = inner
    for i in right.reversed() {
      rx -= widths[i]
      xs[i] = rx
      rx -= 8
    }
    return xs
  }

  private func widths(_ subviews: Subviews) -> [CGFloat] { subviews.map { ceil($0.sizeThatFits(.unspecified).width) } }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let height = subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
    return CGSize(width: proposal.width ?? max(0, Self.rowWidth(widths(subviews)) - 2 * outset), height: height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let widths = widths(subviews)
    let xs = Self.positions(widths: widths, roles: roles, inner: bounds.width + 2 * outset)
    for (index, subview) in subviews.enumerated() {
      subview.place(at: CGPoint(x: bounds.minX - outset + xs[index], y: bounds.minY), anchor: .topLeading,
                    proposal: ProposedViewSize(width: widths[index], height: bounds.height))
    }
  }
}

extension View {
  /// Takes no part in a modal card's ideal width (`ModalCardWidth`), and the whole of what it's given: the card's text,
  /// its content and a lone button don't widen it; only its title and its row of buttons do.
  /// Off (`isOn` false), left as it is.
  @ViewBuilder
  func modalCardIdealWidthZero(_ isOn: Bool = true, alignment: Alignment = .center) -> some View {
    if isOn { frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: alignment) } else { self }
  }
}

/// A skinny modal card's width (`TwinPromptCard.cardWidth`): its own width, widened up to `ModalButtonRow.widestCard`
/// to hold its row of buttons and its title on one line, read from the card's ideal width, which only those two give
/// (`modalCardIdealWidthZero` on the rest).
struct ModalCardWidth: Layout {
  /// Its width before it widens (300 pt, `Metrics.modalWidthSkinny`).
  var base: CGFloat

  /// The most it may be: what's around it less its margins (`EnvironmentValues.modalCardRoom`). Narrower than `base` (a
  /// page's card in a narrow pane), the card takes the room, its text wrapping.
  var room: CGFloat = .infinity

  private func width(_ subviews: Subviews) -> CGFloat {
    let ideal = subviews.first.map { ceil($0.sizeThatFits(.unspecified).width) } ?? 0
    return min(max(base, min(ModalButtonRow.widestCard, ideal)), room)
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = width(subviews)
    let height = subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: proposal.height)).height ?? 0
    return CGSize(width: width, height: height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
  }
}

extension EnvironmentValues {
  /// How wide a skinny modal card may be where it shows (`ModalCardWidth.room`): a mini-window's page less 20 pt each
  /// side, so a long title can't push the card past a 400 pt window (`TwinPromptCard.fit(room:)`); a pane's page less its
  /// margins (`PageCards.paneCardWidth`), so a page's card fits a narrow side pane. Unset over a browser window, at least
  /// 600 pt wide.
  @Entry var modalCardRoom: CGFloat = .infinity
}

/// A modal card's title reads on one line: its width with the 2 pt AppKit gives a label (`TwinPromptCard`'s `needed`,
/// less the card's 40 pt padding), and `iconRoom` before it for an inline icon.
enum ModalTitleWidth {
  static func ideal(_ title: String?, iconRoom: CGFloat) -> CGFloat {
    guard let title, !title.isEmpty else { return iconRoom }
    let one = ceil(NSAttributedString(string: title, attributes: [.font: NSFont.boldSystemFont(ofSize: 22)]).size().width)
    return one + iconRoom + 2
  }
}
