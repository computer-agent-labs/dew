import DewCore
import SwiftUI

/// "Add an applet" (design pick "App grid", 2026-09-30; opened by an applet "+" slot or the "Add applet…"
/// command): a dialog like Archived Workspaces with a search field, then the user's most-visited sites and the built-in
/// web apps by category as icon tiles in the applet-tile style. Typing filters them; a typed web address can be pinned as
/// it is. Pinned apps show a check and can't be picked again. ↑/↓ move by row, ⇥ by tile, ⏎ pins, ⎋ closes.
struct AppletPickerModalView: View {
  let env: CommandEnvironment
  @Environment(Palette.self) private var palette: Palette?
  @Environment(\.colorScheme) private var colorScheme
  private var theme: CommandTheme { CommandTheme(palette) }

  @State private var text = ""
  @State private var highlight = 0
  @State private var highlightByMouse = false
  /// Where the pointer was when the tiles last changed under it (open, typing, keyboard scrolling): a hover only counts
  /// once it has moved from there, so a resting pointer doesn't take the highlight from the first result (as the old
  /// modals' `HighlightState` blocks hover after a change).
  @State private var restingPointer: CGPoint?
  /// The user's sites, ranked when the picker opens (history can be large), so the first frame is the final one.
  @State private var visited: [AppletChoice]

  init(env: CommandEnvironment) {
    self.env = env
    _visited = State(initialValue: AppletPickerSites.ranked(history: env.context.appletPickerHistory, pinnedURLs: env.context.appletURLs))
  }

  static let width: CGFloat = 740
  static let columns = 6
  static let tileHeight: CGFloat = 84
  static let gridSpacing: CGFloat = 10
  static let bodyHeight: CGFloat = AppletPicker.modalHeight - 170

  private var sections: [AppletPickerSection] {
    AppletPicker.sections(query: text, visited: visited, pinnedURLs: env.context.appletURLs)
  }

  var body: some View {
    let sections = self.sections
    let flat = sections.flatMap(\.choices)
    // Scroll ids per section: an app in "Your most visited" is also in its category.
    let scrollIDs = sections.flatMap { section in section.choices.map { Self.scrollID(section, $0) } }
    let placesLeft = env.context.appletPlacesLeft
    VStack(spacing: 0) {
      VStack(spacing: 4) {
        HStack(alignment: .center, spacing: 9) {
          Image(systemName: "square.grid.3x2.fill").foregroundColor(theme.accent)
          Text("Add an applet").foregroundColor(.primary)
        }
        .font(.title.weight(.bold))
        Text("\(placesLeft) \(placesLeft == 1 ? "place" : "places") left. Pick an app, or type any address.")
          .foregroundColor(.secondary)
          .padding(.bottom, 10)
        searchField(flat: flat, sections: sections)
      }
      .padding(.top, 24)
      .padding(.horizontal, 28)
      .padding(.bottom, 6)

      ScrollViewReader { proxy in
        ScrollView(.vertical, showsIndicators: false) {
          VStack(alignment: .leading, spacing: 0) {
            if flat.isEmpty {
              Text("No app matches “\(text)”. Type a web address to pin any site.")
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.top, 40)
            }
            ForEach(sections) { section in
              let offset = flatOffset(of: section, in: sections)
              Text(section.title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(.secondary)
                .padding(.top, 12)
                .padding(.bottom, 8)
              if section.kind == .address, let choice = section.choices.first {
                AppletAddressRow(choice: choice, highlighted: highlight == offset)
                  .id(Self.scrollID(section, choice))
                  .onTapGesture { choose(offset, flat: flat) }
                  // Pointer action: none — highlights the applet
                  .onHover { if $0 { hover(offset) } }
                  .e2eFrame("appletPicker.\(choice.id)")
              } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Self.gridSpacing), count: Self.columns),
                          spacing: Self.gridSpacing) {
                  ForEach(Array(section.choices.enumerated()), id: \.element.id) { i, choice in
                    AppletChoiceTile(choice: choice, highlighted: highlight == offset + i)
                      .id(Self.scrollID(section, choice))
                      .onTapGesture { choose(offset + i, flat: flat) }
                      // Pointer action: none — highlights the applet
                      .onHover { if $0 { hover(offset + i) } }
                      .e2eFrame("appletPicker.\(choice.id)")
                  }
                }
              }
            }
          }
          .padding(.horizontal, 28)
          .padding(.bottom, 22)
        }
        .frame(height: Self.bodyHeight)
        .onChange(of: highlight) { _, index in
          guard !highlightByMouse, flat.indices.contains(index) else { highlightByMouse = false; return }
          restingPointer = NSEvent.mouseLocation
          withAnimation(Motion.scaled(.easeOut(duration: 0.12))) { proxy.scrollTo(scrollIDs[index]) }
        }
      }
    }
    .frame(width: Self.width)
    .background {  // the Lazy Search glass from macOS 26, like the dialogs (2026-10-29)
      if LiquidGlass.isAvailable { PanelGlass(cornerRadius: 18, rimInset: 1) } else { theme.background }
    }
    .panelOverlay(showOverlay: true, cornerRadius: 18)
    .onAppear {
      restingPointer = NSEvent.mouseLocation
      highlight = firstPickable(in: self.sections.flatMap(\.choices))
    }
    .onChange(of: text) { _, _ in
      restingPointer = NSEvent.mouseLocation
      highlight = firstPickable(in: self.sections.flatMap(\.choices))
    }
  }

  private func searchField(flat: [AppletChoice], sections: [AppletPickerSection]) -> some View {
    HStack(spacing: 9) {
      Image(systemName: "magnifyingglass")
        .font(.system(size: 14, weight: .medium))
        .foregroundColor(.secondary)
      NavigableTextField(
        placeholder: "Search apps, or type an address", text: $text, fontSize: 15, insertionColor: theme.accent,
        options: .init(numberOfOptions: flat.count, wrapAround: false, highlightedIndex: $highlight, allowComplete: false,
                       choose: { choose($0, flat: flat) },
                       verticalMove: { index, down in Self.verticalMove(from: index, down: down, sections: sections) }),
        cancel: { env.modals.dismiss() })
    }
    .padding(.horizontal, 12)
    .frame(height: 38)
    .background(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .fill(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.035))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5))
    )
  }

  static func scrollID(_ section: AppletPickerSection, _ choice: AppletChoice) -> String { "\(section.id)|\(choice.id)" }

  private func hover(_ index: Int) {
    let pointer = NSEvent.mouseLocation
    if let resting = restingPointer, abs(pointer.x - resting.x) < 1, abs(pointer.y - resting.y) < 1 { return }
    restingPointer = nil
    guard highlight != index else { return }
    highlightByMouse = true
    highlight = index
  }

  private func choose(_ index: Int, flat: [AppletChoice]) {
    guard flat.indices.contains(index) else { return }
    let choice = flat[index]
    guard !choice.isPinned, env.context.appletPlacesLeft > 0 else { return }
    env.modals.dismiss()
    env.context.addApplet(choice)
  }

  private func firstPickable(in flat: [AppletChoice]) -> Int {
    flat.firstIndex { !$0.isPinned } ?? 0
  }

  private func flatOffset(of section: AppletPickerSection, in sections: [AppletPickerSection]) -> Int {
    var offset = 0
    for s in sections {
      if s.id == section.id { return offset }
      offset += s.choices.count
    }
    return offset
  }

  /// The tile above / below `index` in the grid of sections (same column, clamped to the neighbouring section's last row).
  static func verticalMove(from index: Int, down: Bool, sections: [AppletPickerSection]) -> Int {
    var rows: [[Int]] = []
    var offset = 0
    for section in sections {
      let width = section.kind == .address ? 1 : columns
      var i = 0
      while i < section.choices.count {
        rows.append(Array(offset + i ..< offset + min(i + width, section.choices.count)))
        i += width
      }
      offset += section.choices.count
    }
    guard let row = rows.firstIndex(where: { $0.contains(index) }) else { return index }
    let column = rows[row].firstIndex(of: index) ?? 0
    let target = down ? row + 1 : row - 1
    guard rows.indices.contains(target) else { return index }
    return rows[target][min(column, rows[target].count - 1)]
  }
}

/// The user's sites for the picker, ranked once per history state: SwiftUI re-creates the view (and runs its `init`) on
/// every update of the modal layer, and ranking scans every history item.
@MainActor
enum AppletPickerSites {
  private static var cache: (key: Key, value: [AppletChoice])?
  /// Another account's data opens in this process: sites ranked from the last one's history go.
  static func forget() { cache = nil }
  private struct Key: Equatable {
    var count: Int
    var first: UUID?
    var last: UUID?
    var pinned: [URL]
  }

  static func ranked(history: [HistoryEntry], pinnedURLs: [URL]) -> [AppletChoice] {
    let key = Key(count: history.count, first: history.first?.id, last: history.last?.id, pinned: pinnedURLs)
    if let cache, cache.key == key { return cache.value }
    let value = AppletPicker.mostVisited(history: history, pinnedURLs: pinnedURLs, limit: AppletPicker.searchedSitesLimit)
    cache = (key, value)
    return value
  }
}

/// A saved site favicon, with the same Google fallback as the sidebar.
private struct AppletSiteFavicon: View {
  let url: URL
  var faviconURL: URL? = nil
  let size: CGFloat
  @Environment(\.faviconLoader) private var loader

  var body: some View {
    if let image = loader.rowImage(engineImage: nil, faviconURL: faviconURL, pageURL: url, isPrivate: false) {
      Image(nsImage: image)
        .resizable()
        .interpolation(.high)
        .frame(width: size, height: size)
        .smoothCornerRadius(size * 0.21)
    } else {
      Image(systemName: "globe")
        .resizable()
        .foregroundStyle(.secondary)
        .frame(width: size * 0.8, height: size * 0.8)
        .frame(width: size, height: size)
    }
  }
}

/// A picker tile: favicon over the name, in the applet tiles' glass style; highlighted in the selection tint; a pinned
/// app dimmed with a check.
private struct AppletChoiceTile: View {
  let choice: AppletChoice
  let highlighted: Bool
  @Environment(Palette.self) private var palette: Palette?
  @Environment(\.colorScheme) private var colorScheme
  private var theme: CommandTheme { CommandTheme(palette) }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    let lit = highlighted && !choice.isPinned
    VStack(spacing: 9) {
      AppletSiteFavicon(url: choice.url, faviconURL: choice.faviconURL, size: 28)
      Text(choice.name)
        .font(.system(size: 12))
        .foregroundColor(.primary.opacity(lit ? 1 : 0.72))
        .lineLimit(1)
        .truncationMode(.tail)
        .padding(.horizontal, 6)
    }
    .opacity(choice.isPinned ? 0.45 : 1)
    .frame(maxWidth: .infinity)
    .frame(height: AppletPickerModalView.tileHeight)
    .background {
      if lit {
        shape.fill(theme.accent.opacity(0.25))
      } else {
        shape.fill(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.04))
          .overlay(shape.strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.05), lineWidth: 0.5))
      }
    }
    .overlay(alignment: .topTrailing) {
      if choice.isPinned { AppletPinnedCheck(color: theme.accent).padding(7) }
    }
    .contentShape(shape)
    .dewToolTip(choice.isPinned ? "\(choice.name) is already an applet" : choice.url.host() ?? choice.name)
  }
}

private struct AppletPinnedCheck: View {
  let color: Color
  var body: some View {
    Image(systemName: "checkmark")
      .font(.system(size: 7.5, weight: .heavy))
      .foregroundColor(Color.white.readable(on: color, minimum: Contrast.icon))
      .frame(width: 14, height: 14)
      .background(Circle().fill(color))
  }
}

/// The typed address: "Pin <address>" with its favicon, ⏎ hint.
private struct AppletAddressRow: View {
  let choice: AppletChoice
  let highlighted: Bool
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }

  var body: some View {
    HStack(spacing: 12) {
      AppletSiteFavicon(url: choice.url, faviconURL: choice.faviconURL, size: 24)
      (Text("Pin ") + Text(choice.name).fontWeight(.semibold))
        .font(.system(size: 14))
        .lineLimit(1)
        .truncationMode(.middle)
      Spacer(minLength: 8)
      if choice.isPinned {
        Text("Already an applet").font(.system(size: 12.5)).foregroundColor(.secondary)
      } else {
        Text("Pin ↩")
          .font(.system(size: 11.5))
          .foregroundColor(.secondary)
          .padding(.horizontal, 6)
          .padding(.vertical, 2)
          .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.secondary.opacity(0.5), lineWidth: 0.5))
      }
    }
    .padding(.horizontal, 14)
    .frame(height: 52)
    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(highlighted && !choice.isPinned ? theme.accent.opacity(0.25) : .clear))
    .contentShape(Rectangle())
  }
}
