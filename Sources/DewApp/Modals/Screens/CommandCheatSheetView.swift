import AppKit
import DewCore
import SwiftUI

/// Right-panel "Shortcuts cheat sheet" (side view `C`): Expert Mode / Split Screen toggles, search,
/// then every command with a shortcut per category (Key Actions first), keycaps in a fixed column.
struct CommandCheatSheetView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let env: CommandEnvironment
  /// A kept cheat sheet's choices (`KeptCheatSheet`); nil: its own, new with the view.
  var kept: CheatSheetModel?
  @State private var own = CheatSheetModel()
  private var model: CheatSheetModel { kept ?? own }

  private var keycapWidth: CGFloat { model.includeSplitScreen ? 110 : 92 }

  struct Entry: Identifiable, Equatable {
    var id: String
    var title: String
    var keycaps: [String]
  }

  struct SectionData: Identifiable, Equatable {
    var id: String { title }
    var title: String
    var entries: [Entry]
  }

  static func computeSections(env: CommandEnvironment, includeSplitScreen: Bool, searchText: String) -> [SectionData] {
    let expert = env.settings.settings.expertMode
    let terms = searchText.lowercased().split(separator: " ", omittingEmptySubsequences: true)
    let commands = env.paletteCommands().filter { command in
      let haystack = (command.row.title.lowercased() + " " + (command.row.keywords ?? "")).split(separator: " ", omittingEmptySubsequences: true)
      guard let last = terms.last else { return true }
      return terms.dropLast().allSatisfy { haystack.contains($0) } && haystack.contains { $0.hasPrefix(last) }
    }.filter { command in
      let keys = command.shortcutStrings
      guard !keys.isEmpty else { return false }
      guard expert || (!keys.contains("option") && !keys.contains("control")) || keys == ["option", "o"] else { return false }
      // The side page's own commands only with Side Page on; other ⇧ shortcuts (⇧⌘W, ⇧⌘T, ⇧W) always.
      return includeSplitScreen || !command.row.shiftOption
    }
    let sections = CommandCategory.sections(commands, by: \.row.category).map { category, commands in
      (category, commands.map { Entry(id: $0.id.rawValue, title: $0.row.title, keycaps: $0.shortcutStrings) })
    }
    let byCategory = Dictionary(uniqueKeysWithValues: sections)
    let keyActions: [Entry] = [
      Entry(id: "showAllCommands", title: "Search all Dew Commands", keycaps: env.shortcuts.keycaps(for: .lazySearchCommands)),
      byCategory[.lazySearch]?.first { $0.title.contains("Lazy") },
      byCategory[.navigation]?.first { $0.title.contains("Undo") },
      byCategory[.help]?.first { $0.title.contains("cheat") },
    ].compactMap { $0 }
    return [SectionData(title: "Key Actions", entries: keyActions)]
      + sections.filter { $0.0 != .help }.map { SectionData(title: $0.0.sectionTitle, entries: $0.1) }
  }

  private var sections: [SectionData] {
    _ = env.shortcuts.revision
    // A kept sheet checks its rows at each showing (`CheatSheetModel.shown(env:)`) and bumps `refreshEpoch` only when
    // the rows actually changed, avoiding a full SwiftUI rebuild on every repeat open.
    _ = kept?.refreshEpoch
    let shown = Self.computeSections(env: env, includeSplitScreen: model.includeSplitScreen, searchText: model.searchText)
    // What a kept sheet last drew, for its test (`right-panel-open`) and next showing's diff check.
    if let kept {
      kept.recordDrawn(shown)
    }
    return shown
  }

  var body: some View {
    @Bindable var model = model
    VStack(alignment: .center, spacing: 0) {
      HStack(spacing: 5) {
        CheatSheetToggle(title: "Expert Mode", tint: theme.accent,
                         isOn: Binding(get: { env.settings.settings.expertMode }, set: { env.settings.settings.expertMode = $0 }))
          .uiAnchor("settings.expert-mode")
        CheatSheetToggle(title: "Side Page", tint: .accentSide, isOn: $model.includeSplitScreen)
      }
      .padding(.bottom, 10)

      HStack {
        Image(systemName: "magnifyingglass").foregroundColor(.primary)
        TextField("Search Commands…", text: $model.searchText)
          .textFieldStyle(.plain)
          .font(.system(size: 13))
          .onExitCommand { NSApp.keyWindow?.makeFirstResponder(NSApp.keyWindow) }
      }
      .padding(5)
      .padding(.leading, 3)
      .padding(.vertical, 3)
      .background(theme.background.highlighted(.low))
      .smoothCornerRadius(7)

      ScrollView(.vertical, showsIndicators: false) {
        // On the side panel's glass from macOS 26 the titles have no background, so they scroll with the rows there.
        LazyVStack(alignment: .leading, spacing: 2, pinnedViews: LiquidGlass.isAvailable ? [] : .sectionHeaders) {
          if model.includeSplitScreen {
            Section {
              row(title: "Side Page Action") {
                HStack(spacing: 0) {
                  KeycapView(token: "shift", poppedOut: true, size: 20, style: .secondary, filled: true)
                  Text(" + key").foregroundColor(.secondary)
                }
              }
            } header: { header("Side Page Shortcuts") }
          }
          ForEach(sections, id: \.title) { section in
            if !section.entries.isEmpty {
              Section {
                ForEach(section.entries) { entry in
                  row(title: entry.title) {
                    HStack(spacing: 0) {
                      ForEach(Array(ShortcutModifiers.menuOrdered(entry.keycaps).enumerated()), id: \.offset) { _, key in
                        KeycapView(token: key, poppedOut: true, size: 20, style: key == "shift" ? .secondary : .plain, filled: true)
                      }
                    }
                  }
                }
              } header: { header(section.title) }
            }
          }
        }
        .padding(.bottom, 20)
      }
      .modifier(ScrollsToTopOnReset(model: kept))
      .softTopScrollEdge()
      .padding(.leading, 10)
    }
    // On the side panel's glass from macOS 26: no background of its own.
    .background { if !LiquidGlass.isAvailable { theme.background } }
    .padding(.horizontal, 10)
    .padding(.top, 5)
  }

  private func header(_ title: String) -> some View {
    Text(title)
      .foregroundColor(.primary)
      .fontWeight(.medium)
      .padding(.top, 16)
      .padding(.bottom, 4)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background { if !LiquidGlass.isAvailable { theme.background } }
  }

  private func row<Keys: View>(title: String, @ViewBuilder keys: () -> Keys) -> some View {
    HStack {
      Text(title).foregroundColor(.secondary).layoutPriority(2)
      RoundedRectangle(cornerRadius: 1, style: .continuous)
        .fill(Color.secondary)
        .opacity(0.1)
        .frame(height: 1)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 5)
      // A fixed column, but never narrower than the keycaps: it sits against the scroll view's trailing edge,
      // which cut the end of wider rows (`shift option space` is 126 pt in the 110 pt column).
      keys()
        .fixedSize()
        .frame(minWidth: keycapWidth, alignment: .leading)
        .layoutPriority(2)
    }
  }
}

/// The cheat sheet's own choices: the search and the Side Page switch. A model rather than `@State`, so a kept cheat sheet
/// (`KeptCheatSheet`) can be put back to how a new one starts.
@MainActor
@Observable
final class CheatSheetModel {
  var includeSplitScreen = false
  var searchText = ""
  /// Counts resets: a kept sheet's list goes back to its top on each (`ScrollsToTopOnReset`).
  private(set) var resets = 0
  /// Counts showings (not observed: `shown(env:)` bumps `refreshEpoch` only when the rows actually changed).
  @ObservationIgnored private(set) var showings = 0
  /// Observed trigger bumped by `shown(env:)` only when the computed rows differ from what was last drawn.
  private(set) var refreshEpoch = 0
  /// The sections the sheet last drew, compared on reopen to avoid rebuilding unchanged rows.
  @ObservationIgnored private var lastDrawnSections: [CommandCheatSheetView.SectionData]?
  /// The keycaps of each command the sheet last drew (by command id), for tests.
  @ObservationIgnored var drawnKeycaps: [String: [String]] = [:]

  /// Back to how a new cheat sheet starts: no search, Side Page off, the list at its top. Only what differs is written,
  /// so the rows are drawn again only if the search or the switch had changed them (as a new sheet would).
  func reset() {
    if includeSplitScreen { includeSplitScreen = false }
    if !searchText.isEmpty { searchText = "" }
    resets += 1
  }

  func recordDrawn(_ sections: [CommandCheatSheetView.SectionData]) {
    lastDrawnSections = sections
    drawnKeycaps = Self.keycaps(from: sections)
  }

  /// The sheet shows again (put into a side card): recompute rows cheaply and invalidate SwiftUI only if anything changed.
  /// `lastDrawnSections` and `drawnKeycaps` are written solely by `recordDrawn(_:)` when SwiftUI's `body` actually renders.
  func shown(env: CommandEnvironment) {
    showings += 1
    guard let lastDrawn = lastDrawnSections else { return }
    let fresh = CommandCheatSheetView.computeSections(env: env, includeSplitScreen: includeSplitScreen, searchText: searchText)
    if fresh != lastDrawn {
      refreshEpoch += 1
    }
  }

  private static func keycaps(from sections: [CommandCheatSheetView.SectionData]) -> [String: [String]] {
    Dictionary(sections.flatMap(\.entries).map { ($0.id, $0.keycaps) }, uniquingKeysWith: { first, _ in first })
  }
}

/// A kept cheat sheet's list scrolled back to its top at each reset (a new sheet starts there). Nothing for a sheet that
/// isn't kept.
private struct ScrollsToTopOnReset: ViewModifier {
  let model: CheatSheetModel?
  @State private var position = ScrollPosition(edge: .top)

  func body(content: Content) -> some View {
    if let model {
      content
        .scrollPosition($position)
        .onChange(of: model.resets) { _, _ in position.scrollTo(edge: .top) }
    } else {
      content
    }
  }
}

/// Old `ToggleView(title:, scaleAnchorOverride: .center)`: small switch, medium title on its right.
private struct CheatSheetToggle: View {
  let title: String
  let tint: Color
  @Binding var isOn: Bool
  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Toggle(title, isOn: $isOn)
        .labelsHidden()
        .toggleStyle(.switch)
        .tint(tint)
        .scaleEffect(0.8, anchor: .center)
      Text(title).foregroundColor(.primary).fontWeight(.medium)
      Spacer()
    }
  }
}
