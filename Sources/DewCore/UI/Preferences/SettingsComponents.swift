import AppKit
import SwiftUI

/// The Settings window's one visual system (settings redesign, 2026-10-30, modelled on Arc's, Dia's
/// and Aside's): every tab is a scrolling column of named groups; a group is a small grey label over a rounded card;
/// a card's rows are a title, an optional one-line grey subtitle and one control on the right edge, split by hairlines.
public enum SettingsMetrics {
  /// The scrolling area under the tab bar is the same height on every tab, so switching tabs never resizes the sheet.
  public static let pageHeight: CGFloat = 470
  /// A row that belongs to the one above it (Settings › AI's Ask by voice under Ask Dew, translation under Reword).
  public static let nestedIndent: CGFloat = 20
  /// From a card to the next group's label (24 pt, so a label belongs to the card under it).
  public static let groupSpacing: CGFloat = 24
  /// From a group's label to its card.
  public static let labelSpacing: CGFloat = 8
  /// A one-line row is 40 pt, a row with a subtitle about 54 pt.
  public static let rowMinHeight: CGFloat = 40
  public static let rowHorizontalPadding: CGFloat = 14
  public static let rowVerticalPadding: CGFloat = 10
  public static let cardRadius: CGFloat = 10
  /// The Settings and Website settings sheets' own corners: the 18 pt continuous corner of the app's other sheets
  /// (dialogs, sign-in, Archived workspaces, the applet picker).
  public static let sheetRadius: CGFloat = 18
  /// One width for every menu on the right edge, so their left edges line up down a tab.
  public static let pickerWidth: CGFloat = 180
  public static let titleFont = Font.system(size: 13)
  public static let subtitleFont = Font.system(size: 11)
  public static let groupLabelFont = Font.system(size: 12, weight: .semibold)
  /// Subtitles and labels: a little brighter than `.secondary`, so they read on the dark glass.
  public static let secondaryText = Color.primary.opacity(0.62)
  /// A problem Dew is fixing, nothing lost (a default's extension that didn't install): Dew's orange, not the alert red.
  public static let warningText = Color.brandOrange
}

/// A tab's content: the groups in a column that scrolls inside the fixed page height, with a soft fade at the bottom.
public struct SettingsPage<Content: View>: View {
  private let id: String?
  private let content: Content

  /// `id` tags the scroll view for E2E (`preferences.<id>.list`).
  public init(id: String? = nil, @ViewBuilder content: () -> Content) {
    self.id = id
    self.content = content()
  }

  @Environment(\.settingsPageFullLength) private var fullLength

  public var body: some View {
    let column = VStack(alignment: .leading, spacing: SettingsMetrics.groupSpacing) {
      content
    }
    .padding(.top, 4)
    .padding(.bottom, 24)
    .frame(maxWidth: .infinity, alignment: .leading)
    if fullLength {
      column.fixedSize(horizontal: false, vertical: true)
    } else {
      ScrollViewReader { proxy in
        ScrollView(.vertical, showsIndicators: false) { column.environment(\.settingsScrollProxy, proxy) }
          .settingsBottomFade()
          .e2eFrame(id.map { "preferences.\($0).list" } ?? "preferences.page")
          .frame(height: SettingsMetrics.pageHeight)
      }
    }
  }
}

extension EnvironmentValues {
  /// A page's whole column, as tall as its content, with no scroll view (off-screen renders of what's below the fold).
  @Entry public var settingsPageFullLength = false
  /// The page's scroller, for a `SettingsScrollMark` in it.
  @Entry public var settingsScrollProxy: ScrollViewProxy? = nil
}

/// A zero-height mark a page opens scrolled to (at the top) when `active`, from its own appearing, then `done`. It goes
/// outside any `SettingsGroup`'s rows, which are identified by position: an id among them isn't found.
public struct SettingsScrollMark: View {
  private let active: Bool
  private let done: () -> Void
  @Environment(\.settingsScrollProxy) private var proxy

  public init(active: Bool, done: @escaping () -> Void) {
    self.active = active
    self.done = done
  }

  public var body: some View {
    Color.clear.frame(height: 0).id("settings.scrollMark")
      .onAppear {
        guard active, let proxy else { return }
        proxy.scrollTo("settings.scrollMark", anchor: .top)
        done()
      }
  }
}

/// A named group: the label, then its rows in one rounded card with hairlines between them. `footer` is a grey note
/// under the card. Rows that aren't `SettingsRow`s (a list, a picker of tiles) sit in the card as they are.
public struct SettingsGroup<Content: View>: View {
  private let title: String?
  private let footer: String?
  private let content: Content

  public init(_ title: String? = nil, footer: String? = nil, @ViewBuilder content: () -> Content) {
    self.title = title
    self.footer = footer
    self.content = content()
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: SettingsMetrics.labelSpacing) {
      if let title {
        // On the rows' text edge, not the card's.
        Text(title)
          .font(SettingsMetrics.groupLabelFont)
          .foregroundColor(SettingsMetrics.secondaryText)
          .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
          .accessibilityAddTraits(.isHeader)
      }
      Group(subviews: content) { rows in
        if !rows.isEmpty {
          VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
              if index > 0 { SettingsHairline() }
              row
            }
          }
          .settingsCard()
        }
      }
      if let footer {
        Text(footer)
          .font(SettingsMetrics.subtitleFont)
          .foregroundColor(SettingsMetrics.secondaryText)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
      }
    }
  }
}

/// One row: title and optional one-line subtitle on the left, `control` on the right edge.
public struct SettingsRow<Control: View>: View {
  private let title: String
  private let subtitle: String?
  private let warning: Bool
  private let control: Control

  public init(_ title: String, subtitle: String? = nil, warning: Bool = false, @ViewBuilder control: () -> Control) {
    self.title = title
    self.subtitle = subtitle
    self.warning = warning
    self.control = control()
  }

  public var body: some View {
    HStack(alignment: .center, spacing: 12) {
      SettingsRowText(title: title, subtitle: subtitle, warning: warning)
      Spacer(minLength: 8)
      control
    }
    .settingsRowPadding()
    .settingsSearchAnchor(title: title)
  }
}

extension SettingsRow where Control == EmptyView {
  /// A row with nothing on the right (a status line).
  public init(_ title: String, subtitle: String? = nil) {
    self.init(title, subtitle: subtitle) { EmptyView() }
  }
}

/// A row's title over its grey subtitle. `warning`: the subtitle is a problem Dew is fixing (orange, with ⚠︎; a default's
/// extension that didn't install, `SettingsDefaultPicker`).
public struct SettingsRowText: View {
  let title: String
  let subtitle: String?
  let warning: Bool

  public init(title: String, subtitle: String? = nil, warning: Bool = false) {
    self.title = title
    self.subtitle = subtitle
    self.warning = warning
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(title)
        .font(SettingsMetrics.titleFont)
        .foregroundColor(.primary)
      if let subtitle, !subtitle.isEmpty {
        if warning {
          (Text(Image(systemName: "exclamationmark.triangle.fill")) + Text(" ") + Text(subtitle))
            .font(SettingsMetrics.subtitleFont)
            .foregroundColor(SettingsMetrics.warningText)
            .fixedSize(horizontal: false, vertical: true)
        } else {
          Text(subtitle)
            .font(SettingsMetrics.subtitleFont)
            .foregroundColor(SettingsMetrics.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
  }
}

/// The line between two rows of a card, from the rows' text edge to the card's right edge.
public struct SettingsHairline: View {
  public init() {}
  public var body: some View {
    Rectangle()
      .fill(Color.primary.opacity(0.07))
      .frame(height: 1)
      .padding(.leading, SettingsMetrics.rowHorizontalPadding)
  }
}

extension View {
  /// A page's content fades to clear over its last 24 pt (a colour drawn over it showed as a dark strip on the glass).
  public func settingsBottomFade() -> some View {
    mask(VStack(spacing: 0) {
      Color.black
      LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 24)
    })
  }

  /// Rows that can't be used right now (Dew isn't the default browser, you're signed out): title, subtitle and
  /// control fade together and stop taking clicks.
  public func settingsUnavailable(_ unavailable: Bool) -> some View {
    disabled(unavailable).opacity(unavailable ? 0.45 : 1)
  }

  /// A group's rounded card (also for lists built by hand, like Settings › Shortcuts).
  ///
  /// The outline takes no clicks. As a hit-test shape, the stroked ring also caught points exactly on the card's
  /// horizontal centre line, across its whole width, so a click there never reached the row under it. That's where
  /// a one-row card's button sits when the button is centred on a whole point: Account's "Log out" lost E2E clicks
  /// at its exact middle (y 563 in a 533–593 card), while 562 and 564 worked.
  public func settingsCard() -> some View {
    background(Color.primary.opacity(0.045))
      .overlay(RoundedRectangle(cornerRadius: SettingsMetrics.cardRadius, style: .continuous).strokeBorder(Color.primary.opacity(0.08))
        .allowsHitTesting(false))
      .clipShape(RoundedRectangle(cornerRadius: SettingsMetrics.cardRadius, style: .continuous))
  }

  /// A row's insets inside its card (also for rows built by hand: lists, tiles).
  public func settingsRowPadding() -> some View {
    padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
      .padding(.vertical, SettingsMetrics.rowVerticalPadding)
      .frame(maxWidth: .infinity, minHeight: SettingsMetrics.rowMinHeight, alignment: .leading)
  }
}

/// A switch row. `id` names it for E2E (`preferences.toggle.<id>`; the title when nil). `disabled` greys the switch and
/// shows `disabledValue`; `note` is a small grey label after the title (why it's disabled). `button`: a `SettingsButton`
/// before the switch, 12 pt from it (Auto mode's Configure, which opens its sheet).
public struct SettingsToggle: View {
  /// A button before the switch: its title, its E2E id (`preferences.button.<id>`) and what it does.
  public struct SideButton {
    let title: String
    let id: String
    let action: () -> Void

    public init(_ title: String, id: String, action: @escaping () -> Void) {
      self.title = title
      self.id = id
      self.action = action
    }
  }

  private let title: String
  private let subtitle: String?
  private let id: String?
  private let disabled: Bool
  private let disabledValue: Bool
  private let note: String?
  /// The switch's whole accessibility and E2E id, in place of `preferences.toggle.<id>` (a switch outside Settings:
  /// Dew Agent's site card).
  private let testID: String?
  private let button: SideButton?
  @Binding private var isOn: Bool

  public init(_ title: String, subtitle: String? = nil, id: String? = nil, disabled: Bool = false, disabledValue: Bool = false,
              note: String? = nil, testID: String? = nil, button: SideButton? = nil, isOn: Binding<Bool>) {
    self.title = title
    self.button = button
    self.subtitle = subtitle
    self.id = id
    self.testID = testID
    self.disabled = disabled
    self.disabledValue = disabledValue
    self.note = note
    _isOn = isOn
  }

  public var body: some View {
    SettingsRow(title, subtitle: note.map { [subtitle, $0].compactMap { $0 }.joined(separator: " ") } ?? subtitle) {
      if let button { SettingsButton(button.title, id: button.id, action: button.action) }
      SettingsSwitch(title, testID: testID ?? "preferences.toggle.\(id ?? title)", disabled: disabled,
                     isOn: Binding(get: { disabled ? disabledValue : isOn }, set: { isOn = $0 }))
    }
  }
}

/// `SettingsToggle`'s switch on its own (design rule K21): small, in the accent, grey while disabled; `label` is what
/// VoiceOver reads, `testID` its accessibility and E2E id. For a switch in another row (the screen share picker's
/// sound row).
public struct SettingsSwitch: View {
  @Environment(Palette.self) private var palette: Palette?
  @Environment(\.isEnabled) private var isEnabled
  private let label: String
  private let testID: String?
  private let disabled: Bool
  @Binding private var isOn: Bool

  public init(_ label: String, testID: String? = nil, disabled: Bool = false, isOn: Binding<Bool>) {
    self.label = label
    self.testID = testID
    self.disabled = disabled
    _isOn = isOn
  }

  public var body: some View {
    Toggle(isOn: $isOn) {}
      .toggleStyle(.switch)
      .controlSize(.small)
      .tint(disabled || !isEnabled ? .secondary : CommandTheme(palette).accent)
      .disabled(disabled)
      .labelsHidden()
      .accessibilityLabel(label)
      .modifier(SettingsSwitchID(id: testID))
  }
}

/// `SettingsSwitch`'s id, only where it has one.
private struct SettingsSwitchID: ViewModifier {
  let id: String?
  func body(content: Content) -> some View {
    if let id { content.accessibilityIdentifier(id).e2eFrame(id) } else { content }
  }
}

/// A menu row: the picker sits on the right edge at the one shared width. Its choices are data (`DewChoice`), so `dew ui`
/// can list and pick them with Dew in the background; its menu is built only as it opens (`DewPopUpPicker`).
public struct SettingsPicker<Selection: Hashable>: View {
  private let title: String
  private let subtitle: String?
  private let id: String?
  private let width: CGFloat
  private let warning: Bool
  @Binding private var selection: Selection
  private let choices: [DewChoice<Selection>]

  public init(_ title: String, subtitle: String? = nil, warning: Bool = false, id: String? = nil,
              width: CGFloat = SettingsMetrics.pickerWidth, selection: Binding<Selection>, choices: [DewChoice<Selection>]) {
    self.title = title
    self.subtitle = subtitle
    self.warning = warning
    self.id = id
    self.width = width
    _selection = selection
    self.choices = choices
  }

  public var body: some View {
    SettingsRow(title, subtitle: subtitle, warning: warning) {
      // Right-aligned in its slot, so every control in a card ends on the same edge.
      // Neutral, like a system menu: the accent is kept for switches, the selected tab and one primary button.
      DewPopUpPicker(title, selection: $selection, choices: choices)
        .fixedSize()
        .e2eFrame("preferences.picker.\(id ?? title)")
        .frame(width: width, alignment: .trailing)
        .accessibilityLabel(title)
        .accessibilityIdentifier("preferences.picker.\(id ?? title)")
    }
  }
}

/// A sub-page's way back to its tab (Websites › Data, Advanced › Agent access): a chevron and the tab's name.
public struct SettingsBackLink: View {
  private let title: String
  private let id: String
  private let action: () -> Void

  public init(_ title: String, id: String, action: @escaping () -> Void) {
    self.title = title
    self.id = id
    self.action = action
  }

  public var body: some View {
    Button(action: action) {
      HStack(spacing: 4) {
        Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
        Text(title).font(SettingsMetrics.titleFont)
      }
      .foregroundColor(.secondary)
      .contentShape(Rectangle())
    }
    .buttonStyle(.dewPlain)
    .padding(.leading, SettingsMetrics.rowHorizontalPadding)
    .accessibilityIdentifier(id)
    .e2eFrame(id)
  }
}

/// A row that leads somewhere (another tab, a sub-page, a sheet): the title, the subtitle and a chevron, all clickable.
public struct SettingsLinkRow: View {
  private let title: String
  private let subtitle: String?
  private let value: String?
  private let id: String?
  private let action: () -> Void
  @State private var hovered = false

  public init(_ title: String, subtitle: String? = nil, value: String? = nil, id: String? = nil, action: @escaping () -> Void) {
    self.title = title
    self.subtitle = subtitle
    self.value = value
    self.id = id
    self.action = action
  }

  public var body: some View {
    Button(action: action) {
      HStack(alignment: .center, spacing: 8) {
        SettingsRowText(title: title, subtitle: subtitle)
        Spacer(minLength: 8)
        if let value {
          Text(value).font(SettingsMetrics.titleFont).foregroundColor(.secondary)
        }
        Image(systemName: "chevron.right")
          .font(.system(size: 11, weight: .semibold))
          .foregroundColor(.secondary)
      }
      .settingsRowPadding()
      .background(Color.primary.opacity(hovered ? 0.04 : 0))
      .contentShape(Rectangle())
    }
    .buttonStyle(.dewPlain)
    .cmdHover { hovered = $0 }
    .accessibilityIdentifier("preferences.link.\(id ?? title)")
    .e2eFrame("preferences.link.\(id ?? title)")
    .settingsSearchAnchor(title: title)
  }
}

/// A small bordered button for a row's right edge (Set as default, Sync now, Restore…).
public struct SettingsButton: View {
  @Environment(Palette.self) private var palette: Palette?
  private let title: String
  private let prominent: Bool
  private let id: String?
  private let action: () -> Void

  public init(_ title: String, prominent: Bool = false, id: String? = nil, action: @escaping () -> Void) {
    self.title = title
    self.prominent = prominent
    self.id = id
    self.action = action
  }

  public var body: some View {
    Button(action: action) { Text(title).font(SettingsMetrics.titleFont).padding(.horizontal, 4) }
      .buttonStyle(.simple(prominent ? CommandTheme(palette).accent : .secondary, slim: true))
      .fixedSize()
      .accessibilityIdentifier(id.map { "preferences.button.\($0)" } ?? "preferences.button.\(title)")
      .e2eFrame(id.map { "preferences.button.\($0)" } ?? "preferences.button.\(title)")
  }
}
