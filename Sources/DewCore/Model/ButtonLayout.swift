import Foundation

/// "Your buttons": which buttons the top bar's right-hand cluster, the title bar (the
/// page's title pill) and the sidebar's top row (after the window's buttons)
/// show, in what order. The person adds a button for any command-bar command (up to `maxOwnButtons(in:)` in each place),
/// hides built-in ones, moves any of them along or between the places, and puts a space between two buttons to group
/// them, by hand (in the bars themselves: "Customize Buttons") or, later, through a tweak, which sets this
/// same value. Back and forward stay at the title bar's left, the sidebar button at the sidebar row's left: the sidebar
/// can always be brought back.
///
/// Removing a button never removes its command or its shortcut. The buttons that only show when they apply (Picture in
/// Picture, passwords, translate) aren't in the layout: they keep coming and going as before, next to Copy link
/// (`TitleBarPill`). A button in the layout can still be hidden by a rule: downloads with no downloads, Dew Agent while Ask
/// Dew Agent is off (Settings › AI), a command whose row the command bar doesn't offer now. Hidden by a rule isn't removed:
/// the button comes back when the rule allows it. A command that can't run here (one of the person's own that's off, for
/// another workspace, or an AI one with Ask Dew off) doesn't count toward `maxOwnButtons` either.
///
/// Stored as a list of tokens per place plus the built-ins the person removed (`removed`), so a built-in a later build
/// adds shows up in its default place instead of reading as removed, and tokens and lists this build doesn't know (a
/// newer build's, synced from another Mac) are kept as they are and not drawn.
public struct ButtonLayout: Hashable, Sendable {
  public enum Place: String, CaseIterable, Sendable {
    // In this order a built-in found in two places stays in the first.
    case topBar, titleBar, sidebar

    public var title: String {
      switch self {
      case .topBar: return "Top bar"
      case .titleBar: return "Title bar"
      case .sidebar: return "Sidebar"
      }
    }
  }

  public enum BuiltIn: String, CaseIterable, Sendable {
    case focusMode, dewAgent, downloads, splitScreen
    /// Back and forward, at the title bar's left (never moved: the others are at its right).
    case backForward
    /// Shown while the pointer is over the title bar (in the top bar, always).
    case reload
    case copyLink
    /// Shows and hides the sidebar, at the sidebar row's left (never moved or hidden: the sidebar could be lost).
    case sidebarToggle
    case lazySearch

    /// Where it is by default (and goes back to when put back). The sidebar's row: the sidebar button, Ask Dew and Lazy
    /// Search (Dew Agent just left of Lazy Search).
    public var defaultPlace: Place {
      switch self {
      case .focusMode, .downloads, .splitScreen: return .topBar
      case .backForward, .reload, .copyLink: return .titleBar
      case .sidebarToggle, .dewAgent, .lazySearch: return .sidebar
      }
    }

    /// Back and forward stay at the title bar's left, the sidebar button at the sidebar row's left; the others go
    /// anywhere in any place.
    public var movable: Bool { self != .backForward && self != .sidebarToggle }

    /// The sidebar button can't be hidden (nothing else shows a hidden docked sidebar with the mouse).
    public var removable: Bool { self != .sidebarToggle }

    public var title: String {
      switch self {
      case .focusMode: return "Focus mode"
      case .dewAgent: return "Ask Dew"
      case .downloads: return "Downloads"
      case .splitScreen: return "Side page"
      case .backForward: return "Back and forward"
      case .reload: return "Reload"
      case .copyLink: return "Copy link"
      case .sidebarToggle: return "Sidebar"
      case .lazySearch: return "Lazy Search"
      }
    }

    /// Its glyph in the editor.
    public var icon: IconSpec {
      switch self {
      case .focusMode: return .symbol("circle.circle")
      case .dewAgent: return .custom("dew.sparkle")
      case .downloads: return .symbol("arrow.down.circle")
      case .splitScreen: return .symbol("sidebar.right")
      case .backForward: return .symbol("chevron.left")
      case .reload: return .symbol("arrow.clockwise")
      case .copyLink: return .symbol("link")
      case .sidebarToggle: return .symbol("sidebar.left")
      case .lazySearch: return .symbol("magnifyingglass")
      }
    }

    /// The command it runs (away from its own place, and from a "…" list) and whose shortcut it shows.
    public var command: CommandID {
      switch self {
      case .focusMode: return .focusMode
      case .dewAgent: return .toggleAssistant
      case .downloads: return .toggleDownloadsManager
      case .splitScreen: return .toggleRightPanel
      case .backForward: return .goBack
      case .reload: return .reloadPage
      case .copyLink: return .copyLinkMainPage
      case .sidebarToggle: return .toggleLeftPanel
      case .lazySearch: return .lazySearch
      }
    }
  }

  /// One button in a place.
  public enum Item: Hashable, Sendable {
    case builtIn(BuiltIn)
    /// A command-bar command, by its id (`CommandID`): its row's icon and title, its shortcut in the tooltip.
    case command(CommandID)
    /// A gap about a button wide, between two buttons (as many as wanted): groups them. Numbered so each one in the
    /// layout is its own (renumbered in order after every change); `Item.newSpace` is one not placed yet.
    case space(Int)
    /// A token this build doesn't know (a newer build's): kept, not drawn.
    case unknown(String)

    public static let commandPrefix = "command:"
    static let spaceToken = "space"
    /// The panel's Space, dragged in: not in the layout yet.
    public static let newSpace = Item.space(-1)

    public var token: String {
      switch self {
      case .builtIn(let b): return b.rawValue
      case .command(let id): return Self.commandPrefix + id.rawValue
      case .space: return Self.spaceToken
      case .unknown(let s): return s
      }
    }

    /// A name for views and frames, distinct for each space.
    public var id: String {
      if case .space(let n) = self { return "\(Self.spaceToken)\(n)" }
      return token
    }

    public var isSpace: Bool {
      if case .space = self { return true }
      return false
    }

    public init(token: String) {
      if token == Self.spaceToken {
        self = .space(0)
      } else if let b = BuiltIn(rawValue: token) {
        self = .builtIn(b)
      } else if token.hasPrefix(Self.commandPrefix), token.count > Self.commandPrefix.count {
        self = .command(CommandID(String(token.dropFirst(Self.commandPrefix.count))))
      } else {
        self = .unknown(token)
      }
    }

    /// What the button runs from a list (the "…" of `ButtonFit`): a built-in's command, or the person's own.
    public var command: CommandID? {
      switch self {
      case .builtIn(let b): return b.command
      case .command(let id): return id
      case .space, .unknown: return nil
      }
    }

    /// A command the person added; `maxOwnButtons` counts these (the ones that can run here: `Counting`) when one is
    /// added or moved. Not a built-in, a space, or a newer build's token (kept as it is, never counted or cut: this build
    /// doesn't know what it is).
    public var isOwn: Bool {
      if case .command = self { return true }
      return false
    }
  }

  /// Buttons the person may add to each bar: up to 4 in each.
  public static let maxOwnButtons = 4
  /// The sidebar's row shares its width with the window's buttons and the sidebar's own (about 75 pt left at the
  /// sidebar's narrowest): 3 of the person's own, the rest folding into its "…" when it's narrow.
  public static let maxOwnSidebarButtons = 3

  public static func maxOwnButtons(in place: Place) -> Int { place == .sidebar ? maxOwnSidebarButtons : maxOwnButtons }

  /// Built-ins this place doesn't have (an earlier dev build put the clean-up and the Command Line in the sidebar's
  /// row; Clear is on the workspace's row now and ⌘ in Lazy Search), and the person's own buttons for commands
  /// that are gone (Snooze, Reminders): dropped as a layout is read, never kept as a newer build's
  /// token or put back.
  static let retiredTokens: Set<String> = ["cleanUp", "commandLine", "command:snoozeMainPage", "command:snoozeSidePage",
                                           "command:toggleSnoozedTabs", "command:createTodoMain", "command:createTodoSide",
                                           "command:toggleTodos"]

  /// Which of the person's own buttons count toward `maxOwnButtons`: the ones whose command can run here. One that's off,
  /// for another workspace, or an AI one with Ask Dew off is hidden and doesn't take a place.
  public typealias Counting = (CommandID) -> Bool

  /// Why a button can't go where it was dropped.
  public enum Refusal: Equatable, Sendable {
    /// That place has `maxOwnButtons(in:)` of the person's own already.
    case full(Place)
    /// Back and forward stay at the title bar's left, the sidebar button at the sidebar row's left.
    case fixed(BuiltIn)
    /// A space goes between two buttons: not first, last, or next to another space.
    case edge
    /// A command's button is in one place at most: it's in that one already.
    case already(Place)
  }

  public private(set) var topBar: [Item]
  public private(set) var titleBar: [Item]
  public private(set) var sidebar: [Item]
  /// Built-ins the person took away, by raw value (a newer build's names kept as they are).
  public private(set) var removed: [String]
  /// Lists a newer build stores that this one doesn't know: kept as they are.
  public private(set) var otherLists: [String: [String]] = [:]

  /// The default buttons: focus mode, downloads, side page; back / forward, reload, copy link; the sidebar button, Ask
  /// Dew Agent and Lazy Search.
  public static let standard = ButtonLayout(topBar: defaults(.topBar), titleBar: defaults(.titleBar), sidebar: defaults(.sidebar), removed: [])

  private static func defaults(_ place: Place) -> [Item] { BuiltIn.allCases.filter { $0.defaultPlace == place }.map(Item.builtIn) }

  /// `sidebar` empty: its built-ins in their default order (a layout from before the sidebar's row was a place).
  public init(topBar: [Item], titleBar: [Item], sidebar: [Item] = [], removed: [String] = []) {
    self.topBar = topBar
    self.titleBar = titleBar
    self.sidebar = sidebar
    self.removed = removed
    normalize()
  }

  public func items(_ place: Place) -> [Item] {
    switch place {
    case .topBar: return topBar
    case .titleBar: return titleBar
    case .sidebar: return sidebar
    }
  }

  /// Whether a built-in is out, in any place.
  public func contains(_ builtIn: BuiltIn) -> Bool { place(of: builtIn) != nil }

  /// The place a built-in is in; nil, hidden.
  public func place(of builtIn: BuiltIn) -> Place? { Place.allCases.first { items($0).contains(.builtIn(builtIn)) } }

  /// The person's own buttons in `place` that take a place (`counting`).
  public func ownCount(_ place: Place, counting: Counting = { _ in true }) -> Int {
    items(place).filter { if case .command(let id) = $0 { return counting(id) } else { return false } }.count
  }

  public func canAdd(to place: Place, counting: Counting = { _ in true }) -> Bool {
    ownCount(place, counting: counting) < Self.maxOwnButtons(in: place)
  }

  /// The built-ins the person hid (the panel's Hidden), to put back.
  public var hiddenBuiltIns: [BuiltIn] { BuiltIn.allCases.filter { removed.contains($0.rawValue) } }

  public var isStandard: Bool { self == Self.standard }

  // MARK: Changes

  /// Adds a command's button at the end of a place; false when it's full or the command is already there.
  @discardableResult
  public mutating func add(_ command: CommandID, to place: Place, counting: Counting = { _ in true }) -> Bool {
    let item = Item.command(command)
    guard canAdd(to: place, counting: counting), !Place.allCases.contains(where: { items($0).contains(item) }) else { return false }
    update(place) { $0.append(item) }
    return true
  }

  /// A command's buttons, wherever they are (its tweak was deleted: `BrowserLibrary.removeTweak`).
  public mutating func removeCommand(_ command: CommandID) {
    for place in Place.allCases { update(place) { $0.removeAll { $0 == .command(command) } } }
    normalize()
  }

  /// Puts a removed built-in back in its default place.
  public mutating func restore(_ builtIn: BuiltIn) {
    removed.removeAll { $0 == builtIn.rawValue }
    normalize()
  }

  public mutating func remove(_ item: Item, from place: Place) {
    if case .builtIn(let b) = item, !b.removable { return }
    update(place) { $0.removeAll { $0 == item } }
    if case .builtIn(let b) = item, !removed.contains(b.rawValue) { removed.append(b.rawValue) }
    normalize()
  }

  /// Moves `item` into `place`, just before `before` (nil: at the end), from wherever it was (another place, the same
  /// one, or hidden; a space from the panel is `Item.newSpace`). A command dropped where it already is just moves;
  /// one moved from another place leaves it. Nil when done; else why it can't go there, and nothing changes.
  @discardableResult
  public mutating func place(_ item: Item, in place: Place, before: Item? = nil, from source: Place? = nil,
                             counting: Counting = { _ in true }) -> Refusal? {
    if case .builtIn(let b) = item, !b.movable { return .fixed(b) }
    // Added from outside the places (the editor's panel) while it's in one already: one button per command.
    if item.isOwn, source == nil, let other = Place.allCases.first(where: { $0 != place && items($0).contains(item) }) {
      return .already(other)
    }
    if case .command(let id) = item, counting(id), !items(place).contains(item), !canAdd(to: place, counting: counting) {
      return .full(place)
    }
    if item.isSpace {
      // Between two buttons: not at either end of the place's movable ones, nor next to another space.
      let list = items(place).filter { $0 != item }
      let index = before.flatMap { list.firstIndex(of: $0) } ?? list.endIndex
      let first = list.firstIndex { !Self.isFixed($0) } ?? list.endIndex
      if index <= first || index >= list.endIndex || list[index].isSpace || list[index - 1].isSpace { return .edge }
    }
    if let source, source != place { update(source) { $0.removeAll { $0 == item } } }
    if case .builtIn(let b) = item { removed.removeAll { $0 == b.rawValue } }
    // A built-in and a command each in one place.
    if !item.isSpace { for other in Place.allCases { update(other) { $0.removeAll { $0 == item } } } }
    update(place) { list in
      list.removeAll { $0 == item }
      let index = before.flatMap { list.firstIndex(of: $0) } ?? list.endIndex
      list.insert(item, at: index)
    }
    normalize()
    return nil
  }

  /// One step along its place, for VoiceOver's Move left / Move right (the fixed buttons and a newer build's tokens are
  /// stepped over); false at the place's end.
  @discardableResult
  public mutating func step(_ item: Item, in place: Place, by delta: Int) -> Bool {
    let listed = items(place).filter { if case .unknown = $0 { return false }; return !Self.isFixed($0) }
    guard let i = listed.firstIndex(of: item), listed.indices.contains(i + delta) else { return false }
    let before: Item? = delta < 0 ? listed[i - 1] : (listed.indices.contains(i + 2) ? listed[i + 2] : nil)
    return self.place(item, in: place, before: before) == nil
  }

  private mutating func update(_ place: Place, _ change: (inout [Item]) -> Void) {
    switch place {
    case .topBar: change(&topBar)
    case .titleBar: change(&titleBar)
    case .sidebar: change(&sidebar)
    }
  }

  /// Back and forward, and the sidebar button: drawn at their place's left whatever their place in the list.
  static func isFixed(_ item: Item) -> Bool {
    if case .builtIn(let b) = item { return !b.movable }
    return false
  }

  /// One of each per place, each built-in in one place only (the first's copy wins, `Place`'s order) and the fixed ones
  /// in their own place only, first; removed ones out (never the sidebar button), missing ones (neither out nor removed:
  /// a built-in this layout predates) back in their default place, unless a newer build keeps it in a list of its own
  /// (`otherLists`). Spaces only between two buttons (`spacedOut`), numbered in order. Nothing else is cut: the limits
  /// (`maxOwnButtons(in:)`) hold when a button is added or moved (`add`, `place`), so a layout another build or a tweak
  /// wrote, with more of the person's own or a newer build's tokens, is kept as it is and goes back up as it came.
  private mutating func normalize() {
    var removedSet = Set<String>()
    removed = removed.filter { BuiltIn(rawValue: $0)?.removable != false && !Self.retiredTokens.contains($0) && removedSet.insert($0).inserted }
    numberSpaces()
    var placed = Set(otherLists.values.joined().compactMap { BuiltIn(rawValue: $0) }.filter(\.removable))
    // A command's button in one place only (the first's copy wins, as a built-in's).
    var commands = Set<CommandID>()
    for place in Place.allCases {
      var seen = Set<Item>()
      let list = items(place).filter { item in
        guard seen.insert(item).inserted else { return false }
        switch item {
        case .builtIn(let b):
          guard !removedSet.contains(b.rawValue), b.movable || place == b.defaultPlace else { return false }
          return placed.insert(b).inserted
        case .command(let id):
          return commands.insert(id).inserted
        case .space, .unknown:
          return true
        }
      }
      update(place) { $0 = list }
    }
    for place in Place.allCases {
      var list = items(place)
      let defaults = BuiltIn.allCases.filter { $0.defaultPlace == place }
      for (index, b) in defaults.enumerated() where !removedSet.contains(b.rawValue) && !placed.contains(b) {
        // After the nearest built-in that comes before it by default, else first.
        let previous = defaults[..<index].reversed().compactMap { p in list.firstIndex(of: .builtIn(p)) }.first
        list.insert(.builtIn(b), at: previous.map { $0 + 1 } ?? 0)
      }
      for fixed in BuiltIn.allCases where !fixed.movable {
        if let i = list.firstIndex(of: .builtIn(fixed)), i != 0 { list.insert(list.remove(at: i), at: 0) }
      }
      update(place) { $0 = Self.spacedOut(list) }
    }
    numberSpaces()
  }

  /// Each space its own number, in order through the places.
  private mutating func numberSpaces() {
    var spaces = 0
    for place in Place.allCases {
      update(place) { list in
        list = list.map { item in
          guard item.isSpace else { return item }
          defer { spaces += 1 }
          return .space(spaces)
        }
      }
    }
  }

  /// `items` with spaces only between two of the others: none first (after the fixed ones), last, or next to another.
  /// The layout keeps its own so; a bar trims what it draws so too, after hiding the buttons whose rule hides them now.
  public static func spacedOut(_ items: [Item]) -> [Item] {
    var out: [Item] = []
    for item in items {
      if item.isSpace, out.last.map({ $0.isSpace || isFixed($0) }) ?? true { continue }
      out.append(item)
    }
    while out.last?.isSpace == true { out.removeLast() }
    return out
  }

  /// A place's buttons as drawn when only `keep` of them fit: the first `keep` (less a space that would end them) and
  /// the rest for its "…" list (spaces left out). A space folds with its neighbours.
  public static func fold(_ items: [Item], keep: Int) -> (shown: [Item], folded: [Item]) {
    var keep = min(max(keep, 0), items.count)
    while keep > 0, items[keep - 1].isSpace { keep -= 1 }
    return (Array(items.prefix(keep)), items.dropFirst(keep).filter { !$0.isSpace })
  }

  // MARK: Storage (preferences, live sync, tweaks)

  /// `{"topBar": [token], "titleBar": [token], "sidebar": [token], "removed": [name]}`: a built-in's name,
  /// `command:<id>`, `space`, or a newer build's; and a newer build's lists, as they were.
  public var storage: [String: [String]] {
    otherLists.merging(["topBar": topBar.map(\.token), "titleBar": titleBar.map(\.token), "sidebar": sidebar.map(\.token),
                        "removed": removed]) { _, own in own }
  }

  private static let storageKeys: Set<String> = ["topBar", "titleBar", "sidebar", "removed"]

  /// A stored layout; nil (none stored, or not one) is the default buttons. One stored before the sidebar's row was a
  /// place has its built-ins in their default order. The retired tokens (`retiredTokens`) go, wherever they are.
  public init?(storage: [String: Any]?) {
    guard let storage, let top = storage["topBar"] as? [String], let title = storage["titleBar"] as? [String] else { return nil }
    let sidebar = storage["sidebar"] as? [String] ?? []
    func items(_ tokens: [String]) -> [Item] { tokens.filter { !Self.retiredTokens.contains($0) }.map(Item.init(token:)) }
    self.init(topBar: items(top), titleBar: items(title), sidebar: items(sidebar), removed: storage["removed"] as? [String] ?? [])
    for (key, value) in storage where !Self.storageKeys.contains(key) {
      if let list = value as? [String] { otherLists[key] = list }
    }
    // A built-in a newer build keeps in a list of its own stays there (not also back in its default place).
    if !otherLists.isEmpty { normalize() }
  }
}

/// When the window is too narrow for every button (the folded ones listed in a menu): the title shrinks
/// first, to `titleMinimum`; then
/// the title bar's buttons fold into a "…" at its end, the last-placed first, then the top bar's. Back and forward, reload
/// (shown on hover, taking the title's room then) and the buttons that only show when they apply never fold. Decided as
/// the bar is laid out (`TopBarRowLayout`, `ViewThatFits`), never from a width kept in state.
public enum ButtonFit {
  /// The page title's least width before buttons fold: its icon and about ten characters.
  public static let titleMinimum: CGFloat = 110
  /// The workspace's name before the title, when the sidebar floats: its icon and the slash (its name shrinks first).
  public static let breadcrumbMinimum: CGFloat = 40
}

/// A right sidebar hidden in split screen puts its buttons at the end of the side card's row, before its toggle, where
/// the side page's title may have little room left. Decided from what fits, as the row is laid out: the title needs its
/// own words' width, at most `titleWords`. With the row whole the title has that: everything shows. Else, folded into
/// its "…" (never the toggle, how the sidebar comes back) the row frees enough: it folds. Else the row stays whole and
/// the title shows its icon alone.
public enum SidebarRowFold {
  /// The most the title asks for: about eleven characters at the bar's 13 pt medium ("Morning - W…" is 87 pt,
  /// "Morning…" 62). A shorter title asks for its own width ("Home": 36).
  public static let titleWords: CGFloat = 80

  /// What the title's words need: its own width, at most `titleWords`.
  public static func need(titleWidth: CGFloat) -> CGFloat { min(max(0, titleWidth), titleWords) }

  /// Whether the row folds, given the room the title's words have with the row whole (`wordsWithRowWhole`, negative when
  /// short of even its icon), the title's own width, the row's width whole and folded, and how many buttons it has.
  public static func folds(wordsWithRowWhole: CGFloat, titleWidth: CGFloat, rowWidth: CGFloat, foldedWidth: CGFloat,
                           buttons: Int) -> Bool {
    let need = need(titleWidth: titleWidth)
    guard need > 0, buttons > 1, foldedWidth < rowWidth else { return false }
    return wordsWithRowWhole < need && wordsWithRowWhole + (rowWidth - foldedWidth) >= need
  }

  /// Whether the title's width can change the answer at this room: only between the row whole leaving it nothing more to
  /// want and folding being no help at all (so a page's title is read, and measured, only then).
  public static func dependsOnTitle(wordsWithRowWhole: CGFloat, rowWidth: CGFloat, foldedWidth: CGFloat, buttons: Int) -> Bool {
    buttons > 1 && foldedWidth < rowWidth && wordsWithRowWhole < titleWords && wordsWithRowWhole + (rowWidth - foldedWidth) > 0
  }
}
