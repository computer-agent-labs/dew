import AppKit
import DewCore
import SwiftUI

/// Folder rows (`PageFolder`, 2026-10-23/24): indented, a tinted card for the pages only, and the favicons
/// aligned with the folder icon. Everything sits on two icon lines: a folder's caret where every page's icon
/// is, its icon one subpage indent right, where a subpage's favicon is; its pages indented that much, on a tinted card
/// that starts just before them, so their favicons line up with the folder's icon.
enum FolderMetrics {
  /// The pages' indent on a folder's card: a subpage's (`Metrics.subTabIndent`).
  static let indent = Metrics.subTabIndent
  /// The card's room around the pills on it.
  static let cardInset: CGFloat = 3
  static let cardCornerRadius = Metrics.tabRowCornerRadius + cardInset
  /// A divider's row, lower than a page's.
  static let dividerRowHeight: CGFloat = 32
}

/// The tinted card behind a folder's pages, dividers and drop area: each of its rows draws its part
/// (`SidebarRow.CardEdges`), from just before the indented pills to the row's right edge.
struct FolderCardSlice: View {
  let edges: SidebarRow.CardEdges
  @Environment(Palette.self) private var palette

  var body: some View {
    let r = FolderMetrics.cardCornerRadius
    UnevenRoundedRectangle(topLeadingRadius: edges.top ? r : 0, bottomLeadingRadius: edges.bottom ? r : 0,
                           bottomTrailingRadius: edges.bottom ? r : 0, topTrailingRadius: edges.top ? r : 0, style: .continuous)
      .fill(palette.frameHighlight.opacity(0.6))
      .padding(.leading, FolderMetrics.indent - FolderMetrics.cardInset)
      .allowsHitTesting(false)
  }
}

/// A folder's or divider's icon: an emoji, or an SF Symbol (`fallback` without one).
struct FolderItemIcon: View {
  let icon: String?
  let fallback: String
  var size: CGFloat = 15

  var body: some View {
    if let icon, icon.isSingleEmoji {
      Text(verbatim: icon).font(.system(size: size - 1)).frame(width: size, height: size)
    } else {
      Image(systemName: icon ?? fallback)
        .font(.system(size: size - 2, weight: .medium))
        .foregroundStyle(.secondary)
        .frame(width: size, height: size)
    }
  }
}

/// The dashed line of a divider: the "Drop a page here" outline's dashes (`PageDropOutline`: 2 pt, round, 4 on 6 off),
/// one line instead of a box, in the accent colour (2026-10-24).
struct DividerDashes: Shape {
  func path(in rect: CGRect) -> Path {
    var path = Path()
    path.move(to: CGPoint(x: rect.minX + 1, y: rect.midY))
    path.addLine(to: CGPoint(x: rect.maxX - 1, y: rect.midY))
    return path
  }
}

/// A folder's row: its caret in the pages' icon line, its icon one indent right, its name; closed, how many pages it
/// holds. A click opens or closes it, a double-click renames it; ⋯ and ✓ on hover. Dragged (one with pages), its pages
/// move with it; meanwhile this row is the dashed outline of where it lands, on another folder's card when it'd become
/// a divider there (`card`).
struct FolderRowView: View {
  let folder: PageFolder
  var card: SidebarRow.CardEdges? = nil
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @State private var renameText = ""
  @State private var hoveringDone = false
  @State private var hoveringCaret = false

  private var isRenaming: Bool { app.sidebar.renamingFolderItemID == folder.id }
  private var hovered: Bool { app.sidebar.hoveredFolderItemID == folder.id && !app.sidebar.isDragging }
  /// This row is the dragged folder's: an outline in its place, lit where it lands.
  private var dragged: TabDragSession? { app.sidebar.tabDrag.flatMap { $0.draggedFolder === folder ? $0 : nil } }

  var body: some View {
    Button { app.actions.toggleCollapse(folder) } label: {
      label.gesture(DragGesture(minimumDistance: 10).onChanged { _ in
        if !isRenaming { app.dragController.beginFolderDrag(folder) }
      })
    }
      .buttonStyle(BouncyButtonStyle.tab)
      .opacity(dragged != nil ? 0 : 1)
      .overlay {
        if let dragged {
          PageDropOutline(color: palette.accent, isLit: dragged.draggedPosition != nil)
            .padding(.vertical, 2)
            .allowsHitTesting(false)
        }
      }
      .padding(.leading, card != nil ? FolderMetrics.indent : 0)
      .padding(.trailing, card != nil ? FolderMetrics.cardInset : 0)
      .background { if let card { FolderCardSlice(edges: card) } }
      .simultaneousGesture(TapGesture(count: 2).onEnded { app.sidebar.renamingFolderItemID = folder.id })
      .contextMenu { FolderMenuContent(folder: folder) }
      .dewPointerStyle(.link)
      .frame(height: Metrics.tabRowPitch)
      .popover(isPresented: iconPicker, arrowEdge: .trailing) {
        FolderIconPicker(selected: folder.icon) { app.actions.setIcon($0, for: folder) }
      }
      .onChange(of: isRenaming, initial: true) { _, renaming in if renaming { renameText = folder.name } }
      .accessibilityIdentifier("folderRow.\(folder.id.uuidString)")
      .e2eFrame("folderRow.\(folder.id.uuidString)")
  }

  private var iconPicker: Binding<Bool> {
    Binding(get: { app.sidebar.iconPickerItemID == folder.id },
            set: { if !$0, app.sidebar.iconPickerItemID == folder.id { app.sidebar.iconPickerItemID = nil } })
  }

  private var label: some View {
    ZStack(alignment: .leading) {
      RoundedRectangle(cornerRadius: Metrics.tabRowCornerRadius, style: .continuous)
        .fill(hovered ? palette.frameHighlight : .clear)
      HStack(spacing: Metrics.tabPadding) {
        Image(systemName: "arrowtriangle.right.fill")
          .scaleEffect(x: 0.5, y: 1)
          .rotationEffect(.degrees(folder.isCollapsed ? 0 : 90))
          .tabActionStyle(.icon, hovering: $hoveringCaret)
          .animationWrapper(.interactiveSpring(), value: folder.isCollapsed)
          .frame(width: Metrics.leftIconWidth)
        FolderItemIcon(icon: folder.icon, fallback: PageFolder.defaultSymbol, size: Metrics.faviconSize + 2)
          .e2eFrame("folderRow.icon.\(folder.id.uuidString)")
          .frame(width: Metrics.leftIconWidth)
        if isRenaming {
          SidebarTextField(placeholder: PageFolder.defaultName, text: $renameText, font: .systemFont(ofSize: 13, weight: .semibold),
                           accent: NSColor(palette.accent), onSubmit: commitRename, onCancel: cancelRename,
                           onResign: { app.sidebar.renamingFolderItemID = nil })
            .frame(height: 16)
          SaveFromTextFieldButton(showCancelButton: renameText.trimmingCharacters(in: .whitespaces) == folder.name, action: commitRename)
        } else {
          title
          Spacer(minLength: 0)
          actions
        }
      }
      .padding(.horizontal, Metrics.tabPadding)
    }
    .frame(height: Metrics.tabPillHeight)
    .contentShape(Rectangle())
    .padding(.vertical, 2)
    .contentShape(Rectangle())
  }

  private var title: some View {
    let count = folder.isCollapsed ? FolderLayout.pages(in: folder).count : 0
    return HStack(spacing: 5) {
      Text(folder.displayName)
        .font(.body.weight(.semibold))
        .lineLimit(1)
        .truncationMode(.tail)
        .animatedStrikethrough(hoveringDone && hovered, color: .secondary)
      if folder.isCollapsed {
        Text("(\(count) page\(count == 1 ? "" : "s"))")
          .foregroundColor(.secondary)
          .lineLimit(1)
          .layoutPriority(1)
      }
    }
    .help(folder.displayName)
  }

  @ViewBuilder
  private var actions: some View {
    if hovered {
      HStack(spacing: 0) {
        Menu { FolderMenuContent(folder: folder) } label: { Image(systemName: "ellipsis") }
          .menuStyle(.button)
          .buttonStyle(.plain)
          .menuIndicator(.hidden)
          .rotationEffect(.degrees(-90))
          .tabActionStyle(.icon)
          .accessibilityIdentifier("folderRow.options")
        Button { app.actions.requestMarkFolderAsDone(folder); hoveringDone = false } label: { Image(systemName: "checkmark") }
          .buttonStyle(TabBindingButtonStyle(hovering: $hoveringDone))
          .help("Mark the folder's pages as done")
          .onDisappear { hoveringDone = false }
          .accessibilityIdentifier("folderRow.done")
          .e2eFrame("folderRow.done.\(folder.id.uuidString)")
      }
      .transition(.offset(x: 10).combined(with: .opacity))
    }
  }

  private func commitRename() {
    app.actions.renameFolder(folder, as: renameText)
    DispatchQueue.main.async { app.sidebar.renamingFolderItemID = nil }
  }

  private func cancelRename() {
    renameText = folder.name
    app.sidebar.renamingFolderItemID = nil
  }
}

/// A divider on a folder's card: its icon in the favicons' line, its name in the titles', then its dashes to the edge
/// and its caret. A click opens or closes it, a double-click renames it. Dragged (one with pages), its pages move with
/// it; meanwhile this row is the dashed outline of where it lands, off the card when it'd become a folder there (`card`
/// nil).
struct DividerRowView: View {
  let divider: PageDivider
  let folder: PageFolder
  var card: SidebarRow.CardEdges? = nil
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @State private var renameText = ""
  @State private var hoveringCaret = false

  private var isRenaming: Bool { app.sidebar.renamingFolderItemID == divider.id }
  private var hovered: Bool { app.sidebar.hoveredFolderItemID == divider.id && !app.sidebar.isDragging }
  /// This row is the dragged divider's: an outline in its place, lit where it lands.
  private var dragged: TabDragSession? { app.sidebar.tabDrag.flatMap { $0.draggedDivider === divider ? $0 : nil } }

  var body: some View {
    Button { app.actions.toggleCollapse(divider) } label: {
      label.gesture(DragGesture(minimumDistance: 10).onChanged { _ in
        if !isRenaming { app.dragController.beginDividerDrag(divider) }
      })
    }
      .buttonStyle(.plain)
      .opacity(dragged != nil ? 0 : 1)
      .overlay {
        if let dragged {
          PageDropOutline(color: palette.accent, isLit: dragged.draggedPosition != nil)
            .padding(.vertical, 2)
            .allowsHitTesting(false)
        }
      }
      .simultaneousGesture(TapGesture(count: 2).onEnded { app.sidebar.renamingFolderItemID = divider.id })
      .contextMenu { DividerMenuContent(divider: divider, folder: folder) }
      .dewPointerStyle(.link)
      .padding(.leading, card != nil ? FolderMetrics.indent : 0)
      .padding(.trailing, card != nil ? FolderMetrics.cardInset : 0)
      .frame(height: FolderMetrics.dividerRowHeight)
      .background { if let card { FolderCardSlice(edges: card) } }
      .popover(isPresented: iconPicker, arrowEdge: .trailing) {
        FolderIconPicker(selected: divider.icon) { app.actions.setIcon($0, for: divider) }
      }
      .onChange(of: isRenaming, initial: true) { _, renaming in if renaming { renameText = divider.name } }
      .accessibilityIdentifier("dividerRow.\(divider.id.uuidString)")
      .e2eFrame("dividerRow.\(divider.id.uuidString)")
  }

  private var iconPicker: Binding<Bool> {
    Binding(get: { app.sidebar.iconPickerItemID == divider.id },
            set: { if !$0, app.sidebar.iconPickerItemID == divider.id { app.sidebar.iconPickerItemID = nil } })
  }

  private var label: some View {
    let dashes = palette.accent.opacity(0.5)
    return HStack(spacing: Metrics.tabPadding) {
      FolderItemIcon(icon: divider.icon, fallback: PageDivider.defaultSymbol, size: Metrics.faviconSize)
        .frame(width: Metrics.leftIconWidth)
      if isRenaming {
        SidebarTextField(placeholder: "Divider name", text: $renameText, font: .systemFont(ofSize: 12, weight: .semibold),
                         accent: NSColor(palette.accent), onSubmit: commitRename, onCancel: cancelRename,
                         onResign: { app.sidebar.renamingFolderItemID = nil })
          .frame(width: 120, height: 16)
      } else {
        let count = divider.isCollapsed ? FolderLayout.pages(under: divider).count : 0
        if !divider.name.isEmpty || divider.isCollapsed {
          HStack(spacing: 4) {
            if !divider.name.isEmpty { Text(divider.name).lineLimit(1).truncationMode(.tail) }
            if divider.isCollapsed { Text("(\(count))").layoutPriority(1) }
          }
          .font(.system(size: 12, weight: .semibold))
          .foregroundColor(.secondary)
          .fixedSize(horizontal: false, vertical: true)
          .help(divider.name)
        }
      }
      DividerDashes()
        .stroke(dashes, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [4, 6]))
        .frame(height: 2)
        .frame(maxWidth: .infinity)
      Image(systemName: "arrowtriangle.right.fill")
        .scaleEffect(x: 0.5, y: 1)
        .rotationEffect(.degrees(divider.isCollapsed ? 0 : 90))
        .tabActionStyle(.icon, hovering: $hoveringCaret)
        .opacity(hovered || divider.isCollapsed ? 1 : 0.4)
        .animationWrapper(.interactiveSpring(), value: divider.isCollapsed)
    }
    .padding(.horizontal, Metrics.tabPadding)
    .frame(maxHeight: .infinity)
    .background {
      RoundedRectangle(cornerRadius: Metrics.tabActionCornerRadius, style: .continuous)
        .fill(hovered ? palette.frameHighlight : .clear)
        .padding(.vertical, 2)
    }
    .contentShape(Rectangle())
  }

  private func commitRename() {
    app.actions.renameDivider(divider, as: renameText)
    DispatchQueue.main.async { app.sidebar.renamingFolderItemID = nil }
  }

  private func cancelRename() {
    renameText = divider.name
    app.sidebar.renamingFolderItemID = nil
  }
}

/// An open folder without pages: "Drop pages here" on its card, dashed like a section's drop area, lit while a page is
/// over it.
struct FolderDropAreaRowView: View {
  let folder: PageFolder
  let card: SidebarRow.CardEdges
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    let lit = app.sidebar.tabDrag?.hoveredTarget == .folder(folder.id)
    Text("Drop pages here")
      .font(.system(size: 12, weight: .medium))
      .foregroundColor(palette.accent.highlighted(.mild))
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(PageDropOutline(color: palette.accent, isLit: lit))
      .padding(.vertical, 2)
      .padding(.leading, FolderMetrics.indent)
      .padding(.trailing, FolderMetrics.cardInset)
      .frame(height: Metrics.tabRowPitch)
      .background { FolderCardSlice(edges: card) }
      .contextMenu { FolderMenuContent(folder: folder) }
      .accessibilityIdentifier("folderDropArea.\(folder.id.uuidString)")
      .e2eFrame("folderDropArea.\(folder.id.uuidString)")
  }
}

/// A dragged folder's or divider's floating preview: its row card (icon and name), with the stack and its pages' count.
struct FolderDragPreviewView: View {
  @Environment(\.colorScheme) private var colorScheme
  let session: TabDragSession
  let title: String
  let icon: String?
  let fallback: String
  let width: CGFloat
  @Environment(Palette.self) private var palette
  @State private var showStack = false

  var body: some View {
    TabDragPreview(title: title, rowWidth: width, count: session.selectedTabs.count,
                   isOutsideWindow: false, showsStack: showStack) { size in
      FolderItemIcon(icon: icon, fallback: fallback, size: size)
    }
    .environment(\.colorScheme, palette.preferredColorScheme ?? colorScheme)
    .onAppear { DispatchQueue.main.async { withAppAnimation(.interactiveSpring()) { showStack = true } } }
  }
}

// MARK: - Menus

/// A folder's right-click menu and ⋯.
struct FolderMenuContent: View {
  let folder: PageFolder
  @Environment(AppState.self) private var app

  var body: some View {
    Button { app.actions.newPage(in: folder) } label: { Label("New Page in Folder", systemImage: "plus") }
    Button {
      let divider = app.actions.createDivider(in: folder)
      app.sidebar.renamingFolderItemID = divider.id
    } label: { Label("New Divider", systemImage: "minus") }
    Divider()
    Button { app.sidebar.renamingFolderItemID = folder.id } label: { Label("Rename", systemImage: "character.cursor.ibeam") }
    Button { app.sidebar.iconPickerItemID = folder.id } label: { Label("Change Icon…", systemImage: "face.smiling") }
    Button { app.actions.toggleCollapse(folder) } label: {
      Label(folder.isCollapsed ? "Open Folder" : "Close Folder", systemImage: folder.isCollapsed ? "chevron.down" : "chevron.right")
    }
    Divider()
    Button { app.actions.removeFolder(folder) } label: { Label("Remove Folder, Keep Pages", systemImage: "folder.badge.minus") }
    Button { app.actions.requestMarkFolderAsDone(folder) } label: { Label("Mark Folder as Done…", systemImage: "checkmark") }
  }
}

/// A divider's right-click menu.
struct DividerMenuContent: View {
  let divider: PageDivider
  let folder: PageFolder
  @Environment(AppState.self) private var app

  var body: some View {
    // Its folder now: a row kept after the divider was dragged into another folder may still name the one it left.
    Button { app.actions.newPage(in: divider.folder ?? folder, divider: divider) } label: {
      Label("New Page Under Divider", systemImage: "plus")
    }
    Divider()
    Button { app.sidebar.renamingFolderItemID = divider.id } label: { Label("Rename", systemImage: "character.cursor.ibeam") }
    Button { app.sidebar.iconPickerItemID = divider.id } label: { Label("Change Icon…", systemImage: "face.smiling") }
    Button { app.actions.toggleCollapse(divider) } label: {
      Label(divider.isCollapsed ? "Open Divider" : "Close Divider", systemImage: divider.isCollapsed ? "chevron.down" : "chevron.right")
    }
    Divider()
    Button { app.actions.removeDivider(divider) } label: { Label("Remove Divider", systemImage: "minus.circle") }
  }
}

/// The folder items of a Main page's menu: group it (or the selection) in a new folder, or a new divider inside its
/// folder; move it into a folder; take it out of one.
struct FolderPageMenuItems: View {
  let tab: BrowserTab
  /// The page, or the selection.
  let pages: [BrowserTab]
  @Environment(AppState.self) private var app

  var body: some View {
    // Folders in Quick too (Organize makes them there), not in Shared with me.
    if let workspace = tab.workspace, !workspace.isSharedWithMe, FolderLayout.isMain(tab) {
      let roots = pages.filter { $0.parent.map { !pages.contains($0) } ?? true }.filter(FolderLayout.isMain)
      let shared = app.actions.sharedFolder(of: roots)
      let current = FolderLayout.folder(of: tab)
      Divider()
      if roots.count > 1 {
        Button { group(roots) } label: {
          Label(shared != nil ? "New Divider with \(roots.count) Pages" : "New Folder with \(roots.count) Pages",
                systemImage: shared != nil ? "minus" : "folder.badge.plus")
        }
      } else if current != nil {
        Button {
          if let divider = app.actions.createDivider(above: tab) { app.sidebar.renamingFolderItemID = divider.id }
        } label: { Label("New Divider Above", systemImage: "minus") }
      } else {
        Button { group(roots) } label: { Label("Move to New Folder", systemImage: "folder.badge.plus") }
      }
      Menu {
        ForEach(shownFolders(workspace), id: \.id) { folder in
          if folder.dividers.isEmpty {
            Button(folder.displayName) { app.actions.move(roots, into: folder) }
          } else {
            Menu(folder.displayName) {
              Button("Top of Folder") { app.actions.move(roots, into: folder) }
              ForEach(folder.dividers, id: \.id) { divider in
                Button(divider.name.isEmpty ? "Divider" : divider.name) { app.actions.move(roots, into: folder, divider: divider) }
              }
            }
          }
        }
        if !workspace.folders.isEmpty { Divider() }
        Button("New Folder") { group(roots) }
      } label: {
        Label("Move to Folder", systemImage: "folder")
      }
      if roots.contains(where: { FolderLayout.folder(of: $0) != nil }) {
        Button { app.actions.takeOutOfFolder(roots) } label: { Label("Take Out of Folder", systemImage: "folder.badge.minus") }
      }
    }
  }

  private func shownFolders(_ workspace: Workspace) -> [PageFolder] {
    FolderLayout.entries(of: workspace).compactMap(\.folder)
  }

  /// A new folder (a divider inside one folder) holding the pages, its name ready to type.
  private func group(_ roots: [BrowserTab]) {
    var grouping: BrowserActions.FolderGrouping?
    if roots.count == 1, FolderLayout.folder(of: roots[0]) != nil {
      // "New Folder" for one page already in a folder: a divider above it there.
      grouping = app.actions.createDivider(above: roots[0]).map(BrowserActions.FolderGrouping.divider)
    } else {
      grouping = app.actions.group(roots)
    }
    switch grouping {
    case .folder(let folder)?: app.sidebar.renamingFolderItemID = folder.id
    case .divider(let divider)?: app.sidebar.renamingFolderItemID = divider.id
    case nil: break
    }
  }
}

// MARK: - Icon picker

/// A folder's or divider's icon: Emojis | Icons (the workspace icon picker's grids), and "Default".
struct FolderIconPicker: View {
  let selected: String?
  let onPick: (String?) -> Void
  @Environment(Palette.self) private var palette
  @State private var tab = 0
  @State private var query = ""

  var body: some View {
    VStack(spacing: 8) {
      HStack(spacing: 0) {
        ForEach(Array(["Emojis", "Icons"].enumerated()), id: \.offset) { i, title in
          Button { tab = i } label: {
            Text(title)
              .font(.headline.weight(.medium))
              .foregroundColor(tab == i ? palette.accent : .secondary)
              .frame(maxWidth: .infinity, minHeight: 28)
              .background { if tab == i { RoundedRectangle(cornerRadius: 5).fill(palette.accent.opacity(0.1)) } }
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }
        Button("Default") { onPick(nil) }
          .buttonStyle(.plain)
          .foregroundColor(.secondary)
          .padding(.horizontal, 8)
      }
      HStack(spacing: 5) {
        Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundColor(.secondary)
        TextField(tab == 0 ? "Search emojis by keyword" : "Search icons", text: $query).textFieldStyle(.plain)
      }
      .padding(6)
      .background(RoundedRectangle(cornerRadius: 5).fill(palette.background.highlighted(.low)))
      ScrollView {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(33), spacing: 1), count: 7), spacing: 1) {
          if tab == 0 {
            ForEach(EmojiCatalog.sections(matching: query).flatMap(\.items), id: \.self) { emoji in
              IconCell(value: emoji, isEmoji: true, selected: selected == emoji) { onPick(emoji) }
            }
          } else {
            ForEach(SymbolCatalog.symbols(matching: query), id: \.self) { name in
              IconCell(value: name, isEmoji: false, selected: selected == name) { onPick(name) }
            }
          }
        }
        .frame(width: 245)
      }
      .frame(height: 260)
    }
    .padding(12)
    .frame(width: 270)
  }
}

// MARK: - Right-click on the list's empty space

/// The list's empty space (below the pages, the New Page row, a section's label), right-clicked: "New Page", "New
/// Folder".
@MainActor
enum SidebarEmptySpaceMenu {
  static func make(app: AppState) -> NSMenu? {
    guard let workspace = app.currentWorkspace else { return nil }
    let menu = NSMenu()
    menu.addItem(ClosureMenuAction.item(title: "New Page", symbol: "plus") { [weak app] in
      app?.actions.newPage(inSide: false)
    })
    menu.addItem(ClosureMenuAction.item(title: "New Folder", symbol: "folder.badge.plus") { [weak app, weak workspace] in
      guard let app, let workspace, let folder = app.actions.createFolder(in: workspace) else { return }
      app.sidebar.renamingFolderItemID = folder.id
    })
    return menu
  }
}

/// An `NSMenuItem` running a closure: its target, kept alive by the item (a menu item's target is weak).
@MainActor
final class ClosureMenuAction: NSObject {
  private let handler: @MainActor () -> Void
  init(_ handler: @escaping @MainActor () -> Void) { self.handler = handler }
  @objc func run() { handler() }

  static func item(title: String, symbol: String? = nil, handler: @escaping @MainActor () -> Void) -> NSMenuItem {
    let action = ClosureMenuAction(handler)
    let item = NSMenuItem(title: title, action: #selector(run), keyEquivalent: "")
    item.target = action
    item.representedObject = action
    if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    return item
  }
}
