import CoreGraphics
import Foundation

/// The Workspaces sheet (`Modal.workspaceOverview`), a workspace viewer that pages can be dragged between: every open
/// workspace as a card with its pages, to find a page, jump to it, or drag it onto another workspace. This is what a
/// card lists, what a search leaves of it, and where a dragged page may go; the sheet draws it
/// (`WorkspaceOverviewModalView`).
///
/// A card lists its workspace as the sidebar does (Main with its folders and dividers, then Side), but
/// with everything open: a closed folder's pages and a page's collapsed subpages show, since the sheet is for seeing
/// every page. It reads the sidebar's state and never writes it.
@MainActor
public enum WorkspaceOverview {
  // MARK: Which workspaces, which pages

  /// The workspaces with a card, in the sidebar's order: the open ones. Quick has one, as a card like any other.
  public static func workspaces(in library: BrowserLibrary) -> [Workspace] {
    library.workspaces
  }

  /// A page the sheet counts and lists: open (not done and waiting for its undo), and not a New Page with nothing on it.
  public static func lists(_ tab: BrowserTab) -> Bool {
    !tab.liveState.pendingDeletion && !tab.isFreshNewPage
  }

  /// An incognito workspace's pages show only while an incognito workspace is the one shown (Lazy Search's rule: private
  /// browsing stays in private workspaces). Otherwise its card has its name and how many pages, nothing of them.
  public static func hidesPages(of workspace: Workspace, current: Workspace?) -> Bool {
    workspace.isPrivate && current?.isPrivate != true
  }

  // MARK: Cards

  public struct Row: Identifiable {
    public enum Kind {
      case page(BrowserTab)
      case folder(PageFolder, pages: Int)
      case divider(PageDivider)
      /// "Side".
      case label(TabListSection)
    }

    public let id: String
    public let kind: Kind
    public let section: TabListSection
    /// A subpage (one step in).
    public let isSubpage: Bool
    /// The folder its row sits in (a folder's own row too).
    public let folderID: UUID?
    /// Shown to place a match under it (a matching subpage's page), not a match itself.
    public let isContext: Bool

    public var page: BrowserTab? { if case .page(let tab) = kind { return tab } else { return nil } }
  }

  public struct Card: Identifiable {
    public let workspace: Workspace
    public let isCurrent: Bool
    /// An incognito workspace's pages are kept back (`hidesPages`).
    public let hidesPages: Bool
    /// Its pages (`lists`), whatever the search shows.
    public let pageCount: Int
    public let rows: [Row]

    public var id: UUID { workspace.id }
    /// The pages its rows show, top to bottom.
    public var pages: [BrowserTab] { rows.compactMap(\.page) }
  }

  /// The cards, in the sidebar's order. With a `query` (page title or address, or a workspace's name; case and accents
  /// don't count), only the cards with a match, each showing its matches: a matching subpage under its page, a match in
  /// a folder under the folder's name. A workspace matching by name shows all its pages.
  public static func cards(in library: BrowserLibrary, current: Workspace?, query: String = "") -> [Card] {
    workspaces(in: library).compactMap { card(for: $0, current: current, query: query) }
  }

  /// `workspace`'s card; nil when a `query` leaves nothing of it.
  public static func card(for workspace: Workspace, current: Workspace?, query: String = "") -> Card? {
    let query = Query(query)
    let listed = workspace.tabs.filter(lists)
    let isCurrent = workspace === current
    if hidesPages(of: workspace, current: current) {
      guard query.isEmpty || query.matches(workspace.displayTitle) else { return nil }
      return Card(workspace: workspace, isCurrent: isCurrent, hidesPages: true, pageCount: listed.count, rows: [])
    }
    // Its own name matches: all of it shows.
    let filter = query.isEmpty || query.matches(workspace.displayTitle) ? nil : query
    var rows: [Row] = []

    for entry in FolderLayout.entries(of: workspace, excluding: { !lists($0) }) {
      switch entry {
      case .page(let family):
        rows += pageRows(family.tabs, section: .main, folder: nil, filter: filter)
      case .folder(let folder, let sections):
        var inFolder: [Row] = []
        for section in sections {
          let pages = section.families.flatMap { pageRows($0.tabs, section: .main, folder: folder, filter: filter) }
          if let divider = section.divider, filter == nil || !pages.isEmpty {
            inFolder.append(Row(id: "divider.\(divider.id.uuidString)", kind: .divider(divider), section: .main, isSubpage: false,
                                folderID: folder.id, isContext: false))
          }
          inFolder += pages
        }
        guard filter == nil || !inFolder.isEmpty else { continue }
        let count = sections.reduce(0) { $0 + $1.families.count }
        rows.append(Row(id: "folder.\(folder.id.uuidString)", kind: .folder(folder, pages: count), section: .main, isSubpage: false,
                        folderID: folder.id, isContext: false))
        rows += inFolder
      }
    }

    let side = families(listed.filter(\.displayInSideView))
      .flatMap { pageRows($0, section: .side, folder: nil, filter: filter) }
    if !side.isEmpty {
      rows.append(Row(id: "label.side", kind: .label(.side), section: .side, isSubpage: false, folderID: nil, isContext: false))
      rows += side
    }

    guard filter == nil || rows.contains(where: { $0.page != nil }) else { return nil }
    return Card(workspace: workspace, isCurrent: isCurrent, hidesPages: false, pageCount: listed.count, rows: rows)
  }

  /// `list` (pages in order, each one's subpages after it) as pages with their subpages.
  private static func families(_ list: [BrowserTab]) -> [[BrowserTab]] {
    let members = Set(list.map(ObjectIdentifier.init))
    var out: [[BrowserTab]] = []
    for tab in list {
      if let parent = tab.parent, members.contains(ObjectIdentifier(parent)), !out.isEmpty {
        out[out.count - 1].append(tab)
      } else {
        out.append([tab])
      }
    }
    return out
  }

  /// A page and its subpages as rows. With a `filter`: the ones that match, a matching subpage's page kept over it.
  private static func pageRows(_ family: [BrowserTab], section: TabListSection, folder: PageFolder?, filter: Query?) -> [Row] {
    guard let root = family.first else { return [] }
    func row(_ tab: BrowserTab, isContext: Bool = false) -> Row {
      Row(id: tab.id.uuidString, kind: .page(tab), section: section, isSubpage: tab !== root, folderID: folder?.id, isContext: isContext)
    }
    guard let filter else { return family.map { row($0) } }
    let subpages = family.dropFirst().filter { matches($0, filter) }
    let rootMatches = matches(root, filter)
    guard rootMatches || !subpages.isEmpty else { return [] }
    return [row(root, isContext: !rootMatches)] + subpages.map { row($0) }
  }

  // MARK: Search

  /// A search: its words as typed, compared without case or accents.
  public struct Query {
    public let text: String
    public init(_ text: String) { self.text = text.trimmingCharacters(in: .whitespacesAndNewlines) }
    public var isEmpty: Bool { text.isEmpty }
    public func matches(_ string: String?) -> Bool {
      guard let string, !string.isEmpty else { return false }
      return string.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }
  }

  /// The row's title (a Dew Agent report's, else the page's), or its address.
  private static func matches(_ tab: BrowserTab, _ query: Query) -> Bool {
    query.matches(title(of: tab)) || query.matches(tab.url?.absoluteString)
  }

  /// A page's title on its row, as the sidebar shows it (a Dew Agent report's title first).
  public static func title(of tab: BrowserTab) -> String {
    tab.liveState.pageReport?.title ?? tab.titleForTabRow
  }

  // MARK: Moving a page

  public enum DropVerdict: Equatable, Sendable {
    case allowed
    /// Its own workspace: nothing to do.
    case sameWorkspace
    /// Pages don't cross between incognito and normal workspaces (`BrowserActions.canMove`).
    case incognitoBoundary
    /// "Shared with me" takes no pages (pages can leave it).
    case sharedWithMe
    /// The page can't be moved from here (closed meanwhile), or the workspace is gone (deleted, archived).
    case unavailable
  }

  /// A page that can be dragged, or moved from its menu: open in a workspace.
  public static func canMove(_ tab: BrowserTab) -> Bool {
    tab.workspace != nil && !tab.isApplet && !tab.liveState.pendingDeletion
  }

  /// Whether `tab` may be moved to `target`, looked up again when the page is dropped: the page or the workspace may
  /// have gone since the drag began (done on another Mac, archived).
  public static func verdict(moving tab: BrowserTab, to target: Workspace, in library: BrowserLibrary) -> DropVerdict {
    guard canMove(tab), let source = tab.workspace, library.workspaces.contains(source),
          library.workspaces.contains(target), target.archivedTimestamp == nil else { return .unavailable }
    if source === target { return .sameWorkspace }
    if tab.isPrivatePage != target.isPrivate { return .incognitoBoundary }
    // Quick takes pages (those without a home yet, 2026-11-16); Shared with me doesn't.
    if target.isSharedWithMe { return .sharedWithMe }
    return .allowed
  }

  /// The workspaces a page's menu offers ("Move to"), for a normal or an incognito page, in the sidebar's order: the
  /// ones with a card that `verdict` allows for such a page (its own is left out where the menu is built).
  public static func moveTargets(in library: BrowserLibrary, incognito: Bool) -> [Workspace] {
    workspaces(in: library).filter { $0.isPrivate == incognito && !$0.isSpecial }
  }

  /// The pages a move of `tab` takes: itself and its open subpages in the same part of the list (`BrowserActions.moveTab`
  /// leaves a split-screen subpage behind), in the list's order.
  public static func movingPages(_ tab: BrowserTab) -> [BrowserTab] {
    let subpages = tab.childTabs.filter { !$0.liveState.pendingDeletion && !$0.displayInSideView }
    guard let workspace = tab.workspace else { return [tab] + subpages }
    let order = Dictionary(workspace.tabs.enumerated().map { (ObjectIdentifier($0.element), $0.offset) }, uniquingKeysWith: { a, _ in a })
    return [tab] + subpages.sorted { (order[ObjectIdentifier($0)] ?? 0) < (order[ObjectIdentifier($1)] ?? 0) }
  }

  // MARK: The drag, in the sheet

  /// The card under the dragged page: the one whose frame holds `point` (frames and point in one coordinate space).
  public static func card(at point: CGPoint, frames: [UUID: CGRect]) -> UUID? {
    frames.first { $0.value.contains(point) }?.key
  }

  /// How close to the strip's side edges a held page scrolls it (a card at a time).
  public static let edgeScrollBand: CGFloat = 56
  /// How long the page is held there before the strip moves, and between two cards.
  public static let edgeScrollDelay: Double = 0.25
  public static let edgeScrollInterval: Double = 0.3

  /// Which way a page held at `x` scrolls the strip, between its `minX` and `maxX`: -1 toward its start, 1 toward its
  /// end, 0 in the middle.
  public static func edgeScrollDirection(at x: CGFloat, minX: CGFloat, maxX: CGFloat) -> Int {
    let band = min(edgeScrollBand, (maxX - minX) / 3)
    guard band > 0 else { return 0 }
    if x < minX + band { return -1 }
    if x > maxX - band { return 1 }
    return 0
  }

  /// The card the strip brings in next that way: toward its end, the first one (in `order`) not wholly in view on that
  /// side; toward its start, the last one. Nil at the strip's end. `frames`: the cards' frames, in `minX`/`maxX`'s space.
  public static func edgeScrollTarget(direction: Int, order: [UUID], frames: [UUID: CGRect], minX: CGFloat, maxX: CGFloat) -> UUID? {
    if direction > 0 { return order.first { id in frames[id].map { $0.maxX > maxX + 0.5 } ?? false } }
    if direction < 0 { return order.last { id in frames[id].map { $0.minX < minX - 0.5 } ?? false } }
    return nil
  }

  // MARK: Keys

  /// Where the keys start when no page is highlighted: the page the window's workspace shows, else its card's first
  /// page, else the sheet's first. `cards` names each shown page's card and `pages` the pages, in the sheet's order.
  public static func keyStart(cards: [UUID], pages: [UUID], current: UUID?, shown: UUID?) -> Int? {
    guard !pages.isEmpty, cards.count == pages.count else { return nil }
    if let current, let first = cards.firstIndex(of: current) {
      if let shown, let at = pages.indices.first(where: { cards[$0] == current && pages[$0] == shown }) { return at }
      return first
    }
    return 0
  }

  /// The page a key that changes card goes to, from the highlighted one at `at`: the next or previous card's first page
  /// (⇥ / ⇧⇥), or with `level` its page nearest the highlighted one's line (→ / ←). `cards` names each shown page's
  /// card, in the sheet's order (a card's pages together); `rows` is each page's line in its card's list, where folder
  /// names, dividers and labels have lines too (a page under a folder's name is a line lower than the first page of
  /// the card beside). Nil at the strip's end.
  public static func cardStep(from at: Int, cards: [UUID], rows: [Int], forward: Bool, level: Bool) -> Int? {
    guard cards.indices.contains(at), rows.count == cards.count else { return nil }
    let card = cards[at]
    let start = cards[..<at].lastIndex { $0 != card }.map { $0 + 1 } ?? 0
    let first: Int, end: Int
    if forward {
      guard let next = cards[at...].firstIndex(where: { $0 != card }) else { return nil }
      first = next
      end = cards[next...].firstIndex { $0 != cards[next] } ?? cards.count
    } else {
      guard start > 0, let before = cards.firstIndex(of: cards[start - 1]) else { return nil }
      first = before
      end = start
    }
    guard level else { return first }
    // The nearest line; of two as near, the upper one.
    return (first..<end).min { abs(rows[$0] - rows[at]) < abs(rows[$1] - rows[at]) }
  }
}
