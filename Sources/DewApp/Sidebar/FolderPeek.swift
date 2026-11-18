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

  /// Whether the folder or divider whose row `id` is, in the current workspace, is closed (cheap: asked on every
  /// pointer move over a folder's row, `TabListController.reconcileHover`).
  static func isClosed(_ id: UUID, in app: AppState) -> Bool {
    guard let ws = app.currentWorkspace else { return false }
    if let folder = ws.folder(withID: id) { return folder.isCollapsed }
    for folder in ws.folders where !folder.isCollapsed {
      if let divider = folder.dividers.first(where: { $0.id == id }) { return divider.isCollapsed }
    }
    return false
  }

  /// The row the pointer rests on, as the peek sees it: none while the pointer is on that row's ✓. The ✓'s tooltip
  /// comes out where the peek would, so the peek doesn't open
  /// there, and one that is open closes as if the pointer had left the row.
  private static func restedRow(_ sidebar: SidebarUIState) -> UUID? {
    sidebar.hoveredFolderItemID.flatMap { $0 == sidebar.folderButtonHoverID ? nil : $0 }
  }

  /// The pointer moved onto or off a folder or divider row (`TabListController.reconcileHover`), or onto or off a
  /// folder row's ✓.
  // Pointer action: folder-peek
  static func hoverChanged(_ app: AppState) {
    let sidebar = app.sidebar
    sidebar.peekTask?.cancel()
    if let suppressed = sidebar.peekSuppressedID {
      if sidebar.hoveredFolderItemID == suppressed { return }
      sidebar.peekSuppressedID = nil
    }
    if let id = restedRow(sidebar), item(id, in: app) != nil {
      guard sidebar.peekItemID != id else { return }
      let delay = sidebar.peekItemID == nil ? openDelay : switchDelay
      sidebar.peekTask = Task { @MainActor [weak app] in
        try? await Task.sleep(for: delay)
        // Only while Dew is the app in front: the list tracks the pointer in the background too, and the peek takes the
        // keyboard for its search field.
        guard !Task.isCancelled, NSApp.isActive, let app, restedRow(app.sidebar) == id, !app.sidebar.isDragging,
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
      guard let id = sidebar.peekItemID, !sidebar.peekHovered, !sidebar.peekEngaged, restedRow(sidebar) != id else { return }
      close(app, onRowButton: sidebar.folderButtonHoverID == id)
    }
  }

  /// Closes it. The row's hover is worked out again from where the pointer is now (it may have gone into the peek and
  /// on from there, unseen by the list), and that row gets no new peek until the pointer has left it.
  /// - Parameter onRowButton: the pointer resting on the row's ✓ closed it: the row stays hovered, its ✓ under the
  ///   pointer, and the peek comes back when the pointer goes back onto the row's name.
  static func close(_ app: AppState, onRowButton: Bool = false) {
    let sidebar = app.sidebar
    sidebar.peekTask?.cancel()
    sidebar.peekSuppressedID = onRowButton ? nil : sidebar.peekItemID
    sidebar.peekItemID = nil
    sidebar.peekHovered = false
    sidebar.peekEngaged = false
    guard !onRowButton else { return }
    sidebar.hoveredFolderItemID = nil
    DispatchQueue.main.async { [weak app] in
      guard let app else { return }
      app.dragController.tabList?.reconcileHover()
      // The pointer has left that row already (leaving closed the peek, or it is in the peek): coming back peeks. No
      // hover change clears it otherwise, and the row's next visit showed no peek.
      if app.sidebar.hoveredFolderItemID != app.sidebar.peekSuppressedID { app.sidebar.peekSuppressedID = nil }
    }
  }

  /// Shows the page: it opens under the folder, which stays closed.
  // Pointer action: folder-peek
  static func open(_ page: BrowserTab, app: AppState) {
    close(app)
    app.actions.goToTab(page)
  }

  /// Whether a folder's or divider's row shows its peek.
  static func isShown(_ id: UUID, app: AppState) -> Bool { app.sidebar.peekItemID == id && item(id, in: app) != nil }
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
  /// The sidebar's pills' corners.
  static let pillRadius: CGFloat = Metrics.tabRowCornerRadius
  /// The bubble's: concentric with the pills, 6 pt in.
  static let cornerRadius: CGFloat = pillRadius + 6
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
    // Pointer action: folder-peek
    .onHover { FolderPeek.pointerInPeek($0, app: app) }
    // On the next turn: the bubble's window takes the keyboard as it's shown.
    .onAppear { DispatchQueue.main.async { fieldFocused = true } }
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
    .buttonStyle(.dewPlain)
    // Pointer action: none — highlights the row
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

/// Where a row's peek comes out: its own glass bubble beside the row, not a system popover. The toasts' card on the
/// glass frame (the frame's glass, the selected pages' emboss) in a bubble with a soft tip at the row
/// (`FolderPeekShape`: the tooltips have no tip, the peek keeps its own); the floating glass panels' faint shadow
/// around it. Without the glass frame, the frame colour with a hairline.
struct FolderPeekAnchor: NSViewRepresentable {
  let id: UUID
  let item: FolderPeek.Item
  let isPresented: Bool
  let app: AppState
  let palette: Palette

  func makeNSView(context: Context) -> DewPassthroughView { DewPassthroughView() }

  func updateNSView(_ view: DewPassthroughView, context: Context) {
    context.coordinator.update(anchor: view, id: id, item: item, isPresented: isPresented, app: app, palette: palette)
  }

  static func dismantleNSView(_ view: DewPassthroughView, coordinator: Coordinator) {
    coordinator.close(animated: false)
    coordinator.forget()
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  @MainActor
  final class Coordinator {
    private var window: FolderPeekWindow?
    private var hosting: NSHostingView<FolderPeekBubble>?
    private var state = FolderPeekBubble.Spot()
    private weak var anchor: NSView?
    private var observers: [NSObjectProtocol] = []
    /// The row whose peek is shown.
    private var shown: (id: UUID, app: AppState)?

    func update(anchor: NSView, id: UUID, item: FolderPeek.Item, isPresented: Bool, app: AppState, palette: Palette) {
      guard isPresented, let parent = anchor.window else {
        close(animated: app.preferences.enableAnimations)
        forget()
        return
      }
      self.anchor = anchor
      if let hosting, let window, window.parent === parent, shown?.id == id {
        hosting.rootView = FolderPeekBubble(item: item, state: state, app: app, palette: palette) { [weak self] _ in self?.place() }
        place()
        return
      }
      close(animated: false)
      // Another row's peek before (a reused cell): that one's over. The same row's, opened again: still on.
      if shown?.id != id { forget() }
      shown = (id, app)
      state = FolderPeekBubble.Spot()
      let bubble = FolderPeekBubble(item: item, state: state, app: app, palette: palette) { [weak self] _ in self?.place() }
      let window = FolderPeekWindow()
      let hosting = NSHostingView(rootView: bubble)
      hosting.sizingOptions = []
      window.contentView = hosting
      window.appearance = NSAppearance(named: palette.resolvedColorScheme == .dark ? .darkAqua : .aqua)
      window.level = parent.level
      self.window = window
      self.hosting = hosting
      // Room to lay the bubble out in, hidden until it has its size and is placed.
      let row = parent.convertToScreen(anchor.convert(anchor.bounds, to: nil))
      window.setFrame(CGRect(x: row.maxX, y: row.midY - 300, width: FolderPeekView.width + 2 * FolderPeekBubble.margin + 20,
                             height: 600), display: false)
      place()
      let animates = app.preferences.enableAnimations
      window.alphaValue = animates ? 0 : 1
      parent.addChildPanel(window, ordered: .above)
      window.makeKey()
      if animates {
        NSAnimationContext.runAnimationGroup { context in
          context.duration = Motion.duration(0.12)
          window.animator().alphaValue = 1
        }
      }
      // A click anywhere else closes it, as the popover did (not when the next row's peek has taken over).
      observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window,
                                                              queue: .main) { [weak app] _ in
        MainActor.assumeIsolated {
          guard let app, app.sidebar.peekItemID == id else { return }
          FolderPeek.close(app)
        }
      })
      observers.append(NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: parent,
                                                              queue: nil) { [weak self] _ in
        MainActor.assumeIsolated { self?.close(animated: false) }
      })
    }

    /// Beside the row, its tip at the row's middle (`FolderPeekLayout`).
    private func place() {
      guard let window, let anchor, let parent = anchor.window, let screen = parent.screen ?? NSScreen.main,
            let size = state.bodySize else { return }
      let row = parent.convertToScreen(anchor.convert(anchor.bounds, to: nil)).insetBy(dx: -FolderPeekBubble.gap, dy: 0)
      let layout = FolderPeekLayout.place(body: size, anchor: row, screen: screen.visibleFrame,
                                          cornerRadius: FolderPeekView.cornerRadius)
      if state.layout != layout { state.layout = layout }
      let frame = layout.frame.insetBy(dx: -FolderPeekBubble.margin, dy: -FolderPeekBubble.margin)
      if window.frame != frame { window.setFrame(frame, display: true) }
      if !window.isVisible, window.parent != nil { window.orderFront(nil) }
    }

    /// The peek went without a click or Esc (its row went: another workspace, the folder opened, its pages gone): if the
    /// app still has it open, close it there too, so it doesn't come back with the row.
    func forget() {
      guard let (id, app) = shown else { return }
      shown = nil
      DispatchQueue.main.async { [weak app] in
        if let app, app.sidebar.peekItemID == id { FolderPeek.close(app) }
      }
    }

    func close(animated: Bool) {
      for observer in observers { NotificationCenter.default.removeObserver(observer) }
      observers = []
      hosting = nil
      guard let window else { return }
      self.window = nil
      let parent = window.parent
      parent?.removeChildWindow(window)
      if window.isKeyWindow { parent?.makeKey() }
      guard animated else {
        window.orderOut(nil)
        return
      }
      NSAnimationContext.runAnimationGroup { context in
        context.duration = Motion.duration(0.1)
        window.animator().alphaValue = 0
      }
      Task { @MainActor in
        try? await Task.sleep(for: .seconds(Motion.duration(0.1) + 0.02))
        window.orderOut(nil)
      }
    }
  }
}

/// The peek's window: borderless, clear (the bubble draws its own glass and shadow), and it takes the keyboard for the
/// search field without making Dew's window lose its place as the main one.
final class FolderPeekWindow: NSPanel {
  init() {
    super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    isReleasedWhenClosed = false
    hidesOnDeactivate = false
    animationBehavior = .none
    collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle, .transient]
  }

  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
}

/// The peek in its bubble, at its own size whatever the window's (which then takes it, `FolderPeekAnchor`).
struct FolderPeekBubble: View {
  @MainActor @Observable
  final class Spot {
    /// The list's size, tip and shadow room left out: what the bubble is placed from.
    var bodySize: CGSize?
    var layout: FolderPeekLayout?
  }

  /// Between the row's edge and the tip's point.
  static let gap: CGFloat = 2
  /// Room around the bubble for its shadow (`GlassPanelShadow.reach`).
  static var margin: CGFloat { GlassPanelShadow<Rectangle>.reach }

  let item: FolderPeek.Item
  let state: Spot
  let app: AppState
  let palette: Palette
  let resized: @MainActor (CGSize) -> Void

  var body: some View {
    let side = state.layout?.side ?? .leading
    let tip = state.layout?.tip ?? .centered(20)
    let radius = FolderPeekView.cornerRadius
    let shape = FolderPeekShape(side: side, tip: tip, cornerRadius: radius)
    let tipRoom = FolderPeekMetrics.tipLength
    FolderPeekView(item: item)
      .fixedSize()
      .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
        state.bodySize = size
        resized(size)
      }
      .padding(Edge.Set(side), tipRoom)
      .background {
        ZStack {
          GlassPanelShadow(shape: shape)
          if palette.glassFrame {
            FrameGlass(fill: palette.background, shape: shape, fillOpacity: palette.incognito ? InkGlass.glassFillOpacity : nil)
              .maxGlassRim(shape)
            // The emboss on the bubble's body, the tip left out.
            Color.clear.embossed(cornerRadius: radius).padding(Edge.Set(side), tipRoom)
          } else {
            shape.fill(palette.background)
            shape.stroke(Color.primary.opacity(0.12), lineWidth: 1)
          }
        }
      }
      .opacity(state.layout == nil ? 0 : 1)
      .padding(FolderPeekMetrics.outline)
      .padding(Self.margin)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .environment(app)
      .environment(palette)
      .environment(\.colorScheme, palette.resolvedColorScheme)
      // A tooltip in the peek shows while the peek is up (the window's own controls' don't, `ToolTipGate`).
      .dewToolTipLayer(.modal)
  }
}
