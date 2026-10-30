import Foundation

/// One row of the sidebar tab list (data source of the list view).
public struct SidebarRow: Identifiable, Equatable {
  public enum Kind: Equatable {
    /// Section divider ("Main", "Side", "Snoozed").
    case header(TabListSection)
    /// A page row. `section` is where it is rendered (the dragged row may be projected into another section).
    case tab(BrowserTab, section: TabListSection)
    /// "New Page" / "New Side Page" button (also a drop target: append to the end). `nil` = empty workspace button.
    case createPage(TabListSection?)
    /// "Drop a page here …" area shown while dragging or when a section is empty. An empty Side section's is the size of
    /// Main's during a drag, and once Main fills the list it sits on the list's bottom edge with the split screen's icon
    /// above its text (`SideSectionPlacement`).
    case emptyDropArea(TabListSection)
    /// A folder of Main pages (`PageFolder`): its pages follow it on a card, unless it's closed.
    case folder(PageFolder)
    /// A divider in a folder (`PageDivider`): its pages follow it, unless it's closed. Dragged by its row, it shows where
    /// it lands, outside folders too (no card there).
    case divider(PageDivider, folder: PageFolder)
    /// An open folder without pages: "Drop pages here" on its card (a drop target: into the folder).
    case folderDropArea(PageFolder)

    public static func == (a: Kind, b: Kind) -> Bool {
      switch (a, b) {
      case (.header(let x), .header(let y)): return x == y
      case (.tab(let t, let s), .tab(let u, let r)): return t === u && s == r
      case (.createPage(let x), .createPage(let y)): return x == y
      case (.emptyDropArea(let x), .emptyDropArea(let y)): return x == y
      case (.folder(let f), .folder(let g)): return f === g
      case (.divider(let d, let f), .divider(let e, let g)): return d === e && f === g
      case (.folderDropArea(let f), .folderDropArea(let g)): return f === g
      default: return false
      }
    }
  }

  /// Cheap stable identity (no string building per rebuild). Tab rows are keyed by (tab id, section): moving
  /// between sections is a new identity. Folder rows by the
  /// folder's id, divider rows by the divider's.
  public struct RowID: Hashable, Sendable, CustomStringConvertible {
    public enum Kind: UInt8, Sendable { case header, tab, create, empty, folder, divider, folderEmpty }
    public var kind: Kind
    /// The page's, folder's or divider's id.
    public var tabID: UUID?
    public var section: TabListSection?
    public var description: String {
      switch kind {
      case .header: return "header.\(section?.rawValue ?? "")"
      case .tab: return "tab.\(tabID?.uuidString ?? "").\(section?.rawValue ?? "")"
      case .create: return "create.\(section?.rawValue ?? "empty")"
      case .empty: return "empty.\(section?.rawValue ?? "")"
      case .folder: return "folder.\(tabID?.uuidString ?? "")"
      case .divider: return "divider.\(tabID?.uuidString ?? "")"
      case .folderEmpty: return "folderEmpty.\(tabID?.uuidString ?? "")"
      }
    }
  }

  /// A row on a folder's card (its pages, dividers and drop area): which ends of the card it draws. Not part of the
  /// row's identity: a row keeps its view when a page comes or goes next to it (`TabListController` re-reads it).
  public struct CardEdges: Hashable, Sendable {
    public var top: Bool
    public var bottom: Bool
    /// The card's tint shows: not under the page peeking out of a closed folder, which is only indented
    /// (the tint only while the folder is open).
    public var tinted: Bool
    /// The row is a divider's or one of its pages (a divider is a box of pages, 2026-10-30); the box's first row
    /// (the divider's) and its last: where its box rounds (`DividerBoxMark`).
    public var inDivider: Bool
    public var dividerStart: Bool
    public var dividerEnd: Bool
    public init(top: Bool, bottom: Bool, tinted: Bool = true, inDivider: Bool = false, dividerStart: Bool = false,
                dividerEnd: Bool = false) {
      self.top = top
      self.bottom = bottom
      self.tinted = tinted
      self.inDivider = inDivider
      self.dividerStart = dividerStart
      self.dividerEnd = dividerEnd
    }
  }

  public var kind: Kind
  public var id: RowID
  /// Set on the rows of a folder's card.
  public var card: CardEdges?

  public init(kind: Kind, card: CardEdges? = nil) {
    self.kind = kind
    self.card = card
    switch kind {
    case .header(let s): id = RowID(kind: .header, tabID: nil, section: s)
    case .tab(let t, let s): id = RowID(kind: .tab, tabID: t.id, section: s)
    case .createPage(let s): id = RowID(kind: .create, tabID: nil, section: s)
    case .emptyDropArea(let s): id = RowID(kind: .empty, tabID: nil, section: s)
    case .folder(let f): id = RowID(kind: .folder, tabID: f.id, section: .main)
    case .divider(let d, _): id = RowID(kind: .divider, tabID: d.id, section: .main)
    case .folderDropArea(let f): id = RowID(kind: .folderEmpty, tabID: f.id, section: .main)
    }
  }

  /// Readable identity for tests / logs ("header.main", "tab.<uuid>.side", "create.empty", "empty.side", "folder.<uuid>").
  public var debugID: String { id.description }

  public var tab: BrowserTab? { if case .tab(let t, _) = kind { return t } else { return nil } }

  /// On a folder's card: pages, dividers and the empty folder's drop area, indented one step.
  public var isInFolder: Bool { card != nil }

  public static func == (a: SidebarRow, b: SidebarRow) -> Bool { a.id == b.id }
}

/// Builds the visible rows for a workspace, applying the drag projection.
@MainActor
public enum SidebarRowsBuilder {
  /// Everything the rows depend on in the MODEL (the section lists with collapsed sub-pages removed). A drag never
  /// mutates the model, so the list keeps one `Base` for a whole drag and only re-projects it per move. The folders'
  /// names, pages and closed state are read when the rows are made (`rows(from:drag:)`), which the list observes too.
  public struct Base {
    public var primary: [BrowserTab] = []
    public var secondary: [BrowserTab] = []
    public var hasPrimaryTabs = false
    public var hasSecondaryTabs = false
    /// The Main section's folders (`PageFolder`).
    public var folders: [PageFolder] = []
    public weak var workspace: Workspace?
  }

  public static func base(for workspace: Workspace) -> Base {
    var base = Base()
    base.workspace = workspace
    func expanded(_ list: [BrowserTab]) -> [BrowserTab] { list.filter { $0.parent?.collapseChildren != true } }
    let primary = workspace.primaryTabs
    let secondary = workspace.secondaryTabs
    base.primary = expanded(primary)
    base.secondary = expanded(secondary)
    base.hasPrimaryTabs = !primary.isEmpty
    base.hasSecondaryTabs = !secondary.isEmpty
    base.folders = workspace.folders
    return base
  }

  public static func rows(for workspace: Workspace, drag: TabDragSession?) -> [SidebarRow] {
    rows(from: base(for: workspace), drag: drag)
  }

  /// The rows of `base` with the drag projection applied (reads only the drag session, and the folders).
  public static func rows(from base: Base, drag: TabDragSession?) -> [SidebarRow] {
    let dragging = drag != nil

    func project(_ list: [BrowserTab], _ section: TabListSection) -> [BrowserTab] {
      guard let drag else { return list }
      var out: [BrowserTab] = []
      out.reserveCapacity(list.count + 1)
      let position = drag.draggedPosition
      // With no slot the dragged page is in its place, except while its own section's empty area is the target: the area
      // is there because the page was shown elsewhere, and putting the page back would take the area (and the rows under
      // it) from under the pointer, the target flipping at each move. The same while the pointer is on that section's
      // label standing for Main's end (`keptEmpty`).
      let inPlace = position == nil && drag.hoveredTarget != .emptyArea(section) && drag.keptEmpty != section
      for tab in list {
        // A slot on a dragged page itself (no other page to place them by, `TabDragSession.intoEnd`): the page shown there.
        if let pos = position, pos.tab === tab, drag.isSelected(tab) {
          out.append(drag.draggingTab)
          continue
        }
        let visible = !drag.isSelected(tab) || (inPlace && tab === drag.draggingTab)
        guard visible else { continue }
        if let pos = position, pos.tab === tab {
          if pos.above { out.append(drag.draggingTab); out.append(tab) } else { out.append(tab); out.append(drag.draggingTab) }
          continue
        }
        out.append(tab)
      }
      return out
    }

    var rows: [SidebarRow] = []
    let primary = project(base.primary, .main)
    let secondary = project(base.secondary, .side)
    let mainRows = self.mainRows(primary, base: base, drag: drag)

    // Not while a page is dragged: Main's header and drop area stand for an empty Main then, and a row at the top that
    // comes and goes with the page's slot moved every row under the pointer (the targets flipping at each move).
    if mainRows.isEmpty && !dragging {
      rows.append(.init(kind: .createPage(nil)))
    }
    let hasMain = base.hasPrimaryTabs || !base.folders.isEmpty
    if (base.hasSecondaryTabs && hasMain) || dragging {
      rows.append(.init(kind: .header(.main)))
    }
    if mainRows.isEmpty && dragging { rows.append(.init(kind: .emptyDropArea(.main))) }
    rows += mainRows
    if !mainRows.isEmpty { rows.append(.init(kind: .createPage(.main))) }

    // The Side section as Main: while a page is dragged an empty Side section shows its drop area (growing to fit the
    // split screen's icon over Main's last pages once Main fills the list, `SideSectionPlacement`), and one with pages
    // shows where the page lands among them, its invisible New Side Page row the end of the section.
    if !secondary.isEmpty || dragging {
      rows.append(.init(kind: .header(.side)))
      if secondary.isEmpty && dragging { rows.append(.init(kind: .emptyDropArea(.side))) }
      rows += secondary.map { .init(kind: .tab($0, section: .side)) }
      if !secondary.isEmpty { rows.append(.init(kind: .createPage(.side))) }
    }
    return rows
  }

  /// The Main section's rows: pages outside folders where they are, each folder with its card (`FolderLayout.entries`).
  /// A closed folder (or divider) shows only the page shown in the main pane, peeking out (Arc). The dragged page shows in
  /// the section of its slot, as a subpage of the row above when it's indented.
  static func mainRows(_ primary: [BrowserTab], base: Base, drag: TabDragSession?) -> [SidebarRow] {
    guard !base.folders.isEmpty, let workspace = base.workspace else {
      return primary.map { .init(kind: .tab($0, section: .main)) }
    }
    let dragged = drag?.draggedPosition != nil ? drag?.draggingTab : nil
    // A dragged folder or divider shows as its row where its first page lands, its pages hidden
    // (`TabDragSession.draggedFolder`, `draggedDivider`).
    let draggedFolder = drag?.draggedFolder
    let draggedDivider = drag?.draggedDivider
    let folders = draggedFolder.map { moving in base.folders.filter { $0 !== moving } } ?? base.folders
    func kind(_ tab: BrowserTab) -> SidebarRow.Kind {
      if tab === drag?.draggingTab {
        if let draggedFolder { return .folder(draggedFolder) }
        if let draggedDivider, let folder = draggedDivider.folder { return .divider(draggedDivider, folder: folder) }
      }
      return .tab(tab, section: .main)
    }
    let entries = FolderLayout.entries(
      primary, folders: folders,
      isRoot: { tab in
        if let dragged, tab === dragged { return !(drag?.draggedIsSubTab ?? tab.isSubTab) }
        return tab.parent == nil
      },
      membership: { root in
        if let dragged, root === dragged { return drag?.draggedPosition?.membership }
        return FolderLayout.resolve(root.membership, in: workspace)
      })
    // Only read with a closed folder or divider: page switches don't rebuild the rows otherwise.
    let anyClosed = folders.contains { $0.isCollapsed || $0.dividers.contains(where: \.isCollapsed) }
    let shown = anyClosed ? workspace.primaryTab : nil

    var rows: [SidebarRow] = []
    for entry in entries {
      switch entry {
      case .page(let family):
        rows += family.tabs.map { .init(kind: kind($0)) }
      case .folder(let folder, let sections):
        rows.append(.init(kind: .folder(folder)))
        var card: [SidebarRow.Kind] = []
        /// The card's rows of each divider (its row and its pages shown).
        var boxes: [Range<Int>] = []
        func pages(_ families: [FolderLayout.Family], closed: Bool) {
          for family in families {
            if !closed {
              card += family.tabs.map(kind)
            } else if family.root === dragged {
              // The dragged page (or folder) shows where it lands, a closed section's end too (only its own row).
              card.append(kind(family.root))
            } else if let shown, family.tabs.contains(shown) {
              card.append(.tab(shown, section: .main))
            }
          }
        }
        if folder.isCollapsed {
          pages(sections.flatMap(\.families), closed: true)
        } else {
          for section in sections {
            if let divider = section.divider {
              // The dragged divider's row is its first page's: here until the drag has a slot, then where that is.
              guard divider !== draggedDivider else {
                pages(section.families, closed: false)
                continue
              }
              let start = card.count
              card.append(.divider(divider, folder: folder))
              pages(section.families, closed: divider.isCollapsed)
              boxes.append(start..<card.count)
            } else {
              pages(section.families, closed: false)
            }
          }
          // Without pages, or none but the dragged one's when it had none (the area stays under the pointer then; a page
          // picked up from it doesn't bring it).
          if sections.allSatisfy({ $0.families.isEmpty })
              || sections.allSatisfy({ $0.families.allSatisfy { $0.root === dragged } }) && FolderLayout.pages(in: folder).isEmpty {
            // "Drop pages here" first, above any dividers it has.
            card.insert(.folderDropArea(folder), at: 0)
            boxes = boxes.map { $0.lowerBound + 1..<$0.upperBound + 1 }
          }
        }
        for (i, kind) in card.enumerated() {
          let box = boxes.first { $0.contains(i) }
          rows.append(.init(kind: kind, card: .init(top: i == 0, bottom: i == card.count - 1, tinted: !folder.isCollapsed,
                                                    inDivider: box != nil, dividerStart: box?.first == i, dividerEnd: box?.last == i)))
        }
      }
    }
    return rows
  }

  /// The index of the Side section's header in `rows`: from there on the rows are the Side section's
  /// (`SideSectionPlacement`), or nil without one.
  public static func sideSectionStart(in rows: [SidebarRow]) -> Int? {
    rows.firstIndex { if case .header(.side) = $0.kind { return true } else { return false } }
  }
}

/// Where the Side section sits in the tab list (pinned at mark 8, with the window's height split in ten). It follows
/// the Main section, right under its last row as before. Once Main reaches the bottom of the list, the Side section
/// sits on the list's bottom edge, as tall as its pages, and grows up as pages are added until it reaches 70 % of the
/// window's height. Main scrolls above it, and past the mark the Side section scrolls on its own. While a page is
/// dragged an empty Side section shows its drop area, the size of Main's, and only once Main fills the list does it
/// grow over Main's pages: on the list's bottom edge, as tall as the split screen's icon and its text need, not up to
/// the mark. A Side section with pages shows no drop area, as Main.
public enum SideSectionPlacement {
  /// The highest the Side section grows under a long Main, as a fraction of the window's height from its top edge: the
  /// top of the eighth tenth (mark 8, 791 pt in a 1130 pt window).
  public static let markFractionOfWindow: CGFloat = 0.7
  /// Room the Main section keeps above a Side section stopped at the mark in a short window: two rows.
  public static let minimumMainHeight: CGFloat = 80
  /// Room the Side section keeps at the bottom of a short list: its header and one row.
  public static let minimumSideHeight: CGFloat = 74
  /// The room a grown drop area adds above its text for the split screen's icon (`EmptyTabsDropAreaView`): the 24 pt
  /// symbol and the 10 pt under it. Its top then lands on the intended line.
  public static let dropAreaIconRoom: CGFloat = 34

  /// The Side section's top, from the list's top edge.
  /// - Parameters:
  ///   - mainHeight: the rows above the Side header (Shared and Main), laid out in full.
  ///   - sideHeight: the Side section's rows, laid out in full; with its drop area, the height its text needs.
  ///   - dragging: a page is dragged and the Side section shows its drop area (it's empty). Once Main fills the list
  ///     (`dropAreaGrows`), the drop area is `dropAreaIconRoom` taller.
  ///   - listTop: the list's top edge, from the window's top edge.
  ///   - listHeight: the list's height.
  ///   - windowHeight: the window's height.
  public static func top(mainHeight: CGFloat, sideHeight: CGFloat, dragging: Bool = false, listTop: CGFloat,
                         listHeight: CGFloat, windowHeight: CGFloat) -> CGFloat {
    let grows = dragging && dropAreaGrows(mainHeight: mainHeight, sideHeight: sideHeight, listHeight: listHeight)
    return top(under: mainHeight, mainHeight: mainHeight, sideHeight: sideHeight, grows: grows, listTop: listTop,
               listHeight: listHeight, windowHeight: windowHeight)
  }

  /// The Side section's top while its drop area is the target, where it stays (`TabListController.placeSideSection`):
  /// `current`, raised only once the list shrinks under it (a shorter window, the Update ready card) as far as `top`
  /// would put the section as it is, grown or not: on the bottom edge, no higher than the mark (a held grown section 790 pt into a 936 pt list lost its icon, then its outline's bottom, to the card's 49 pt).
  /// - Parameters:
  ///   - current: where the section is.
  ///   - grows: whether its drop area grew (`dropAreaGrows`) when the hold began.
  ///   - mainHeight, sideHeight, listTop, listHeight, windowHeight: as `top`.
  public static func heldTop(current: CGFloat, mainHeight: CGFloat, sideHeight: CGFloat, grows: Bool, listTop: CGFloat,
                             listHeight: CGFloat, windowHeight: CGFloat) -> CGFloat {
    top(under: current, mainHeight: mainHeight, sideHeight: sideHeight, grows: grows, listTop: listTop,
        listHeight: listHeight, windowHeight: windowHeight)
  }

  /// The Side section's top no lower than `limit` (Main's rows, or where a held section is).
  private static func top(under limit: CGFloat, mainHeight: CGFloat, sideHeight: CGFloat, grows: Bool, listTop: CGFloat,
                          listHeight: CGFloat, windowHeight: CGFloat) -> CGFloat {
    let mark = windowHeight * markFractionOfWindow - listTop
    // As tall as its rows, on the list's bottom edge, and no taller than down from the mark; a growing drop area makes
    // room for the icon above its text.
    let fitted = max(mark, listHeight - sideHeight - (grows ? dropAreaIconRoom : 0))
    let top = min(limit, max(fitted, min(mainHeight, minimumMainHeight)))
    return max(0, min(top, listHeight - minimumSideHeight))
  }

  /// Whether the empty Side section's drop area grows over Main's pages during a drag, to fit the split screen's icon
  /// above its text on the list's bottom edge: only once Main fills the list, so the section with its drop area doesn't
  /// fit under Main's rows. In a shorter workspace the section stays right under Main and its drop area is the height
  /// its text needs, like Main's.
  /// - Parameters:
  ///   - mainHeight: the rows above the Side header (Shared and Main), laid out in full.
  ///   - sideHeight: the Side section's rows, with its drop area the height its text needs.
  ///   - listHeight: the list's height.
  public static func dropAreaGrows(mainHeight: CGFloat, sideHeight: CGFloat, listHeight: CGFloat) -> Bool {
    mainHeight + sideHeight > listHeight
  }

  /// The height of a grown drop area (`dropAreaGrows`): the rest of the section's room under its header (`others`), its
  /// text and icon on the bottom edge, less when the mark stops it in a short window, and never less than it needs for
  /// its text (`natural`).
  public static func dropAreaHeight(natural: CGFloat, sideHeight: CGFloat, others: CGFloat) -> CGFloat {
    max(natural, (sideHeight - others).rounded(.down))
  }
}

/// The "New Page" rows that stick to the bottom of the list (the button at the bottom of the list
/// shouldn't go off screen). Like a pinned section footer: a long
/// section keeps its New Page row on the list's bottom edge while the section runs past it, and the row is in its own
/// place once the section's end is in view. A section that starts near the bottom edge carries the row right under its
/// header, and its pages come out from behind the row as the list scrolls.
public enum StickyCreatePageRow {
  /// A section's New Page row and the first row of that section below its header (a page or a drop area).
  public struct Anchor: Equatable, Sendable {
    public var section: TabListSection
    public var row: Int
    /// `row` itself when the section has nothing above its New Page row.
    public var contentRow: Int
  }

  /// The main and side New Page rows of `rows`, top to bottom (not the empty workspace's, which is the only row).
  public static func anchors(in rows: [SidebarRow]) -> [Anchor] {
    var anchors: [Anchor] = []
    for (i, row) in rows.enumerated() {
      guard case .createPage(let section?) = row.kind else { continue }
      var start = i
      while start > 0, belongs(rows[start - 1], to: section) { start -= 1 }
      anchors.append(Anchor(section: section, row: i, contentRow: start))
    }
    return anchors
  }

  private static func belongs(_ row: SidebarRow, to section: TabListSection) -> Bool {
    switch row.kind {
    case .tab(_, let s), .emptyDropArea(let s): return s == section
    case .folder, .divider, .folderDropArea: return section == .main
    case .header, .createPage: return false
    }
  }

  /// Where the New Page row's top goes in the list (from the list's visible top edge), or nil while it's in its place.
  /// - Parameters:
  ///   - naturalTop: the row's top where the list lays it out, from the visible top edge (more than `viewport` when it
  ///     is scrolled out at the bottom, negative when it's scrolled past at the top).
  ///   - contentTop: the top of the section's `contentRow`, from the same edge: the row never goes above it.
  ///   - height: the row's.
  ///   - viewport: the list's visible height.
  public static func pinnedTop(naturalTop: CGFloat, contentTop: CGFloat, height: CGFloat, viewport: CGFloat) -> CGFloat? {
    let bottom = viewport - height
    // The whole row is in view (or scrolled past at the top), or the list is too short to give it a place.
    guard bottom > 0, naturalTop > bottom + 0.5 else { return nil }
    let top = max(contentTop, bottom)
    // The section starts below the bottom edge (or the row is the section's only one).
    return top < min(naturalTop, viewport) - 0.5 ? top : nil
  }
}

/// A section's label stays on the top edge of its part of the list while its pages scroll under it (
/// scrolled away, the Main and Side labels went missing), as section headers do on the iPhone: the next section's
/// label, coming up, pushes it out.
public enum StickySectionHeader {
  /// The label shown on the part's top edge: header row `index`, its top from that edge (negative while the next label
  /// pushes it out).
  public struct Pin: Equatable, Sendable {
    public var index: Int
    public var top: CGFloat
    public init(index: Int, top: CGFloat) {
      self.index = index
      self.top = top
    }
  }

  /// The label to pin, or nil while the top section's label is in its place (or there's none).
  /// - Parameters:
  ///   - headers: the part's header rows, top to bottom: their index and their top in the part's rows.
  ///   - height: a header row's height.
  ///   - offset: how far the part is scrolled (the rows' y on its top edge).
  public static func pin(headers: [(index: Int, top: CGFloat)], height: CGFloat, offset: CGFloat) -> Pin? {
    // The last label whose row has gone past the top edge: its section is the one at the top.
    guard let current = headers.last(where: { $0.top < offset - 0.5 }) else { return nil }
    let next = headers.first { $0.top > current.top }
    let top = next.map { min(0, $0.top - offset - height) } ?? 0
    return top > -height ? Pin(index: current.index, top: top) : nil
  }
}
