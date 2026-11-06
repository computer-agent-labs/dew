import AppKit
import DewCore
import SwiftUI

/// Right-panel "Shortcuts cheat sheet" (side view `C`): Expert Mode / Split Screen toggles, search,
/// then every command with a shortcut per category (Key Actions first), keycaps in a fixed column.
struct CommandCheatSheetView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let env: CommandEnvironment
  @State private var includeSplitScreen = false
  @State private var searchText = ""

  private var keycapWidth: CGFloat { includeSplitScreen ? 110 : 92 }

  private struct Entry: Identifiable {
    var id: String
    var title: String
    var keycaps: [String]
  }

  private var sections: [(title: String, entries: [Entry])] {
    _ = env.shortcuts.revision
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
      return includeSplitScreen || !keys.contains("shift")
    }
    var byCategory: [CommandCategory: [Entry]] = [:]
    for command in commands {
      byCategory[command.row.category, default: []].append(Entry(id: command.id.rawValue, title: command.row.title, keycaps: command.shortcutStrings))
    }
    let keyActions: [Entry] = [
      Entry(id: "showAllCommands", title: "Search all Dew Commands", keycaps: env.shortcuts.keycaps(for: .lazySearchCommands)),
      byCategory[.lazySearch]?.first { $0.title.contains("Lazy") },
      byCategory[.navigation]?.first { $0.title.contains("Undo") },
      byCategory[.help]?.first { $0.title.contains("cheat") },
    ].compactMap { $0 }
    return [("Key Actions", keyActions)] + CommandCategory.allCases.compactMap { category in
      guard category != .help, let entries = byCategory[category] else { return nil }
      return (category.sectionTitle, entries)
    }
  }

  var body: some View {
    VStack(alignment: .center, spacing: 0) {
      HStack(spacing: 5) {
        CheatSheetToggle(title: "Expert Mode", tint: theme.accent,
                         isOn: Binding(get: { env.settings.settings.expertMode }, set: { env.settings.settings.expertMode = $0 }))
        CheatSheetToggle(title: "Split Screen", tint: .accentSide, isOn: $includeSplitScreen)
      }
      .padding(.bottom, 10)

      HStack {
        Image(systemName: "magnifyingglass").foregroundColor(.primary)
        TextField("Search Commands…", text: $searchText)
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
          if includeSplitScreen {
            Section {
              row(title: "Split Screen Action") {
                HStack(spacing: 0) {
                  KeycapView(token: "shift", poppedOut: true, size: 20, style: .secondary, filled: true)
                  Text(" + key").foregroundColor(.secondary)
                }
              }
            } header: { header("Split Screen Shortcuts") }
          }
          ForEach(sections, id: \.title) { section in
            if !section.entries.isEmpty {
              Section {
                ForEach(section.entries) { entry in
                  row(title: entry.title) {
                    HStack(spacing: 0) {
                      ForEach(Array(entry.keycaps.enumerated()), id: \.offset) { _, key in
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
