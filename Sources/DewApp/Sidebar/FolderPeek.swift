import AppKit
import DewCore
import SwiftUI

/// Folder peek: rest the pointer on a closed folder's or divider's row
/// for half a second and its pages show beside it, with a search field. Picking one shows that page, under the folder
/// that stays closed (a closed folder keeps the page you're on in view).
@MainActor
enum FolderPeek {
  /// Resting on a closed row this long opens its peek (about half a second).
  static let openDelay: Duration = .milliseconds(500)
  /// With a peek showing, the next closed row's follows quickly.
  static let switchDelay: Duration = .milliseconds(150)
  /// Leaving the row and the peek closes it after this, so the pointer can cross the gap between them.
  static let closeDelay: Duration = .milliseconds(300)

  /// A closed folder or divider with pages: what a peek shows.
  @MainActor
  enum Item {
    case folder(PageFolder)
    case divider(PageDivider)

    var id: UUID {
      switch self {
      case .folder(let f): f.id
      case .divider(let d): d.id
      }
    }

    var name: String {
      switch self {
      case .folder(let f): f.displayName
      case .divider(let d): d.name.isEmpty ? "Divider" : d.name
      }
    }

    /// The rows: a folder's divider names over their pages (its loose pages as they sit), a divider's pages.
    var rows: [Row] {
      switch self {
      case .folder(let folder):
        FolderLayout.sections(of: folder).flatMap { section -> [Row] in
          let pages = section.families.flatMap(\.tabs).map { Row.page($0) }
          guard let divider = section.divider, !pages.isEmpty else { return pages }
          return [.header(divider)] + pages
        }
      case .divider(let divider):
        FolderLayout.pages(under: divider).map { .page($0) }
      }
    }
  }

  /// A divider's name, or a page.
  struct Row: Identifiable {
    let id: UUID
    var divider: PageDivider?
    var page: BrowserTab?
    static func header(_ divider: PageDivider) -> Row { Row(id: divider.id, divider: divider) }
    static func page(_ page: BrowserTab) -> Row { Row(id: page.id, page: page) }
  }

  /// The closed folder or divider with pages whose row `id` is, in the current workspace.
  static func item(_ id: UUID, in app: AppState) -> Item? {
    guard let ws = app.currentWorkspace else { return nil }
    if let folder = ws.folder(withID: id) {
      return folder.isCollapsed && !FolderLayout.pages(in: folder).isEmpty ? .folder(folder) : nil
    }
    for folder in ws.folders where !folder.isCollapsed {
      if let divider = folder.dividers.first(where: { $0.id == id }) {
        return divider.isCollapsed && !FolderLayout.pages(under: divider).isEmpty ? .divider(divider) : nil
      }
    }
    return nil
  }

  /// The pointer moved onto or off a folder or divider row (`TabListController.reconcileHover`).
  static func hoverChanged(_ app: AppState) {
    let sidebar = app.sidebar
    sidebar.peekTask?.cancel()
    if let suppressed = sidebar.peekSuppressedID {
      if sidebar.hoveredFolderItemID == suppressed { return }
      sidebar.peekSuppressedID = nil
    }
    if let id = sidebar.hoveredFolderItemID, item(id, in: app) != nil {
      guard sidebar.peekItemID != id else { return }
      let delay = sidebar.peekItemID == nil ? openDelay : switchDelay
      sidebar.peekTask = Task { @MainActor [weak app] in
        try? await Task.sleep(for: delay)
        guard !Task.isCancelled, let app, app.sidebar.hoveredFolderItemID == id, !app.sidebar.isDragging,
              app.sidebar.renamingFolderItemID != id, app.sidebar.iconPickerItemID == nil, item(id, in: app) != nil else { return }
        app.sidebar.peekEngaged = false
        app.sidebar.peekItemID = id
      }
    } else if sidebar.peekItemID != nil {
      scheduleClose(app)
    }
  }

  /// The pointer went into or out of the peek.
  static func pointerInPeek(_ inside: Bool, app: AppState) {
    app.sidebar.peekHovered = inside
    if inside { app.sidebar.peekTask?.cancel() } else { scheduleClose(app) }
  }

  /// Closes the peek a moment from now unless the pointer is back on its row or in it, or it was typed in.
  static func scheduleClose(_ app: AppState) {
    app.sidebar.peekTask?.cancel()
    app.sidebar.peekTask = Task { @MainActor [weak app] in
      try? await Task.sleep(for: closeDelay)
      guard !Task.isCancelled, let app else { return }
      let sidebar = app.sidebar
      guard let id = sidebar.peekItemID, !sidebar.peekHovered, !sidebar.peekEngaged, sidebar.hoveredFolderItemID != id else { return }
      close(app)
    }
  }

  /// Closes it. The row's hover is worked out again from where the pointer is now (it may have gone into the peek and
  /// on from there, unseen by the list), and that row gets no new peek until the pointer has left it.
  static func close(_ app: AppState) {
    let sidebar = app.sidebar
    sidebar.peekTask?.cancel()
    sidebar.peekSuppressedID = sidebar.peekItemID
    sidebar.peekItemID = nil
    sidebar.peekHovered = false
    sidebar.peekEngaged = false
    sidebar.hoveredFolderItemID = nil
    DispatchQueue.main.async { [weak app] in app?.dragController.tabList?.reconcileHover() }
  }

  /// Shows the page: it opens under the folder, which stays closed.
  static func open(_ page: BrowserTab, app: AppState) {
    close(app)
    app.actions.goToTab(page)
  }

  /// The popover binding a folder's or divider's row presents its peek with.
  static func binding(for id: UUID, app: AppState) -> Binding<Bool> {
    Binding(get: { app.sidebar.peekItemID == id && item(id, in: app) != nil },
            set: { if !$0, app.sidebar.peekItemID == id { close(app) } })
  }
}

/// A peek's popover: a search field, then the pages (a folder's under its dividers' names), the shown one marked.
struct FolderPeekView: View {
  let item: FolderPeek.Item
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @State private var query = ""
  /// The highlighted page, among the pages that match; nil until typing or the arrow keys.
  @State private var selected: Int?
  @State private var hoveredID: UUID?
  @FocusState private var fieldFocused: Bool

  static let width: CGFloat = 290
  /// The sidebar's 36 pt pills on its 40 pt pitch.
  static let rowHeight: CGFloat = Metrics.tabPillHeight
  static let rowGap: CGFloat = 4
  /// Concentric with the popover's corner, 6 pt in.
  static let pillRadius: CGFloat = 12
  static let maxListHeight: CGFloat = 8 * (rowHeight + rowGap) + 12

  private var rows: [FolderPeek.Row] {
    let all = item.rows
    let terms = query.lowercased().split(separator: " ", omittingEmptySubsequences: true)
    guard !terms.isEmpty else { return all }
    return all.filter { row in
      guard let page = row.page else { return false }
      let text = "\(Self.title(of: page)) \(page.url?.host() ?? "")".lowercased()
      return terms.allSatisfy { text.contains($0) }
    }
  }

  private var pages: [BrowserTab] { rows.compactMap(\.page) }

  var body: some View {
    VStack(spacing: 0) {
      field
      Divider().opacity(0.6)
      list
    }
    .frame(width: Self.width)
    // The theme's colour over the popover's material, arrow included, like Workspace Settings' (a light Dew on a dark
    // Mac drew the Mac's dark material under light ink).
    .popoverFill(palette.background)
    .onHover { FolderPeek.pointerInPeek($0, app: app) }
    .onAppear { fieldFocused = true }
    .accessibilityIdentifier("folderPeek")
  }

  private var field: some View {
    HStack(spacing: 7) {
      Image(systemName: "magnifyingglass")
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(.secondary)
      TextField("Search \(item.name)…", text: $query)
        .textFieldStyle(.plain)
        .font(.system(size: 13))
        .focused($fieldFocused)
        .onChange(of: query) { _, text in
          // Arc, 2023: "we now select the first item in the list when you start typing".
          app.sidebar.peekEngaged = true
          selected = text.isEmpty ? nil : (pages.isEmpty ? nil : 0)
        }
        .onSubmit { if let page = selected.flatMap({ pages.indices.contains($0) ? pages[$0] : nil }) { FolderPeek.open(page, app: app) } }
        .onKeyPress(.downArrow) { move(1); return .handled }
        .onKeyPress(.upArrow) { move(-1); return .handled }
        .onExitCommand { FolderPeek.close(app) }
        .accessibilityIdentifier("folderPeek.search")
    }
    .padding(.horizontal, 12)
    .frame(height: 38)
  }

  @ViewBuilder
  private var list: some View {
    let rows = self.rows
    if rows.isEmpty {
      Text("No pages match")
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, minHeight: 56)
    } else {
      ScrollViewReader { proxy in
        ScrollView {
          VStack(spacing: Self.rowGap) {
            ForEach(rows) { row in
              if let divider = row.divider { header(divider) } else if let page = row.page { pageRow(page) }
            }
          }
          .padding(6)
        }
        .frame(height: min(Self.maxListHeight, listHeight(rows)))
        .onChange(of: selected) { _, i in
          if let i, pages.indices.contains(i) { proxy.scrollTo(pages[i].id) }
        }
      }
    }
  }

  private func listHeight(_ rows: [FolderPeek.Row]) -> CGFloat {
    rows.reduce(12) { sum, row in sum + (row.page == nil ? 26 : Self.rowHeight) + Self.rowGap }
  }

  private func header(_ divider: PageDivider) -> some View {
    HStack(spacing: 6) {
      FolderItemIcon(icon: divider.icon, fallback: PageDivider.defaultSymbol, size: 12)
      Text(divider.name.isEmpty ? "Divider" : divider.name)
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(.secondary)
      DividerDashes()
        .stroke(palette.accent.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [3, 5]))
        .frame(height: 2)
    }
    .padding(.horizontal, 8)
    .frame(height: 26)
  }

  /// A page: its favicon, its title (13 pt regular, the sidebar's), and "site · when" under it. Hovered or picked with
  /// the keys, the sidebar's warm hover fill; the page shown under the closed folder, the sidebar's selected tint with
  /// a hairline of light along its top (the shown page marked the sidebar's way).
  private func pageRow(_ page: BrowserTab) -> some View {
    let index = pages.firstIndex { $0 === page }
    let isSelected = index != nil && index == selected
    let isHovered = hoveredID == page.id
    let isShown = app.currentWorkspace?.activeTab === page
    let site = page.url?.host().map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 }
    let when = page.lastAccessed.map { RelativeTime.full($0) }
    let shape = RoundedRectangle(cornerRadius: Self.pillRadius, style: .continuous)
    return Button { FolderPeek.open(page, app: app) } label: {
      HStack(spacing: 9) {
        TabFaviconView(tab: page, size: 16)
          .padding(.leading, page.parent != nil ? 14 : 0)
        VStack(alignment: .leading, spacing: 1) {
          Text(Self.title(of: page))
            .font(.system(size: 13))
            .foregroundColor(.primary)
            .lineLimit(1)
            .truncationMode(.tail)
          if site != nil || when != nil {
            subtitle(site: site, when: when)
              .font(.system(size: 11))
              .lineLimit(1)
              .truncationMode(.tail)
          }
        }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 8)
      .frame(height: Self.rowHeight)
      .background {
        if isShown {
          shape.fill(SidebarTint.selected(app, palette))
            .overlay {
              shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.08), .white.opacity(0)],
                                                startPoint: .top, endPoint: .center), lineWidth: 0.5)
            }
        } else if isSelected || isHovered {
          shape.fill(SidebarTint.hover(app, palette))
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hoveredID = $0 ? page.id : (hoveredID == page.id ? nil : hoveredID) }
    .id(page.id)
    .accessibilityIdentifier("folderPeek.page.\(page.id.uuidString)")
  }

  /// "site · when", the dot quieter than the two facts it splits.
  private func subtitle(site: String?, when: String?) -> Text {
    switch (site, when) {
    case let (site?, when?):
      Text(site).foregroundColor(.secondary) + Text(" · ").foregroundColor(.primary.opacity(0.35))
        + Text(when).foregroundColor(.secondary)
    case let (site?, nil): Text(site).foregroundColor(.secondary)
    case let (nil, when?): Text(when).foregroundColor(.secondary)
    case (nil, nil): Text("")
    }
  }

  private func move(_ step: Int) {
    guard !pages.isEmpty else { return }
    app.sidebar.peekEngaged = true
    let current = selected ?? (step > 0 ? -1 : pages.count)
    selected = min(max(current + step, 0), pages.count - 1)
  }

  /// The page's own name if it was renamed, else its title, else its address.
  static func title(of page: BrowserTab) -> String {
    if let custom = page.overriddenTitle, !custom.isEmpty { return custom }
    if let title = page.title, !title.isEmpty { return title }
    return page.url?.host() ?? "New Page"
  }
}
