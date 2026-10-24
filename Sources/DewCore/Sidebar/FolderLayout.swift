import Foundation

/// Folders in the Main section (`PageFolder`): which pages show in which folder, where everything shows, and keeping
/// `Workspace.tabs` in that order.
///
/// A Main page (a root, with its subpages) is in the folder it names (`BrowserTab.membership`) when that folder is its
/// workspace's; a divider the folder doesn't have counts as none (the folder's own pages). A folder shows where its first
/// page is, with all of its pages: its own first, then each divider's, in the folder's order. An empty one shows at its
/// anchor. Pages outside folders show where they are. Everything that moves pages keeps a folder's pages together in
/// `Workspace.tabs` (`normalize`), so that order is the order they show in; the rows group them whatever happens anyway.
@MainActor
public enum FolderLayout {
  // MARK: Membership

  /// The section a Main page shows in: its own page's (a subpage's parent's), when its folder is the workspace's.
  public static func membership(of tab: BrowserTab) -> FolderMembership? {
    let root = tab.parent ?? tab
    guard let workspace = root.workspace, isMain(root) else { return nil }
    return resolve(root.membership, in: workspace)
  }

  public static func folder(of tab: BrowserTab) -> PageFolder? {
    guard let m = membership(of: tab) else { return nil }
    return tab.workspace?.folder(withID: m.folderID)
  }

  public static func divider(of tab: BrowserTab) -> PageDivider? {
    guard let m = membership(of: tab), let id = m.dividerID else { return nil }
    return tab.workspace?.folder(withID: m.folderID)?.divider(withID: id)
  }

  /// `membership` as it shows in `workspace`: nil when the folder isn't the workspace's; the folder's own pages when the
  /// divider isn't the folder's.
  public static func resolve(_ membership: FolderMembership?, in workspace: Workspace) -> FolderMembership? {
    guard let membership, let folder = workspace.folder(withID: membership.folderID) else { return nil }
    return FolderMembership(folderID: folder.id, dividerID: membership.dividerID.flatMap { folder.divider(withID: $0)?.id })
  }

  /// Folders are in the Main section only (2026-10-24).
  public static func isMain(_ tab: BrowserTab) -> Bool { !tab.displayInSideView }

  // MARK: What shows where

  /// A page and its subpages, as listed.
  public struct Family {
    public var root: BrowserTab
    public var tabs: [BrowserTab]
    public init(root: BrowserTab, tabs: [BrowserTab]) {
      self.root = root
      self.tabs = tabs
    }
  }

  /// A folder's own pages (`divider` nil) or a divider's.
  public struct Section {
    public var divider: PageDivider?
    public var families: [Family]
    public init(divider: PageDivider?, families: [Family]) {
      self.divider = divider
      self.families = families
    }
    public func membership(in folder: PageFolder) -> FolderMembership { FolderMembership(folderID: folder.id, dividerID: divider?.id) }
  }

  /// One item of the Main section as it shows: a page outside folders, or a folder with its sections (its own pages,
  /// then each divider's; a folder without pages too).
  public enum Entry {
    case page(Family)
    case folder(PageFolder, sections: [Section])

    public var families: [Family] {
      switch self {
      case .page(let family): return [family]
      case .folder(_, let sections): return sections.flatMap(\.families)
      }
    }

    public var folder: PageFolder? { if case .folder(let f, _) = self { return f } else { return nil } }
  }

  /// `list` (Main pages in order, each page's subpages after it) as it shows. `isRoot` says which pages start a family
  /// (the dragged page may show as a page or a subpage, `SidebarRowsBuilder`); `membership` gives a family's section.
  public static func entries(_ list: [BrowserTab], folders: [PageFolder],
                             isRoot: ((BrowserTab) -> Bool)? = nil,
                             membership: (BrowserTab) -> FolderMembership?) -> [Entry] {
    var families: [Family] = []
    for tab in list {
      if isRoot?(tab) ?? (tab.parent == nil) || families.isEmpty {
        families.append(Family(root: tab, tabs: [tab]))
      } else {
        families[families.count - 1].tabs.append(tab)
      }
    }
    var byID: [UUID: PageFolder] = [:]
    for folder in folders where byID[folder.id] == nil { byID[folder.id] = folder }

    var entries: [Entry] = []
    var placeOf: [UUID: Int] = [:]
    var own: [UUID: [Family]] = [:]
    var underDivider: [UUID: [UUID: [Family]]] = [:]
    for family in families {
      guard let m = membership(family.root), let folder = byID[m.folderID] else {
        entries.append(.page(family))
        continue
      }
      if placeOf[folder.id] == nil {
        placeOf[folder.id] = entries.count
        entries.append(.folder(folder, sections: []))
      }
      if let d = m.dividerID, folder.divider(withID: d) != nil {
        underDivider[folder.id, default: [:]][d, default: []].append(family)
      } else {
        own[folder.id, default: []].append(family)
      }
    }
    func sections(_ folder: PageFolder) -> [Section] {
      [Section(divider: nil, families: own[folder.id] ?? [])]
        + folder.dividers.map { Section(divider: $0, families: underDivider[folder.id]?[$0.id] ?? []) }
    }
    for (id, index) in placeOf {
      guard let folder = byID[id] else { continue }
      entries[index] = .folder(folder, sections: sections(folder))
    }

    // Folders without pages, at their anchors (in the folders' order where several share a place).
    let empty = folders.filter { placeOf[$0.id] == nil && byID[$0.id] === $0 }
    guard !empty.isEmpty else { return entries }
    func index(holding id: UUID?) -> Int? {
      guard let id else { return nil }
      return entries.firstIndex { $0.families.contains { $0.root.id == id } }
    }
    var placed: [Int: [Entry]] = [:]
    for folder in empty {
      // A page under it and none above it (`normalize`'s anchor at the top): the top while that page is away.
      let top = folder.anchor.before != nil && folder.anchor.after == nil
      let at = index(holding: folder.anchor.before) ?? index(holding: folder.anchor.after).map { $0 + 1 } ?? (top ? 0 : entries.count)
      placed[at, default: []].append(.folder(folder, sections: sections(folder)))
    }
    var out: [Entry] = []
    out.reserveCapacity(entries.count + empty.count)
    for (i, entry) in entries.enumerated() {
      out += placed[i] ?? []
      out.append(entry)
    }
    out += placed[entries.count] ?? []
    return out
  }

  /// `workspace`'s Main pages as they show.
  public static func entries(of workspace: Workspace, excluding excluded: (BrowserTab) -> Bool = { _ in false }) -> [Entry] {
    entries(workspace.tabs.filter { isMain($0) && !excluded($0) }, folders: workspace.folders,
            membership: { resolve($0.membership, in: workspace) })
  }

  /// The Main pages as they show, top to bottom (subpages after their page). Without `hidden`, the pages of a collapsed
  /// folder or divider are left out, but `keeping` (the page shown, which peeks out of its closed folder).
  public static func shownOrder(of workspace: Workspace, hidden: Bool = true, keeping: BrowserTab? = nil) -> [BrowserTab] {
    var out: [BrowserTab] = []
    for entry in entries(of: workspace) {
      switch entry {
      case .page(let family):
        out += family.tabs
      case .folder(let folder, let sections):
        for section in sections {
          let closed = folder.isCollapsed || section.divider?.isCollapsed == true
          for family in section.families {
            if !hidden || !closed {
              out += family.tabs
            } else if let keeping, family.tabs.contains(keeping) {
              out.append(keeping)
            }
          }
        }
      }
    }
    return out
  }

  /// The folder's pages (subpages too), top to bottom.
  public static func pages(in folder: PageFolder) -> [BrowserTab] {
    guard let workspace = folder.workspace else { return [] }
    for entry in entries(of: workspace) where entry.folder === folder { return entry.families.flatMap(\.tabs) }
    return []
  }

  /// The folder's pages (not subpages), top to bottom.
  public static func rootPages(in folder: PageFolder) -> [BrowserTab] {
    pages(in: folder).filter { $0.parent == nil }
  }

  /// The divider's pages (subpages too), top to bottom.
  public static func pages(under divider: PageDivider) -> [BrowserTab] {
    guard let folder = divider.folder, let workspace = folder.workspace else { return [] }
    for entry in entries(of: workspace) {
      guard case .folder(let f, let sections) = entry, f === folder else { continue }
      return sections.first { $0.divider === divider }?.families.flatMap(\.tabs) ?? []
    }
    return []
  }

  // MARK: Places between pages

  /// A gap between the Main pages as they show: the dragged pages land there, in `membership`.
  public struct Gap: Equatable {
    /// The page right under the gap (it goes above it), or nil: under the last Main page.
    public var below: BrowserTab?
    /// The last Main page (subpage included) when there's nothing under the gap; nil when Main has no pages.
    public var last: BrowserTab?
    public var membership: FolderMembership?

    public static func == (a: Gap, b: Gap) -> Bool { a.below === b.below && a.last === b.last && a.membership == b.membership }
  }

  /// The top (`atEnd` false) or the end of a folder's section (`divider` nil: its own pages), leaving out `excluded`
  /// (the dragged pages). The end of a section is the top of the next one; a folder without pages has its gap where it
  /// shows.
  public static func gap(in folder: PageFolder, divider: PageDivider?, atEnd: Bool,
                         excluding excluded: (BrowserTab) -> Bool = { _ in false }) -> Gap? {
    guard let workspace = folder.workspace else { return nil }
    let entries = entries(of: workspace, excluding: excluded)
    let flat = entries.flatMap(\.families)
    guard let place = entries.firstIndex(where: { $0.folder === folder }), case .folder(_, let sections) = entries[place] else {
      return nil
    }
    let target = sections.firstIndex { $0.divider === divider } ?? 0
    let before = entries[..<place].reduce(0) { $0 + $1.families.count }
    let upTo = sections.prefix(atEnd ? target + 1 : target).reduce(0) { $0 + $1.families.count }
    let index = before + upTo
    let membership = FolderMembership(folderID: folder.id, dividerID: sections[target].divider?.id)
    return Gap(below: flat[safe: index]?.root, last: index < flat.count ? nil : flat.last?.tabs.last, membership: membership)
  }

  /// The gap `slot` stands for as the list shows (`excluding` the dragged pages): above its page when it's above it and
  /// it's no subpage, else above the page after it and its subpages, else after the last page; nil when its page is a
  /// dragged one. A folder or divider dropped there in a folder splits the slot's section at `below` when it's in it.
  public static func gap(at slot: DropSlot, excluding excluded: (BrowserTab) -> Bool) -> Gap? {
    guard let workspace = slot.tab.workspace else { return nil }
    let families = entries(of: workspace, excluding: excluded).flatMap(\.families)
    guard let i = families.firstIndex(where: { $0.tabs.contains { $0 === slot.tab } }) else { return nil }
    let below = slot.above && families[i].root === slot.tab ? families[i] : families[safe: i + 1]
    return Gap(below: below?.root, last: below == nil ? families.last?.tabs.last : nil, membership: slot.membership)
  }

  /// Right above the folder, outside it (`excluding` the dragged pages).
  public static func gap(above folder: PageFolder, excluding excluded: (BrowserTab) -> Bool = { _ in false }) -> Gap? {
    guard var gap = gap(in: folder, divider: nil, atEnd: false, excluding: excluded) else { return nil }
    gap.membership = nil
    return gap
  }

  /// The page row right above `slot` in the Main section as it shows (`excluding` the dragged pages): the one a page
  /// dropped there indented becomes a subpage of. Nil when it isn't in the slot's section (a page can't be indented into
  /// another folder or divider, or out of one).
  public static func pageAbove(_ tab: BrowserTab, above: Bool, membership: FolderMembership?,
                               excluding excluded: (BrowserTab) -> Bool) -> BrowserTab? {
    guard let workspace = tab.workspace, isMain(tab) else { return nil }
    if !above { return tab }
    var previous: BrowserTab?
    for entry in entries(of: workspace, excluding: excluded) {
      for family in entry.families {
        for t in family.tabs {
          if t === tab {
            guard let previous, sectionKey(previous, in: workspace) == membership.map(SectionKey.init) else { return nil }
            return previous
          }
          previous = t
        }
      }
    }
    return nil
  }

  private struct SectionKey: Equatable {
    var folderID: UUID
    var dividerID: UUID?
    init(_ m: FolderMembership) {
      folderID = m.folderID
      dividerID = m.dividerID
    }
  }

  private static func sectionKey(_ tab: BrowserTab, in workspace: Workspace) -> SectionKey? {
    resolve((tab.parent ?? tab).membership, in: workspace).map(SectionKey.init)
  }

  // MARK: Keeping the order

  /// Puts each folder's pages together in `Workspace.tabs` where they show (its own, then each divider's), leaving every
  /// other page in its place, and notes where each folder is (its anchor, for when it's emptied, or loses the page it
  /// was placed by while empty).
  public static func normalize(_ workspace: Workspace) {
    guard !workspace.folders.isEmpty else { return }
    let entries = entries(of: workspace)
    let desired = entries.flatMap(\.families)
    var array = workspace.tabs
    if array.filter(isMain) != desired.flatMap(\.tabs) {
      var previousLast: BrowserTab?
      for family in desired {
        let start = previousLast.flatMap { last in array.firstIndex { $0 === last }.map { $0 + 1 } } ?? 0
        let nextMain = array[start...].first(where: isMain)
        if nextMain !== family.root {
          let moving = Set(family.tabs.map(ObjectIdentifier.init))
          array.removeAll { moving.contains(ObjectIdentifier($0)) }
          let at = previousLast.flatMap { last in array.firstIndex { $0 === last }.map { $0 + 1 } }
            ?? array.firstIndex(where: isMain) ?? array.count
          array.insert(contentsOf: family.tabs, at: at)
        }
        previousLast = family.tabs.last
      }
      workspace.reorderTabs(array)
    }
    // Anchors: the pages around each folder, where it shows.
    for (i, entry) in entries.enumerated() {
      guard let folder = entry.folder else { continue }
      folder.setAnchor(FolderAnchor(before: entries[(i + 1)...].first { !$0.families.isEmpty }?.families.first?.root.id,
                                    after: entries[..<i].last { !$0.families.isEmpty }?.families.last?.root.id))
    }
  }

  /// Load / cloud repair: memberships of folders the workspace doesn't have, or dividers their folder doesn't have, are
  /// dropped, subpages take their parent's, and the order is normalized.
  public static func repair(_ workspace: Workspace) {
    for tab in workspace.tabs {
      if let parent = tab.parent {
        if tab.membership != parent.membership { tab.setMembership(parent.membership) }
        continue
      }
      let resolved = resolve(tab.membership, in: workspace)
      if resolved != tab.membership { tab.setMembership(resolved) }
    }
    normalize(workspace)
  }

  // MARK: Keyboard moves

  /// What moving a Main page one place up or down does around folders (nil: an ordinary move among its neighbours).
  public enum Move: Equatable {
    /// It changes section where it is: into the folder or divider above or below, or out of it.
    case join(FolderMembership?)
    /// It jumps over a closed folder.
    case jump(over: PageFolder, up: Bool)
  }

  /// A page's move up (or down) at a folder's edge: the first page of a divider goes to the section above, the first of a
  /// folder out above it; a page under an open (or empty) folder goes into it, at its end; over a closed one it jumps.
  /// Subpages move among their siblings as before (nil).
  public static func move(_ tab: BrowserTab, up: Bool) -> Move? {
    guard tab.parent == nil, let workspace = tab.workspace, isMain(tab) else { return nil }
    let entries = entries(of: workspace)
    guard let at = entries.firstIndex(where: { $0.families.contains { $0.root === tab } }) else { return nil }
    switch entries[at] {
    case .folder(let folder, let sections):
      guard let s = sections.firstIndex(where: { $0.families.contains { $0.root === tab } }) else { return nil }
      let families = sections[s].families
      let edge = up ? families.first?.root === tab : families.last?.root === tab
      guard edge else { return nil }
      let next = up ? s - 1 : s + 1
      guard sections.indices.contains(next) else { return .join(nil) }
      return .join(sections[next].membership(in: folder))
    case .page:
      guard let neighbour = entries[safe: up ? at - 1 : at + 1], case .folder(let folder, let sections) = neighbour else { return nil }
      if folder.isCollapsed && sections.contains(where: { !$0.families.isEmpty }) { return .jump(over: folder, up: up) }
      // Up: at the end of the folder (its last section); down: at its top (its own pages).
      return .join((up ? sections.last : sections.first)?.membership(in: folder) ?? FolderMembership(folderID: folder.id))
    }
  }
}
