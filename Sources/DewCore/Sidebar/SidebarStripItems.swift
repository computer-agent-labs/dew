import Foundation

/// What the sidebar's strip shows for a workspace (`SidebarPlacement.top`; docs/sidebar-placement.md,
/// B's "families"): one even pill per page with its subpages and one per folder, the nesting in drop-downs. In the
/// list's order: the pinned pages first as icons (the Pinned section), then Main's pages and folders as they show in the
/// list, then the Side section's pages. A folder's pill stands where its first page is (or its anchor, without pages,
/// at Main's end); its pages and dividers are in its drop-down.
public enum SidebarStripItem: Identifiable, Equatable {
  /// A pinned page, shown as its icon only (the Pinned section's), and its subpages (in its drop-down).
  case pinned(BrowserTab, subpages: [BrowserTab])
  /// A Main page and its subpages (a pill; its subpages in its drop-down).
  case page(BrowserTab, subpages: [BrowserTab])
  /// A folder of Main pages with its dividers and runs of loose pages in their displayed order (2026-12-07).
  case folder(PageFolder, sections: [FolderLayout.Section])
  /// A Side (split screen) page and its subpages, after the strip's "Side" label.
  case side(BrowserTab, subpages: [BrowserTab])

  public var id: UUID {
    switch self {
    case .pinned(let tab, _), .page(let tab, _), .side(let tab, _): return tab.id
    case .folder(let folder, _): return folder.id
    }
  }

  /// The root page for a single-page item; nil for a folder.
  public var rootPage: BrowserTab? {
    switch self {
    case .page(let tab, _), .side(let tab, _), .pinned(let tab, _): return tab
    case .folder: return nil
    }
  }

  /// Every page the item holds, its own first.
  public var pages: [BrowserTab] {
    switch self {
    case .pinned(let tab, let subs), .page(let tab, let subs), .side(let tab, let subs): return [tab] + subs
    case .folder(_, let sections): return sections.flatMap { $0.families.flatMap(\.tabs) }
    }
  }

  /// The pages its drop-down lists (subpages, or a folder's pages): none for a page without subpages.
  public var hasDropDown: Bool {
    switch self {
    case .pinned(_, let subs), .page(_, let subs), .side(_, let subs): return !subs.isEmpty
    case .folder: return true
    }
  }

  public static func == (a: Self, b: Self) -> Bool {
    switch (a, b) {
    case (.pinned(let x, let s), .pinned(let y, let t)), (.page(let x, let s), .page(let y, let t)),
         (.side(let x, let s), .side(let y, let t)):
      return x === y && s.elementsEqual(t, by: ===)
    case (.folder(let f, let left), .folder(let g, let right)):
      return f === g && left.elementsEqual(right) { a, b in
        a.divider === b.divider && a.families.elementsEqual(b.families) { $0.tabs.elementsEqual($1.tabs, by: ===) }
      }
    default: return false
    }
  }
}

@MainActor
public enum SidebarStripItems {
  /// The strip's items for `workspace`, in the list's order (`FolderLayout.entries`: a folder where its first page is, an
  /// empty one at its anchor).
  public static func items(for workspace: Workspace) -> [SidebarStripItem] {
    var items: [SidebarStripItem] = []
    var pinned: [SidebarStripItem] = []
    for entry in FolderLayout.entries(of: workspace) {
      switch entry {
      case .page(let family):
        let subpages = family.tabs.filter { $0 !== family.root }
        // A pinned page is its icon at the strip's start; its subpages are in its drop-down and the ☰ list.
        if PinnedSection.contains(family.root) {
          pinned.append(.pinned(family.root, subpages: subpages))
        } else {
          items.append(.page(family.root, subpages: subpages))
        }
      case .folder(let folder, let sections):
        let item = SidebarStripItem.folder(folder, sections: sections)
        // A pinned folder is the Pinned section's, before its line, as in the list (still a folder's pill and drawer).
        if PinnedSection.isPinned(folder) {
          pinned.append(item)
        } else {
          items.append(item)
        }
      }
    }
    let side = workspace.secondaryTabs
    var sideChildren: [ObjectIdentifier: [BrowserTab]] = [:]
    for tab in side {
      if let parent = tab.parent {
        sideChildren[ObjectIdentifier(parent), default: []].append(tab)
      }
    }
    for tab in side where tab.parent == nil {
      items.append(.side(tab, subpages: sideChildren[ObjectIdentifier(tab)] ?? []))
    }
    return pinned + items
  }

}

extension SidebarStripItem {
  /// In the Pinned section, before the strip's line: a pinned page, or a pinned folder (`PinnedSection.isPinned`).
  @MainActor public var inPinnedSection: Bool {
    switch self {
    case .pinned: return true
    case .folder(let folder, _): return PinnedSection.isPinned(folder)
    case .page, .side: return false
    }
  }
}

@MainActor
extension SidebarStripItems {
  /// The item holding `tab` (the one its pill stands for), if any.
  public static func item(holding tab: BrowserTab, in items: [SidebarStripItem]) -> SidebarStripItem? {
    items.first { $0.pages.contains { $0 === tab } }
  }

  /// The width of the selected pill and the width of every other pill in `room` points, without allocating an array of
  /// `count` elements.
  public static func pillWidthPair(count: Int, hasSelected: Bool, room: CGFloat, ideal: CGFloat = 180, least: CGFloat = 112,
                                   icon: CGFloat = 36, spacing: CGFloat = 4, cap: CGFloat? = nil) -> (selected: CGFloat, even: CGFloat) {
    guard count > 0 else { return (least, least) }
    let top = max(icon, min(ideal, cap ?? ideal))
    let gaps = spacing * CGFloat(count - 1)
    let even = ((room - gaps) / CGFloat(count)).rounded(.down)
    guard even < least, hasSelected, count > 1 else {
      let width = max(icon, min(top, even))
      return (width, width)
    }
    let shown = min(top, least)
    let others = max(icon, min(top, ((room - gaps - shown) / CGFloat(count - 1)).rounded(.down)))
    return (shown, others)
  }

  /// The pills' widths in `room` points, as Chrome's and Safari's tabs shrink: each as wide as `ideal`, all shrinking
  /// evenly as pages come; under `least` the shown pill keeps `least` and the others go on shrinking evenly, down to
  /// their icon (`icon` wide). Only past that does the caller scroll. `cap` (a pill closed under the pointer,
  /// `StripPills.heldWidth`) keeps them from growing until the pointer leaves, so the next pill's ✕ stays under it.
  /// `count` pills, `selected` the shown one's index (if any), `spacing` between them.
  public static func pillWidths(count: Int, selected: Int?, room: CGFloat, ideal: CGFloat = 180, least: CGFloat = 112,
                                icon: CGFloat = 36, spacing: CGFloat = 4, cap: CGFloat? = nil) -> [CGFloat] {
    guard count > 0 else { return [] }
    let pair = pillWidthPair(count: count, hasSelected: selected != nil, room: room, ideal: ideal, least: least,
                             icon: icon, spacing: spacing, cap: cap)
    guard let selected, pair.selected != pair.even else { return Array(repeating: pair.even, count: count) }
    return (0..<count).map { $0 == selected ? pair.selected : pair.even }
  }
}

/// Pure viewport-window range selection and recycling helpers for virtualized strip rows (horizontal pills and the
/// vertical All Pages list). Given monotonically non-decreasing `[min, max]` spans (including zero-extent lifted slots
/// sitting between neighbors), finds the contiguous index range intersecting `[visibleMin - overscan, visibleMax + overscan]`
/// in O(log N) via binary search.
public enum SidebarStripViewport {
  public struct Span: Equatable, Sendable {
    public var min: CGFloat
    public var max: CGFloat

    public init(min: CGFloat, max: CGFloat) {
      self.min = min
      self.max = max
    }
  }

  public static func visibleRange(in spans: [Span], visibleMin: CGFloat, visibleMax: CGFloat,
                                  overscan: CGFloat = 0) -> Range<Int> {
    guard !spans.isEmpty else { return 0..<0 }
    let loBound = visibleMin - overscan
    let hiBound = visibleMax + overscan
    guard hiBound >= loBound else { return 0..<0 }
    // First index where span.max >= loBound
    var lo = 0
    var hi = spans.count
    while lo < hi {
      let mid = (lo + hi) >> 1
      if spans[mid].max < loBound { lo = mid + 1 } else { hi = mid }
    }
    let start = lo
    guard start < spans.count else { return spans.count..<spans.count }
    // First index where span.min > hiBound
    lo = start
    hi = spans.count
    while lo < hi {
      let mid = (lo + hi) >> 1
      if spans[mid].min <= hiBound { lo = mid + 1 } else { hi = mid }
    }
    return start..<lo
  }

  /// Mounted IDs outside `keepRange` and not in `pinned` that are eligible for recycling into the reuse pool.
  public static func recyclableIDs(mountedIDs: some Sequence<UUID>, indexByID: [UUID: Int],
                                   keepRange: Range<Int>, pinned: Set<UUID>) -> [UUID] {
    var out: [UUID] = []
    for id in mountedIDs {
      guard !pinned.contains(id) else { continue }
      if let idx = indexByID[id], keepRange.contains(idx) { continue }
      out.append(id)
    }
    return out
  }

  /// Target count of pre-warmed pooled views bounded by `cap` and the unmounted remainder.
  public static func prewarmTarget(total: Int, mounted: Int, cap: Int) -> Int {
    min(max(0, cap), max(0, total - mounted))
  }
}

/// Selection snapshot pushed to affected `StripPill` views in O(1) so off-selection pills don't observe
/// `primaryTab`/`secondaryTab` independently.
public struct SidebarStripSelection: Equatable {
  public var primaryID: ObjectIdentifier?
  public var secondaryID: ObjectIdentifier?
  public weak var primaryTab: BrowserTab?
  public weak var secondaryTab: BrowserTab?
  public var splitShowsSide = false
  public var focusedOnSecondary = false
  public var renamingTabID: UUID?
  public var renamingFolderItemID: UUID?
  public var iconPickerItemID: UUID?

  public init(primaryTab: BrowserTab? = nil, secondaryTab: BrowserTab? = nil,
              splitShowsSide: Bool = false, focusedOnSecondary: Bool = false,
              renamingTabID: UUID? = nil, renamingFolderItemID: UUID? = nil,
              iconPickerItemID: UUID? = nil) {
    self.primaryID = primaryTab.map(ObjectIdentifier.init)
    self.secondaryID = secondaryTab.map(ObjectIdentifier.init)
    self.primaryTab = primaryTab
    self.secondaryTab = secondaryTab
    self.splitShowsSide = splitShowsSide
    self.focusedOnSecondary = focusedOnSecondary
    self.renamingTabID = renamingTabID
    self.renamingFolderItemID = renamingFolderItemID
    self.iconPickerItemID = iconPickerItemID
  }

  public static func == (a: Self, b: Self) -> Bool {
    a.primaryID == b.primaryID && a.secondaryID == b.secondaryID
      && a.splitShowsSide == b.splitShowsSide && a.focusedOnSecondary == b.focusedOnSecondary
      && a.renamingTabID == b.renamingTabID && a.renamingFolderItemID == b.renamingFolderItemID
      && a.iconPickerItemID == b.iconPickerItemID
  }

  /// Entries holding `primaryTab` or `secondaryTab` (matching the strip's shown-pill width rule).
  public func shownEntryIDs(pageToEntryID: [ObjectIdentifier: UUID]) -> Set<UUID> {
    var ids = Set<UUID>()
    if let p = primaryID, let id = pageToEntryID[p] { ids.insert(id) }
    if let s = secondaryID, let id = pageToEntryID[s] { ids.insert(id) }
    return ids
  }

  /// Entries whose pill look or side-half highlight depends on this selection.
  @MainActor
  public func affectedEntryIDs(pageToEntryID: [ObjectIdentifier: UUID], hasEntry: (UUID) -> Bool) -> Set<UUID> {
    var ids = shownEntryIDs(pageToEntryID: pageToEntryID)
    if let attachedTo = secondaryTab?.attachedToID, hasEntry(attachedTo) { ids.insert(attachedTo) }
    return ids
  }

  /// Resolves `(shownPage, sideLit)` for one strip entry from this selection snapshot.
  @MainActor
  public func pillState(for entry: StripRowEntry, pageToEntryID: [ObjectIdentifier: UUID]) -> (shownPage: BrowserTab?, sideLit: Bool) {
    let primaryMatches = primaryID.map { pageToEntryID[$0] == entry.id } ?? false
    let secondaryMatches = secondaryID.map { pageToEntryID[$0] == entry.id } ?? false
    let shownPage: BrowserTab?
    if primaryMatches && secondaryMatches {
      shownPage = entry.pages.first { $0 === primaryTab || $0 === secondaryTab }
    } else if primaryMatches {
      shownPage = primaryTab
    } else if secondaryMatches {
      shownPage = secondaryTab
    } else {
      shownPage = nil
    }
    var sideLit = false
    if splitShowsSide, focusedOnSecondary, let secondary = secondaryTab,
       case .item(let item) = entry.kind, let page = item.rootPage, !page.displayInSideView,
       let side = page.workspace?.attachedSide(of: page), side === secondary {
      sideLit = true
    }
    return (shownPage, sideLit)
  }
}
