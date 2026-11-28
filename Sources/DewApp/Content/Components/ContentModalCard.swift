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
  /// More ways to answer, in Dew's list (`dewMenuList`) under an arrow joined to the button (a split button: Dew Agent's
  /// site card's Allow, with "Allow once").
  var more: [DewMenuItem] = []
  /// What VoiceOver calls the arrow.
  var moreLabel = "More options"
  /// The answers are the person's alone: the arrow refuses to open for input another agent delivers (`AgentInput`),
  /// saying this, and its list is hidden from `dew ui state`. Its rows' actions refuse on their own.
  var morePersonOnly: String?
  /// Its list shows every row whole (`DewMenuList.wholeRows`): a corner card's split buttons and an outside
  /// agent's approval in its chat, whose rows say exactly what they grant.
  var moreWholeRows = false
  var toolTip: String?
  /// What VoiceOver adds after the title ("For this chat").
  var hint: String?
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

/// A switch under a card's buttons, as a Settings row: its words on the left, Dew's small switch on the right (Dew Agent's
/// site card: "Let auto mode decide sites").
struct ContentModalSwitch {
  var title: String
  var isOn: Binding<Bool>
  var testID: String
  var toolTip: String?
}

/// The standard alert/dialog template, skinny variant:
/// 300 wide, padding 20, `VStack(spacing: 20)` of [icon · title · markdown text] → custom content → action buttons;
/// `palette.background` with the 18 pt panel overlay. A card of its own width reads from the left as Arc's dialogs, the
/// icon inline before the title, its buttons the modals' raised keys in one row against the right edge (2026-11-28;
/// `ModalButtonRow`), widened up to 460 pt to hold that row and its title on one line
/// (`ModalCardWidth`). One that fills its width (Dew Agent's Help card in the chat) stays centred, flat and stacked.
struct ContentModalCard<Content: View>: View {
  @Environment(Palette.self) private var palette
  @Environment(\.modalCardRoom) private var cardRoom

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
  /// The gap above the text (18; the screen share picker's is tighter, `ScreenSharePicker.promptTopPadding`).
  var textTopPadding: CGFloat = 18
  /// A switch row under the buttons (Dew Agent's site card: "Let auto mode decide sites").
  var footer: ContentModalSwitch?
  @ViewBuilder var content: () -> Content

  /// Its own width (not filling what it's given): read from the left, raised keys in one row (`TwinPromptCard.leading`).
  private var leading: Bool { width != nil }
  /// The stacked buttons' least width: 200 pt, less where the card is narrower than that leaves room for (a narrow
  /// pane's card, `modalCardRoom`).
  private var stackedMinWidth: CGFloat { min(200, max(0, min(width ?? .infinity, cardRoom) - 40)) }

  var body: some View {
    let card = VStack(spacing: 20) {
      VStack(spacing: contentSpacing ?? 20) {
        ContentModalPageContent(icon: icon, iconColor: iconColor, title: title, text: text, keyboardShortcuts: keyboardShortcuts,
                                iconFlipped: iconFlipped, textBottomPadding: contentSpacing == nil ? 18 : 0,
                                width: nil, leading: leading, titleFits: titleFits, textTopPadding: textTopPadding)
        content().modalCardIdealWidthZero(leading)
      }
      if leading, !buttons.isEmpty {
        // One row against the right edge (`ModalButtonRow`); arranged as before when it doesn't fit even widened.
        ViewThatFits(in: .horizontal) {
          ModalButtonRow(roles: buttons.map(\.role)) {
            ForEach(Array(buttons.enumerated()), id: \.offset) { _, button in
              ContentModalActionButton(button: button, minWidth: 0, raised: true, inRow: true)
            }
          }
          stackedButtons
        }
        // A lone button doesn't widen the card (`TwinPromptCard`: only a row of two or more).
        .frame(minWidth: 0, idealWidth: buttons.count < 2 ? 0 : nil, maxWidth: .infinity)
      } else {
        stackedButtons
      }
      if let footer { ContentModalSwitchRow(row: footer).modalCardIdealWidthZero(leading) }
    }
    .padding(.vertical, 20)
    .padding(.horizontal, 20)
    Group {
      if let width {
        ModalCardWidth(base: width, room: cardRoom) { card }
      } else {
        card.frame(maxWidth: .infinity)
      }
    }
    .background {  // the Lazy Search glass from macOS 26, like the app's dialogs (2026-10-29)
      if LiquidGlass.isAvailable { PanelGlass(cornerRadius: 18, rimInset: 1) } else { palette.background }
    }
    .panelOverlay(showShadow: false, showOverlay: true, cornerRadius: 18)
    .e2eFrame("contentModal.card")
  }

  /// The buttons as before the row: two side by side while they fit, else stacked full width.
  @ViewBuilder private var stackedButtons: some View {
    let raised = leading
    if buttonsSideBySide, buttons.count == 2 {
      // In a row while both fit whole at one width; stacked (main on top) in a narrow panel.
      ViewThatFits(in: .horizontal) {
        ContentModalButtonRow(spacing: 8) {
          ForEach(Array(buttons.sorted { Self.rowOrder($0) < Self.rowOrder($1) }.enumerated()), id: \.offset) { _, button in
            ContentModalActionButton(button: button, minWidth: 0, raised: raised)
          }
        }
        VStack(spacing: 8) {
          ForEach(Array(buttons.enumerated()), id: \.offset) { _, button in ContentModalActionButton(button: button, minWidth: 0, raised: raised) }
        }
        // The narrowest panel: the titles whole, without their key caps (the keys still work).
        VStack(spacing: 8) {
          ForEach(Array(buttons.enumerated()), id: \.offset) { _, button in
            ContentModalActionButton(button: button, minWidth: 0, showsShortcuts: false, raised: raised)
          }
        }
      }
    } else if !buttons.isEmpty {
      VStack(spacing: 8) {
        ForEach(Array(buttons.enumerated()), id: \.offset) { index, button in
          ContentModalActionButton(button: button, minWidth: stackedMinWidth, raised: raised)
            .padding(.bottom, buttons.count > 2 && index == buttons.count - 2 && button.role != .cancelAction ? 7 : 0)
        }
      }
    }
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
/// optional key caps, markdown body in secondary (vertical padding 18), 220 wide. `leading` (a card of its own width):
/// read from the left over the card's whole inside, the icon inline before the title, centred on its
/// row, the title 40 pt in (`TwinPromptCard.inlineIcon`).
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
  /// Read from the left, the icon inline before the title (`ContentModalCard.leading`).
  var leading = false
  /// `ContentModalCard.titleFits`.
  var titleFits = false
  /// `ContentModalCard.textTopPadding`.
  var textTopPadding: CGFloat = 18

  /// The inline icon's 30 pt and the 10 pt after it, before the title.
  private static let inlineIconRoom: CGFloat = 40

  private var keyCapStyle: ContentKeyCapView.Style {
    if keyboardShortcuts == ["command", ";"] { return .plain }
    return keyboardShortcuts.contains("shift") || keyboardShortcuts.contains("arrow.right") ? .secondary : .primary
  }

  @ViewBuilder private var iconView: some View {
    if let icon {
      ContentIconPrime(icon: icon, color: iconColor ?? palette.accent, font: .system(size: 30, weight: .semibold), size: 30)
        .scaleEffect(x: iconFlipped ? -1 : 1, y: 1)
    }
  }

  @ViewBuilder private var titleText: some View {
    if let title, !title.isEmpty {
      Text(title)
        .font(.title.bold())
        .multilineTextAlignment(leading ? .leading : .center)
        .lineLimit(titleFits ? 2 : nil)
        .minimumScaleFactor(titleFits ? 0.6 : 1)
        .fixedSize(horizontal: false, vertical: titleFits)
        .e2eFrame("contentModal.title")
    }
  }

  var body: some View {
    let alignment: HorizontalAlignment = leading ? .leading : .center
    VStack(alignment: alignment, spacing: 0) {
      ZStack(alignment: .top) {
        if !leading, icon != nil {
          iconView
            .padding(.top, 10)
        }
      }
      .padding(.bottom, 12)

      VStack(alignment: alignment, spacing: 8) {
        if leading {
          if icon != nil || !(title ?? "").isEmpty {
            HStack(alignment: .center, spacing: 0) {
              if icon != nil {
                iconView
                  .frame(width: 30, height: 30)
                  .frame(width: Self.inlineIconRoom, alignment: .leading)
              }
              titleText
            }
            // The card widens to keep its title on one line (`ModalCardWidth`).
            .frame(minWidth: 0, idealWidth: ModalTitleWidth.ideal(title, iconRoom: icon != nil ? Self.inlineIconRoom : 0), maxWidth: .infinity,
                   alignment: .leading)
          }
        } else {
          titleText
        }
        ContentKeyCapRow(keys: keyboardShortcuts, style: keyCapStyle)
      }

      if let text, !text.isEmpty {
        Text(LocalizedStringKey(text))
          .foregroundStyle(.secondary)
          .font(.body.weight(.regular))
          .fixedSize(horizontal: false, vertical: true)
          .multilineTextAlignment(leading ? .leading : .center)
          .padding(.top, textTopPadding)
          .padding(.bottom, textBottomPadding)
          .modalCardIdealWidthZero(leading, alignment: .leading)
      }
    }
    .frame(width: width)
    .frame(maxWidth: width == nil ? .infinity : nil, alignment: leading ? .leading : .center)
  }
}

/// `ContentModalSwitch`: a Settings switch row (`SettingsToggle`) in its card, under the buttons.
struct ContentModalSwitchRow: View {
  let row: ContentModalSwitch
  /// A refused turn-on (`isOn` reads off again): the switch is drawn anew, so it doesn't stay on.
  @State private var redraw = 0

  var body: some View {
    SettingsToggle(row.title, testID: row.testID, isOn: Binding(get: { row.isOn.wrappedValue }, set: { on in
      row.isOn.wrappedValue = on
      if on != row.isOn.wrappedValue { redraw += 1 }
    }))
    .id(redraw)
    .settingsCard()
    .modifier(ContentModalToolTip(text: row.toolTip))
  }
}

/// `ModalView.ActionButton` (skinny): full width (min 200), optional 15 pt icon, one-line title, shortcut hints
/// ("return" / "esc" always for main / cancel, others on hover) mirrored invisibly on the left to keep the title
/// centred. Keyboard triggering is done by the presenting view's key monitor.
struct ContentModalActionButton: View {
  let button: ContentModalButton
  /// 0 in a row of two (`ContentModalCard.buttonsSideBySide`).
  var minWidth: CGFloat = 200
  /// Off where there's no room for them (`ContentModalCard.buttonsSideBySide` in the narrowest panel).
  var showsShortcuts = true
  /// A split button's room each side of its words: less where two must fit side by side in the narrowest panel (Set Up's
  /// Open ⌄); the words stay centred in the wider button either way.
  var splitPadding: CGFloat = 15
  /// A modal's button: the raised key (`ModalKeyButtonStyle`); off, `ActionButtonStyle`'s flat fill. A split button
  /// stays flat either way, as in the AppKit app.
  var raised = false
  /// In a modal's row (`ModalButtonRow`): its own width, the title 15 pt in and its shortcut 5 pt after it, no mirror.
  var inRow = false
  @Environment(\.isEnabled) private var isEnabled
  @State private var hovering = false
  @State private var showingMore = false
  /// When the list last closed, so the click on the arrow that closed it from outside doesn't open it again.
  @State private var moreClosedAt: Date?

  @ViewBuilder
  private var shortcuts: some View {
    // Laid out even while hidden, so a button in a row keeps its hover-only shortcut's room (`TwinPromptCard.ActionButton`).
    if showsShortcuts, !button.triggerShortcuts.isEmpty {
      // Plain glyphs in the label's quieter colour, no key cap.
      ButtonShortcutText(tokens: ShortcutModifiers.menuOrdered(button.triggerShortcuts))
        .opacity((hovering && isEnabled) || [.mainAction, .cancelAction].contains(button.role) ? 1 : 0)
    }
  }

  var body: some View {
    if button.more.isEmpty {
      Button(action: button.action) { if inRow { rowLabel } else { label } }
        .frame(minWidth: minWidth, maxWidth: .infinity)
        .modalActionButtonStyle(button.role, raised: raised)
        // Pointer action: none — the hover look
        .onHover { hovering = $0 }
        .modifier(ContentModalToolTip(text: button.toolTip, hint: button.hint))
        .accessibilityIdentifier(id)
        .e2eFrame(id)
    } else {
      split
    }
  }

  private var id: String { button.testID ?? "promptModal.button.\(button.title)" }

  private var label: some View {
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
        .centeredOnLetters(button.title, size: 13, weight: .semibold)

      Spacer(minLength: 0)

      shortcuts
        .padding(.leading, 5)
    }
    .frame(maxWidth: .infinity)
  }

  /// In a row (`inRow`): the icon and title from the leading edge, the shortcut 5 pt after them (`TwinPromptCard`'s
  /// `inRow`).
  private var rowLabel: some View {
    HStack(spacing: 0) {
      if let icon = button.icon {
        ContentIconPrime(icon: .icon(icon), font: .system(size: 12), size: 15)
          .frame(width: 20, height: 15)
      }
      Text(button.title)
        .lineLimit(1)
        .centeredOnLetters(button.title, size: 13, weight: .semibold)
      shortcuts
        .padding(.leading, 5)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  /// A split button (2026-11-17): the answer and an arrow with the others in Dew's list, one rounded shape with
  /// no gap, two buttons. The answer takes the width, the arrow 32 pt, a thin line between them; each part
  /// darkens alone under the pointer and while pressed, the arrow too while its list is open.
  private var split: some View {
    HStack(spacing: 0) {
      Button(action: button.action) { label }
        .buttonStyle(ContentModalSplitPartStyle(role: button.role, horizontalPadding: splitPadding))
        // Pointer action: none — the hover look
        .onHover { hovering = $0 }
        .modifier(ContentModalToolTip(text: button.toolTip, hint: button.hint))
        .accessibilityIdentifier(id)
        .e2eFrame(id)
      Button(action: openMore) {
        Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold)).frame(width: 32)
      }
      .buttonStyle(ContentModalSplitPartStyle(role: button.role, horizontalPadding: 0, held: showingMore))
      .frame(width: 32)
      .overlay(alignment: .leading) {
        // White on the main button's fill; the label's colour, faint, on a quiet one (Set Up's Open ⌄), where white vanishes.
        Rectangle().fill(button.role == .mainAction ? Color.white.opacity(0.45) : Color.primary.opacity(0.16))
          .frame(width: 1).padding(.vertical, 8).allowsHitTesting(false)
      }
      // Dew's list, not AppKit's menu: with Dew in the background, `dew ui click` here is refused, not listed.
      .opensMenu()
      .dewMenuList(isPresented: Binding(get: { showingMore }, set: { shown in
        if !shown, showingMore { moreClosedAt = Date() }
        showingMore = shown
      }), items: button.more, id: "\(id).list", label: button.moreLabel,
                   hiddenFromAgents: button.morePersonOnly != nil, wholeRows: button.moreWholeRows)
      .accessibilityLabel(button.moreLabel)
      .accessibilityIdentifier("\(id).more")
      .e2eFrame("\(id).more")
    }
    .fixedSize(horizontal: false, vertical: true)
    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    .frame(minWidth: minWidth, maxWidth: .infinity)
    .e2eFrame("\(id).split")
  }

  /// The arrow: opens its list, or closes it when it's open (a click outside closes it too).
  private func openMore() {
    if showingMore {
      showingMore = false
      return
    }
    // The press on the arrow closed the open list (a click outside it, `DewPopover`): it stays closed.
    if let moreClosedAt, Date().timeIntervalSince(moreClosedAt) < 0.3 { return }
    if let refusal = button.morePersonOnly, AgentInput.refuse(refusal) { return }
    DewToolTipCenter.shared.dismissAll()
    showingMore = true
  }
}

/// One part of `ContentModalActionButton`'s split button: the role's fill and type (`ActionButtonStyle`) as a plain
/// rectangle (the pair is rounded as one), darker while the pointer is over it and darker still while pressed, in both
/// appearances; no press scale, which would pull the parts apart. The quiet role draws as the agents' way out
/// (`AgentDialogDecline`): its words in the label's colour on a light fill, never looking switched off.
private struct ContentModalSplitPartStyle: ButtonStyle {
  let role: ActionButtonStyle.Role
  let horizontalPadding: CGFloat
  /// Drawn pressed (the arrow while its list is open).
  var held = false

  func makeBody(configuration: Configuration) -> some View {
    ContentModalSplitPart(configuration: configuration, role: role, horizontalPadding: horizontalPadding, held: held)
      .dewButtonPointer()
  }
}

private struct ContentModalSplitPart: View {
  @Environment(Palette.self) private var palette
  @Environment(\.colorScheme) private var colorScheme
  let configuration: ButtonStyleConfiguration
  let role: ActionButtonStyle.Role
  let horizontalPadding: CGFloat
  let held: Bool
  @State private var hovered = false

  var body: some View {
    let colors = ActionButtonStyle.colors(for: role, background: palette.background, accent: palette.accent)
    let quiet = role == .cancelAction
    let pressed = configuration.isPressed || held
    let quietFill = Color.primary.opacity((colorScheme == .dark ? 0.11 : 0.07) + (pressed ? 0.08 : hovered ? 0.04 : 0))
    let fill = quiet ? quietFill : pressed ? colors.background.darken(by: 14, invertInDarkMode: false)
      : hovered ? colors.background.darken(by: 7, invertInDarkMode: false) : colors.background
    configuration.label
      .font(.system(size: 13, weight: .semibold))
      .foregroundStyle(quiet ? Color.primary : hovered ? colors.hoveredForeground : colors.foreground)
      .padding(.horizontal, horizontalPadding)
      .padding(.vertical, 12)
      .frame(maxHeight: .infinity)
      .background(Rectangle().fill(fill))
      .contentShape(Rectangle())
      // Pointer action: none — the hover look
      .onHover { hovered = $0 }
      .animationWrapper(.interactiveSpring(), value: hovered)
  }
}

/// Dew's tooltip above a card's control, when it has one, which VoiceOver hears as its hint unless it has its own.
private struct ContentModalToolTip: ViewModifier {
  let text: String?
  var hint: String?

  func body(content: Content) -> some View {
    if let hint {
      content.dewToolTip(text.map { [DewToolTip($0)] } ?? [], side: .above).accessibilityHint(Text(verbatim: hint))
    } else if let text {
      content.dewToolTip(text, side: .above)
    } else {
      content
    }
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

/// A button's shortcut as plain glyphs ("⌘↩", "esc") beside its title, in the label's own colour a step quieter: no key
/// cap and no border on a button. Key caps stay for hints outside buttons.
struct ButtonShortcutText: View {
  let tokens: [String]

  var body: some View {
    HStack(spacing: 2) {
      ForEach(Array(tokens.enumerated()), id: \.offset) { _, token in
        let symbol = KeyGlyph.symbol(for: token)
        if KeyGlyph.words.contains(symbol) || symbol.count == 1 {
          let shown = symbol.count == 1 ? symbol.uppercased() : symbol
          Text(verbatim: shown).font(.system(size: 12, weight: .medium)).centeredOnLetters(shown, size: 12, weight: .medium)
        } else {
          Image(systemName: symbol).font(.system(size: 11, weight: .medium))
        }
      }
    }
    .foregroundStyle(.secondary)
    .lineLimit(1)
    .fixedSize()
    .accessibilityHidden(true)
  }
}

extension View {
  /// Centres this text on its letters rather than on its line: a line's box is centred about on its capitals, so words
  /// of small letters only ("posthog.com", "esc") sat higher than a ⌄ or a ⌘ beside them. A line through a button's
  /// middle now runs through the middle of each part. `text` is what it shows; `size` and `weight` its font's.
  func centeredOnLetters(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular) -> some View {
    let font = NSFont.systemFont(ofSize: size, weight: weight)
    // The box's middle and the letters', each above the baseline (`descender` is negative).
    let boxMiddle = (font.ascender + font.descender) / 2
    let tall = text.contains { $0.isUppercase || $0.isNumber }
    let lettersMiddle = (tall ? font.capHeight : font.xHeight) / 2
    let shift = boxMiddle - lettersMiddle
    return alignmentGuide(VerticalAlignment.center) { $0[VerticalAlignment.center] + shift }
  }
}
