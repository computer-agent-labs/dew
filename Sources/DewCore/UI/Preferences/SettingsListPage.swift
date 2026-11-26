import SwiftUI

/// A page of things to find, pick and remove (Websites › Data, Advanced › Agent access): a grey intro line, a search
/// field with a menu beside it, the list in one card that fills the page and scrolls inside, and one action pinned at
/// the bottom right, which works on what's picked or, with nothing picked, on all of it.
struct SettingsListPage<Menu: View, Rows: View>: View {
  enum ListState {
    case loading
    /// Nothing to list: why, centred where the list would be.
    case empty(String)
    case rows
  }

  let intro: String
  let searchPlaceholder: String
  @Binding var searchText: String
  let state: ListState
  let actionTitle: String
  let actionID: String
  let action: () -> Void
  var showsActionWhenEmpty = false
  var actionDisabled = false
  @ViewBuilder let menu: () -> Menu
  /// The rows, with `SettingsHairline`s between them.
  @ViewBuilder let rows: () -> Rows

  @Environment(\.settingsInSheet) private var inSheet

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      // In a sheet, the intro is the sheet's subtitle, on the title's edge.
      if !inSheet {
        Text(intro)
          .font(SettingsMetrics.subtitleFont)
          .foregroundColor(SettingsMetrics.secondaryText)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.vertical, 6)
          .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
      }

      if inSheet {
        sheetList
      } else {
      VStack(spacing: 10) {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
          PrefSearchField(placeholder: searchPlaceholder, text: $searchText)
          menu()
        }
        switch state {
        case .empty(let text):
          // In the same card the rows sit in.
          Text(text)
            .font(SettingsMetrics.titleFont)
            .foregroundColor(SettingsMetrics.secondaryText)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .settingsCard()
        case .rows:
          ScrollView {
            LazyVStack(spacing: 0) { rows() }
              .padding(1)
          }
          .settingsCard()
        case .loading:
          LoadingEllipsisText(text: "loading")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
      }

      // Neutral, like "Log out" and "Reset".
      // Nothing to act on: no button, the card taking its room.
      if !isEmpty || showsActionWhenEmpty {
        SettingsButton(actionTitle, id: actionID, action: action)
          .disabled(actionDisabled)
          .frame(maxWidth: .infinity, alignment: .trailing)
          // In a sheet: 12 pt under the card, and the sheet's own 20 pt below.
          .padding(.top, inSheet ? 7 : 0)
          .padding(.bottom, inSheet ? 0 : 10)
          .animationWrapper(.interactiveSpring(), value: actionTitle)
      }
    }
  }
}

extension SettingsListPage {
  /// In a sheet: one card, the search field and menu as its top row over a hairline, the list (or why there's
  /// nothing) under them, as Site Search's built-in list.
  private var sheetList: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        PrefSearchField(placeholder: searchPlaceholder, text: $searchText, compact: true)
        menu()
      }
      .settingsRowPadding()
      SettingsHairline()
      switch state {
      case .empty(let text):
        Text(text)
          .font(SettingsMetrics.titleFont)
          .foregroundColor(SettingsMetrics.secondaryText)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      case .rows:
        ScrollView {
          LazyVStack(spacing: 0) { rows() }
            .padding(1)
        }
        .frame(maxHeight: .infinity)
      case .loading:
        LoadingEllipsisText(text: "loading")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .frame(maxHeight: .infinity, alignment: .top)
    .settingsCard()
  }

  private var isEmpty: Bool {
    if case .empty = state { return true }
    return false
  }
}

/// A row of a `SettingsListPage`: an icon, the title and a grey subtitle; a click picks it (a checkmark) or puts it back.
struct SettingsSelectableRow: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let icon: IconSpec
  let title: String
  let subtitle: String
  let selected: Bool
  /// Off while the page's menu is open, so the row under it doesn't light up.
  var hoverEnabled = true
  /// For E2E: `preferences.row.<id>`.
  var id: String?
  let toggle: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: toggle) {
      HStack(spacing: 0) {
        IconGlyph(icon: icon, size: 17)
          .padding(.trailing, 10)
        SettingsRowText(title: title, subtitle: subtitle)
        Spacer(minLength: 8)
        if selected { Image(systemName: "checkmark").foregroundColor(theme.accent) }
      }
      .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
      .padding(.vertical, 7)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(theme.accent.opacity(selected ? 0.12 : hovered ? 0.06 : 0))
      .contentShape(Rectangle())
    }
    .buttonStyle(.dewPlain)
    .cmdHover { hovering in
      guard hoverEnabled else { return }
      hovered = hovering
    }
    .accessibilityIdentifier("preferences.row.\(id ?? title)")
    .e2eFrame("preferences.row.\(id ?? title)")
  }
}

/// The menu beside a `SettingsListPage`'s search field (Data's profile, Agent access's agent): what's chosen and a
/// chevron; a click opens `cells` in a popover, when there's more than one thing to choose.
struct SettingsMenuButton<Cells: View>: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let title: String
  let hasChoices: Bool
  @Binding var isPresented: Bool
  /// For E2E: `preferences.menu.<id>`.
  let id: String
  @ViewBuilder let cells: () -> Cells
  @State private var hovered = false
  @Environment(\.settingsInSheet) private var inSheet

  var body: some View {
    Button {
      guard hasChoices else { return }
      isPresented.toggle()
    } label: {
      // The up-down arrows every other menu in Settings has.
      HStack(spacing: 6) {
        Text(title)
          .font(.system(size: 13))
          .foregroundColor(.primary)
        Image(systemName: "chevron.up.chevron.down")
          .font(.system(size: 9, weight: .semibold))
          .foregroundColor(.secondary)
      }
      .padding(.horizontal, 10)
      .frame(height: inSheet ? 24 : 32)
      .background(theme.accent.opacity(hovered ? 0.1 : 0))
      // The whole box takes the click, not only the words (its hover fill is clear at rest).
      .contentShape(Rectangle())
    }
    .buttonStyle(.dewPlain)
    .cmdHover { hovered = $0 }
    .dewPopover(isPresented: Binding(get: { isPresented && hasChoices }, set: { isPresented = $0 }), arrowEdge: .bottom) {
      VStack(spacing: 0) { cells() }
    }
    // In a sheet, the filled pill every other menu there has.
    .background(inSheet ? AnyShapeStyle(Color.primary.opacity(0.07)) : AnyShapeStyle(theme.background.highlighted(.low)))
    .smoothCornerRadius(inSheet ? 6 : 5)
    .accessibilityIdentifier("preferences.menu.\(id)")
    .e2eFrame("preferences.menu.\(id)")
  }
}

/// A choice in a `SettingsMenuButton`'s popover: what leads it (a profile's badge),
/// the name (primary when chosen or hovered), 200 × 32.
struct SettingsMenuCell<Leading: View>: View {
  let title: String
  let selected: Bool
  /// For E2E: `preferences.menuCell.<id>`.
  var id: String?
  let select: () -> Void
  @ViewBuilder let leading: () -> Leading
  @State private var hovering = false

  var body: some View {
    Button(action: select) {
      HStack(spacing: 5) {
        leading()
        HStack(spacing: 0) {
          Text(title)
            .foregroundColor(selected || hovering ? .primary : .secondary)
        }
        .font(.body.weight(.medium))
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(.vertical, 8)
      .padding(.horizontal, 10)
      .frame(width: 200, height: 32)
      .smoothCornerRadius(6)
      .contentShape(Rectangle())
      .cmdHover { hovering = $0 }
    }
    .buttonStyle(.dewPlain)
    .accessibilityIdentifier("preferences.menuCell.\(id ?? title)")
    .e2eFrame("preferences.menuCell.\(id ?? title)")
  }
}

extension SettingsMenuCell where Leading == EmptyView {
  init(title: String, selected: Bool, id: String? = nil, select: @escaping () -> Void) {
    self.init(title: title, selected: selected, id: id, select: select) { EmptyView() }
  }
}
