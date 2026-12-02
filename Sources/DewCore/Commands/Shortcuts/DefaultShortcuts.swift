import Foundation

/// An ordered command → shortcuts mapping. Order = dispatch priority (first match wins).
public struct ShortcutMapping: Equatable, Sendable {
  public struct Entry: Equatable, Sendable {
    public var id: CommandID
    public var shortcuts: [Shortcut]
    /// Synthetic "classic trap" entry (Modern mode teaching alert), with the classic mapping it traps.
    public var classicTrap: ClassicShortcut?
    public init(id: CommandID, shortcuts: [Shortcut], classicTrap: ClassicShortcut? = nil) {
      self.id = id; self.shortcuts = shortcuts; self.classicTrap = classicTrap
    }
  }

  public private(set) var entries: [Entry] = []
  private var index: [CommandID: Int] = [:]

  public init() {}
  public init(_ pairs: [(CommandID, Shortcut)]) {
    for (id, shortcut) in pairs { append(shortcut, for: id) }
  }

  public subscript(id: CommandID) -> [Shortcut]? { index[id].map { entries[$0].shortcuts } }
  public var count: Int { entries.count }
  public var ids: [CommandID] { entries.map(\.id) }

  /// Appends to an existing entry, or adds a new entry at the end (OrderedDictionary `default: []` semantics).
  public mutating func append(_ shortcut: Shortcut, for id: CommandID) {
    if let i = index[id] { entries[i].shortcuts.append(shortcut) } else { add(Entry(id: id, shortcuts: [shortcut])) }
  }

  /// Replaces an entry in place (keeps its position), or appends it.
  public mutating func set(_ shortcuts: [Shortcut], for id: CommandID) {
    if let i = index[id] { entries[i].shortcuts = shortcuts } else { add(Entry(id: id, shortcuts: shortcuts)) }
  }

  public mutating func add(_ entry: Entry) {
    if let i = index[entry.id] { entries[i] = entry; return }
    index[entry.id] = entries.count
    entries.append(entry)
  }

  public mutating func remove(_ id: CommandID) {
    guard let i = index[id] else { return }
    entries.remove(at: i)
    rebuildIndex()
  }

  public func filter(_ isIncluded: (Entry) -> Bool) -> ShortcutMapping {
    var mapping = ShortcutMapping()
    for entry in entries where isIncluded(entry) { mapping.add(entry) }
    return mapping
  }

  public func mapShortcuts(_ transform: (Shortcut) -> Shortcut) -> ShortcutMapping {
    var mapping = self
    for i in mapping.entries.indices { mapping.entries[i].shortcuts = mapping.entries[i].shortcuts.map(transform) }
    return mapping
  }

  /// Flattened `(command, shortcut)` pairs in priority order.
  public var pairs: [(id: CommandID, shortcut: Shortcut, entry: Entry)] {
    entries.flatMap { entry in entry.shortcuts.map { (entry.id, $0, entry) } }
  }

  private mutating func rebuildIndex() {
    index = [:]
    for (i, entry) in entries.enumerated() { index[entry.id] = i }
  }

  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.entries == rhs.entries }
}

/// A browser-classic shortcut.
public struct ClassicShortcut: Equatable, Sendable {
  public let shortcut: Shortcut
  public let command: CommandID
  /// Dew command whose shortcut is suggested instead.
  public let mappedCommand: CommandID?
  public let prompt: String
  public let availableInModernMapping: Bool

  /// Synthetic trap id: the shortcut's tokens joined with spaces (e.g. `"shift command t"`).
  public var trapID: CommandID { CommandID(shortcut.strings.joined(separator: " ")) }
}

/// How Chrome orders one of its shortcuts against the page (`BrowserCommandController::IsReservedCommandOrKey`,
/// `ChromeCommandDispatcherDelegate` pre / post `performKeyEquivalent:`). Classic mode follows it.
public enum ChromeKeyPriority: Sendable {
  /// Chrome's reserved commands (`kReservedCommandIds`): the browser runs them before the page, which never gets the
  /// key, also while one of its fields is being typed in.
  case reserved
  /// The page has the key first; the browser runs the command only if the page didn't handle it.
  case pageFirst
}

/// One of Chrome's shortcuts, on the Dew command that does the same job.
public struct ChromeShortcut: Sendable {
  public let shortcut: Shortcut
  public let command: CommandID
  public let priority: ChromeKeyPriority
}

public enum DefaultShortcuts {
  /// The classic shortcuts' trap commands (`ClassicShortcut.trapID`), built once: looked up for every key a page is
  /// sent (`CommandEnvironment.isLayerBehind`).
  public static let classicTrapIDs: Set<CommandID> = Set(classic.map(\.trapID))

  public static let classic: [ClassicShortcut] = [
    // ⇧⌘N: a new incognito workspace in both mappings.
    .init(shortcut: Shortcut("n", [.command, .shift]), command: .createPrivateWorkspace, mappedCommand: nil, prompt: "Incognito?", availableInModernMapping: true),
    .init(shortcut: Shortcut("t", .command), command: .newPage, mappedCommand: nil, prompt: "New page?", availableInModernMapping: true),
    .init(shortcut: Shortcut("w", .command), command: .doneActivePage, mappedCommand: nil, prompt: "Done with this page?", availableInModernMapping: true),
    // ⇧⌘T: the quick search over the page you're on, in both styles (one meaning per key). Undo (⌘Z, z) takes a close
    // back, and Reopen closed page keeps its row with no key.
    .init(shortcut: Shortcut("t", [.command, .shift]), command: .lazySearch, mappedCommand: nil, prompt: "Quick search?", availableInModernMapping: true),
    .init(shortcut: Shortcut("l", .command), command: .editActivePageLink, mappedCommand: nil, prompt: "Edit URL?", availableInModernMapping: true),
    .init(shortcut: Shortcut(.tab, .control), command: .recentPageNext, mappedCommand: .recentPageNext, prompt: "Recent pages?", availableInModernMapping: true),
    .init(shortcut: Shortcut("]", [.command, .shift]), command: .nextPageInActive, mappedCommand: .nextPage, prompt: "Next tab?", availableInModernMapping: false),
    .init(shortcut: Shortcut(.tab, [.control, .shift]), command: .recentPagePrevious, mappedCommand: .recentPagePrevious, prompt: "Recent pages?", availableInModernMapping: true),
    .init(shortcut: Shortcut("[", [.command, .shift]), command: .previousPageInActive, mappedCommand: .previousPage, prompt: "Previous tab?", availableInModernMapping: false),
    .init(shortcut: Shortcut("]", .command), command: .goForwardInActive, mappedCommand: nil, prompt: "Navigate forward?", availableInModernMapping: true),
    .init(shortcut: Shortcut("[", .command), command: .goBackInActive, mappedCommand: nil, prompt: "Navigate back?", availableInModernMapping: true),
    .init(shortcut: Shortcut("z", .command), command: .undoLastAction, mappedCommand: nil, prompt: "Undo last action?", availableInModernMapping: true),
    .init(shortcut: Shortcut(">", .shift), command: .makeSubpage, mappedCommand: nil, prompt: "Make subpage?", availableInModernMapping: true),
    .init(shortcut: Shortcut("<", .shift), command: .removeSubpage, mappedCommand: nil, prompt: "Remove subpage?", availableInModernMapping: true),
  ]

  /// Underlying default mapping in dispatch-priority order.
  public static let underlyingPairs: [(CommandID, Shortcut)] = {
    var pairs: [(CommandID, Shortcut)] = [
      (.showInspectorMain, Shortcut("i", [.command, .option])),
      (.showConsoleMain, Shortcut("j", [.command, .option])),

      (.lazySearch, Shortcut(.space)),
      (.lazySearchInSide, Shortcut(.space, .shift)),
      (.lazySearch, Shortcut("/")),
      (.lazySearchInSide, Shortcut("/", .shift)),
      (.editMainPageLink, Shortcut(.space, .option)),
      (.editSidePageLink, Shortcut(.space, [.option, .shift])),

      (.lazySearchCommands, Shortcut("k", .command)),
      (.pasteLinkAsNewPage, Shortcut("v", [.command, .option])),
      (.lazySearchHistory, Shortcut("y", .command)),
      (.toggleLeftPanel, Shortcut(.leftArrow, .command)),
      (.toggleRightPanel, Shortcut(.rightArrow, .command)),
      (.toggleFocus, Shortcut(";", .command)),
      (.toggleCheatSheet, Shortcut("c")),
      (.toggleExtensionsManager, Shortcut("e", .option)),
      (.favoriteExtensionsLauncher, Shortcut("e")),
      (.focusMode, Shortcut("f")),
      (.undoLastAction, Shortcut("z")),
      (.openPasswordManager, Shortcut("p")),
      (.changePasswordManager, Shortcut("p", .option)),
      // Shelves: ⌘D stays Done; ⌘S goes to the page first (a site that saves on ⌘S keeps it).
      (.savePage, Shortcut("b")),
      (.saveSidePage, Shortcut("b", .shift)),
      // Beside them, as ⌥E shows its panel.
      (.showShelves, Shortcut("b", .option)),
      (.savePage, Shortcut("s", .command, layerBehind: true)),
      (.saveSidePage, Shortcut("s", [.command, .shift], layerBehind: true)),
      (.toggleAssistant, Shortcut("a")),
      (.toggleRecordingForAssistant, Shortcut("a", .option)),
      (.printPage, Shortcut("p", .command)),

      (.goForward, Shortcut("]")),
      (.goBack, Shortcut("[")),
      (.goForwardInSideView, Shortcut("]", .shift)),
      (.goBackInSideView, Shortcut("[", .shift)),
      (.nextLastAccessedPage, Shortcut("]", .option)),
      (.previousLastAccessedPage, Shortcut("[", .option)),
      (.findText, Shortcut("f", .command)),
      (.reloadPage, Shortcut("r", .command)),
      (.forceReloadPage, Shortcut("r", [.command, .option])),
      (.zoomIn, Shortcut("=", .command)),
      (.zoomOut, Shortcut("-", .command)),
      (.zoomTextIn, Shortcut("=", [.command, .option])),
      (.zoomTextOut, Shortcut("-", [.command, .option])),
      (.zoomReset, Shortcut("0", .command)),
    ]
    for index in 0..<9 {
      pairs.append((.goToWorkspace(index), Shortcut(Character("\(index + 1)"), .command)))
    }
    pairs += [
      (.doneMainPage, Shortcut("d")),
      (.doneSidePage, Shortcut("d", .shift)),
      (.doneMainSubPages, Shortcut("d", .option)),
      (.doneSideSubPages, Shortcut("d", [.option, .shift])),
      (.moveMainPage, Shortcut("m")),
      (.moveSidePage, Shortcut("m", .shift)),
      (.sendToSideView, Shortcut(.rightArrow, .shift)),
      (.sendToMainView, Shortcut(.leftArrow, .shift)),
      (.summarizeMainPage, Shortcut("s")),
      (.summarizeSidePage, Shortcut("s", .shift)),
      (.copyLinkMainPage, Shortcut("l")),
      (.copyLinkSidePage, Shortcut("l", .shift)),
      (.editMainPageLink, Shortcut("l", .option)),
      (.editSidePageLink, Shortcut("l", [.option, .shift])),
      (.nextPage, Shortcut(.downArrow)),
      (.nextPage, Shortcut("j")),
      (.previousPage, Shortcut(.upArrow)),
      (.previousPage, Shortcut("k")),
      (.nextPageInSideView, Shortcut(.downArrow, .shift)),
      (.nextPageInSideView, Shortcut("j", .shift)),
      (.previousPageInSideView, Shortcut(.upArrow, .shift)),
      (.previousPageInSideView, Shortcut("k", .shift)),
      (.moveMainPageDown, Shortcut("j", .option)),
      (.moveMainPageUp, Shortcut("k", .option)),
      (.moveSidePageDown, Shortcut("j", [.shift, .option])),
      (.moveSidePageUp, Shortcut("k", [.shift, .option])),
      (.selectMainPage, Shortcut("x")),
      (.selectSidePage, Shortcut("x", .shift)),
      (.removeSubpage, Shortcut(.leftArrow, .option)),
      (.makeSubpage, Shortcut(.rightArrow, .option)),
      (.removeSideSubpage, Shortcut(.leftArrow, [.shift, .option])),
      (.makeSideSubpage, Shortcut(.rightArrow, [.shift, .option])),
      (.goBackToMainLockedUrl, Shortcut("r", .control)),
      (.goBackToSideLockedUrl, Shortcut("r", [.shift, .control])),
      (.mutePages, Shortcut("m", .control)),

      (.togglePipInMainPage, Shortcut("o")),
      (.togglePipInSidePage, Shortcut("o", .shift)),

      (.createWorkspace, Shortcut("w")),
      (.goToQuick, Shortcut("q")),
      (.editWorkspaceTitle, Shortcut("w", .option)),
      // ⇧W makes an incognito workspace: it is the shortcut shown. ⌃W still works.
      (.createPrivateWorkspace, Shortcut("w", .shift)),
      (.createPrivateWorkspace, Shortcut("w", .control)),
      (.previousWorkspace, Shortcut(.upArrow, .command)),
      (.nextWorkspace, Shortcut(.downArrow, .command)),
      (.moveWorkspaceUp, Shortcut(.upArrow, [.command, .option])),
      (.moveWorkspaceDown, Shortcut(.downArrow, [.command, .option])),
      // The Workspaces sheet, on Chrome's "Search tabs" keys (every open page, with a search).
      (.showAllWorkspaces, Shortcut("a", [.command, .shift])),
      (.accountPreferences, Shortcut(",", .command)),
      (.toggleMainPagePopOut, Shortcut("o", .option)),
      (.toggleSidePagePopOut, Shortcut("o", [.option, .shift])),

      (.windowFullscreen, Shortcut("f", [.command, .control])),
      // ⌘N is New Window, as in Classic. ⇧⌘N stays an incognito workspace.
      (.newWindow, Shortcut("n", .command)),
      // Lazy Search inside Dew, and the same keys from any other app: `QuickSearchHotKey`.
      (.searchFromAnyApp, Shortcut("n", [.command, .option])),
      (.closeWindow, Shortcut("w", [.command, .shift])),

      (.doneMainPage, Shortcut("d", .command)),
      (.doneSidePage, Shortcut("d", [.command, .shift])),
      (.closePeek, Shortcut("w", .command)),
      (.keepPopupAsPage, Shortcut(.rightArrow, .option)),
      (.keepPopupAsPage, Shortcut(">", .shift, layerBehind: true)),
    ]
    // ⌥1–⌥6: the current workspace's favorites, in tile order. Last, so they give way to any other command on those keys
    // (⌥[ / ⌥], which the German and Nordic layout tables turn into ⌥5 / ⌥6; `yielding`).
    for index in 0..<BrowserLibrary.maxFavorites {
      pairs.append((.goToFavorite(index), Shortcut(Character("\(index + 1)"), .option)))
    }
    return pairs
  }()

  /// The Classic style's default mapping in dispatch-priority order: Chrome's baseline + Dew's own features,
  /// zero clashes, no Reminders shortcuts. Chrome's shortcuts get Chrome's order against the page (`chromeOrdered`).
  public static let classicStylePairs: [(CommandID, Shortcut)] = {
    var pairs: [(CommandID, Shortcut)] = [
      (.showInspectorMain, Shortcut("i", [.command, .option])),
      (.showConsoleMain, Shortcut("j", [.command, .option])),

      (.lazySearch, Shortcut(.space)),
      (.lazySearchInSide, Shortcut(.space, .shift)),
      (.lazySearch, Shortcut("/")),
      (.lazySearchInSide, Shortcut("/", .shift)),
      (.editMainPageLink, Shortcut(.space, .option)),
      (.editSidePageLink, Shortcut(.space, [.option, .shift])),

      (.lazySearchCommands, Shortcut("k", .command)),
      (.pasteLinkAsNewPage, Shortcut("v", [.command, .option])),
      (.lazySearchHistory, Shortcut("y", .command)),
      // Sidebar & universal split-view toggle (frees ⌘← / ⌘→ for Chrome Back / Forward).
      (.toggleLeftPanel, Shortcut("s", .command)),
      (.toggleRightPanel, Shortcut("\\", .command)),
      (.toggleFocus, Shortcut(";", .command)),
      (.toggleCheatSheet, Shortcut("/", .command)),
      (.toggleCheatSheet, Shortcut("c")),
      (.favoriteExtensionsLauncher, Shortcut("e", [.command, .option])),
      (.favoriteExtensionsLauncher, Shortcut("e")),
      (.toggleExtensionsManager, Shortcut("e", .option)),
      (.focusMode, Shortcut("f", [.command, .shift])),
      (.focusMode, Shortcut("f")),
      (.undoLastAction, Shortcut("z")),
      (.undoLastAction, Shortcut("z", .command, layerBehind: true)),
      (.openPasswordManager, Shortcut("p", [.command, .option])),
      (.openPasswordManager, Shortcut("p")),
      (.changePasswordManager, Shortcut("p", .option)),
      // Shelves: ⌘D replaces the old Done-closes-page trap (Chrome Bookmark); ⇧⌘B / ⌥B show Shelves.
      (.savePage, Shortcut("d", .command, layerBehind: true)),
      (.savePage, Shortcut("b")),
      (.saveSidePage, Shortcut("b", .shift)),
      (.showShelves, Shortcut("b", [.command, .shift])),
      (.showShelves, Shortcut("b", .option)),
      (.toggleAssistant, Shortcut("a", [.command, .option])),
      (.toggleAssistant, Shortcut("a")),
      (.toggleRecordingForAssistant, Shortcut("a", .option)),
      (.summarizeMainPage, Shortcut("s", [.command, .option])),
      (.summarizeMainPage, Shortcut("s")),
      (.summarizeSidePage, Shortcut("s", .shift)),
      (.toggleDownloadsManager, Shortcut("j", [.command, .shift])),
      (.printPage, Shortcut("p", .command)),

      (.goForward, Shortcut("]")),
      (.goBack, Shortcut("[")),
      (.goForwardInSideView, Shortcut("]", .shift)),
      (.goBackInSideView, Shortcut("[", .shift)),
      (.nextLastAccessedPage, Shortcut("]", .option)),
      (.previousLastAccessedPage, Shortcut("[", .option)),
      (.findText, Shortcut("f", .command)),
      (.reloadPage, Shortcut("r", .command)),
      (.forceReloadPage, Shortcut("r", [.command, .shift])),
      (.zoomIn, Shortcut("=", .command)),
      (.zoomOut, Shortcut("-", .command)),
      (.zoomTextIn, Shortcut("=", [.command, .option])),
      (.zoomTextOut, Shortcut("-", [.command, .option])),
      (.zoomReset, Shortcut("0", .command)),
    ]
    // ⌘1–⌘9 jump to pages 1–8 and the last page (as in Chrome); ⌃1–⌃9 jump to Workspaces 1–9.
    for index in 0..<9 {
      pairs.append((.goToPage(index), Shortcut(Character("\(index + 1)"), .command)))
    }
    for index in 0..<9 {
      pairs.append((.goToWorkspace(index), Shortcut(Character("\(index + 1)"), .control)))
    }
    pairs += [
      (.doneMainPage, Shortcut("d")),
      (.doneSidePage, Shortcut("d", .shift)),
      (.doneMainSubPages, Shortcut("d", .option)),
      (.doneSideSubPages, Shortcut("d", [.option, .shift])),
      (.moveMainPage, Shortcut("m", [.command, .shift])),
      (.moveMainPage, Shortcut("m")),
      (.moveSidePage, Shortcut("m", .shift)),
      (.duplicateMainPage, Shortcut("d", [.command, .shift])),
      (.toggleLockPage, Shortcut("l", [.command, .option])),
      (.newFolder, Shortcut("g", [.command, .option])),
      (.sendToSideView, Shortcut(.rightArrow, [.control, .shift])),
      (.sendToSideView, Shortcut(.rightArrow, .shift)),
      (.sendToMainView, Shortcut(.leftArrow, [.control, .shift])),
      (.sendToMainView, Shortcut(.leftArrow, .shift)),
      (.copyLinkMainPage, Shortcut("c", [.command, .shift])),
      (.copyLinkMainPage, Shortcut("l")),
      (.copyLinkSidePage, Shortcut("l", .shift)),
      (.editMainPageLink, Shortcut("l", .option)),
      (.editSidePageLink, Shortcut("l", [.option, .shift])),
      (.nextPage, Shortcut(.downArrow)),
      (.nextPage, Shortcut("j")),
      (.previousPage, Shortcut(.upArrow)),
      (.previousPage, Shortcut("k")),
      (.nextPageInSideView, Shortcut(.downArrow, .shift)),
      (.nextPageInSideView, Shortcut("j", .shift)),
      (.previousPageInSideView, Shortcut(.upArrow, .shift)),
      (.previousPageInSideView, Shortcut("k", .shift)),
      (.moveMainPageDown, Shortcut("j", .option)),
      (.moveMainPageUp, Shortcut("k", .option)),
      (.moveSidePageDown, Shortcut("j", [.shift, .option])),
      (.moveSidePageUp, Shortcut("k", [.shift, .option])),
      (.selectMainPage, Shortcut("x")),
      (.selectSidePage, Shortcut("x", .shift)),
      (.removeSubpage, Shortcut(.leftArrow, .option)),
      (.removeSubpage, Shortcut("<", .shift, layerBehind: true)),
      (.makeSubpage, Shortcut(.rightArrow, .option)),
      (.makeSubpage, Shortcut(">", .shift, layerBehind: true)),
      (.removeSideSubpage, Shortcut(.leftArrow, [.shift, .option])),
      (.makeSideSubpage, Shortcut(.rightArrow, [.shift, .option])),
      (.goBackToMainLockedUrl, Shortcut("r", .control)),
      (.goBackToSideLockedUrl, Shortcut("r", [.shift, .control])),
      (.mutePages, Shortcut("m", .control)),

      (.togglePipInMainPage, Shortcut("o", [.command, .option])),
      (.togglePipInMainPage, Shortcut("o")),
      (.togglePipInSidePage, Shortcut("o", .shift)),

      // Side page paired directly with ⌘T New page.
      (.newPageInSide, Shortcut("t", [.command, .option])),

      // Windows (as in Chrome), Search from anywhere (⌥⌘N), Workspaces (⌃ family).
      (.newWindow, Shortcut("n", .command)),
      (.newPrivateWindow, Shortcut("n", [.command, .shift])),
      (.searchFromAnyApp, Shortcut("n", [.command, .option])),
      (.closeWindow, Shortcut("w", [.command, .shift])),
      (.createWorkspace, Shortcut("n", [.command, .control])),
      (.createWorkspace, Shortcut("w")),
      (.createPrivateWorkspace, Shortcut("n", [.command, .control, .shift])),
      (.createPrivateWorkspace, Shortcut("w", .shift)),
      (.createPrivateWorkspace, Shortcut("w", .control)),
      (.goToQuick, Shortcut("q", .control)),
      (.goToQuick, Shortcut("q")),
      (.editWorkspaceTitle, Shortcut("w", .option)),
      (.previousWorkspace, Shortcut(.upArrow, [.command, .control])),
      (.nextWorkspace, Shortcut(.downArrow, [.command, .control])),
      (.moveWorkspaceUp, Shortcut(.upArrow, [.command, .control, .option])),
      (.moveWorkspaceDown, Shortcut(.downArrow, [.command, .control, .option])),
      (.showAllWorkspaces, Shortcut("a", [.command, .shift])),
      (.accountPreferences, Shortcut(",", .command)),
      (.toggleMainPagePopOut, Shortcut("o", .option)),
      (.toggleSidePagePopOut, Shortcut("o", [.option, .shift])),
      (.windowFullscreen, Shortcut("f", [.command, .control])),

      // Peek-only shortcuts (`popupOnly`, editable in Settings › Shortcuts).
      (.closePeek, Shortcut("w", .command)),
      (.keepPopupAsPage, Shortcut(.rightArrow, .option)),
      (.keepPopupAsPage, Shortcut(">", .shift, layerBehind: true)),
      (.keepPopupAsPage, Shortcut("o", .command)),
    ]
    for index in 0..<BrowserLibrary.maxFavorites {
      pairs.append((.goToFavorite(index), Shortcut(Character("\(index + 1)"), .option)))
    }
    return pairs
  }()

  /// Commands whose default shortcuts give way to every other command's (dispatch is first match): kept at the end of a
  /// mapping unless remapped (`ShortcutStore.rebuild`).
  public static let yielding: [CommandID] = (0..<BrowserLibrary.maxFavorites).map(CommandID.goToFavorite)

  /// `mapping` with the `yielding` commands (not in `except`) moved to its end, in their order.
  static func yieldingLast(_ mapping: ShortcutMapping, except: Set<CommandID> = []) -> ShortcutMapping {
    var mapping = mapping
    for id in yielding where !except.contains(id) {
      guard let shortcuts = mapping[id] else { continue }
      mapping.remove(id)
      mapping.set(shortcuts, for: id)
    }
    return mapping
  }

  public static let underlying = ShortcutMapping(underlyingPairs)

  /// Chrome's shortcuts (macOS) on the Dew commands that do the same job, with the order Chrome gives each against
  /// the page. Classic mode (Modern keeps its own order, but `modernReserved`). ⌘Q, also reserved, is the pipeline's
  /// own step.
  public static let chrome: [ChromeShortcut] = [
    .init(shortcut: Shortcut("t", .command), command: .newPage, priority: .reserved),
    .init(shortcut: Shortcut("n", .command), command: .newWindow, priority: .reserved),
    .init(shortcut: Shortcut("n", [.command, .shift]), command: .newPrivateWindow, priority: .reserved),
    .init(shortcut: Shortcut("w", .command), command: .doneActivePage, priority: .reserved),
    .init(shortcut: Shortcut("w", [.command, .shift]), command: .closeWindow, priority: .reserved),
    // Chrome's ⇧⌘T reopens a tab; Dew's is the quick search over the page (`classic`), before the page as Chrome has it.
    .init(shortcut: Shortcut("t", [.command, .shift]), command: .lazySearch, priority: .reserved),
    .init(shortcut: Shortcut(.tab, .control), command: .recentPageNext, priority: .reserved),
    .init(shortcut: Shortcut("]", [.command, .shift]), command: .nextPageInActive, priority: .reserved),
    .init(shortcut: Shortcut(.rightArrow, [.command, .option]), command: .nextPageInActive, priority: .reserved),
    .init(shortcut: Shortcut(.pageDown, .control), command: .nextPageInActive, priority: .reserved),
    .init(shortcut: Shortcut(.tab, [.control, .shift]), command: .recentPagePrevious, priority: .reserved),
    .init(shortcut: Shortcut("[", [.command, .shift]), command: .previousPageInActive, priority: .reserved),
    .init(shortcut: Shortcut(.leftArrow, [.command, .option]), command: .previousPageInActive, priority: .reserved),
    .init(shortcut: Shortcut(.pageUp, .control), command: .previousPageInActive, priority: .reserved),

    .init(shortcut: Shortcut("l", .command), command: .editActivePageLink, priority: .pageFirst),
    .init(shortcut: Shortcut("[", .command), command: .goBackInActive, priority: .pageFirst),
    .init(shortcut: Shortcut("]", .command), command: .goForwardInActive, priority: .pageFirst),
    .init(shortcut: Shortcut(.leftArrow, .command), command: .goBackInActive, priority: .pageFirst),
    .init(shortcut: Shortcut(.rightArrow, .command), command: .goForwardInActive, priority: .pageFirst),
    .init(shortcut: Shortcut("r", .command), command: .reloadPage, priority: .pageFirst),
    .init(shortcut: Shortcut("r", [.command, .shift]), command: .forceReloadPage, priority: .pageFirst),
    .init(shortcut: Shortcut("f", .command), command: .findText, priority: .pageFirst),
    .init(shortcut: Shortcut("p", .command), command: .printPage, priority: .pageFirst),
    .init(shortcut: Shortcut("=", .command), command: .zoomIn, priority: .pageFirst),
    .init(shortcut: Shortcut("-", .command), command: .zoomOut, priority: .pageFirst),
    .init(shortcut: Shortcut("0", .command), command: .zoomReset, priority: .pageFirst),
    .init(shortcut: Shortcut("y", .command), command: .lazySearchHistory, priority: .pageFirst),
    .init(shortcut: Shortcut("j", [.command, .shift]), command: .toggleDownloadsManager, priority: .pageFirst),
    .init(shortcut: Shortcut("d", .command), command: .savePage, priority: .pageFirst),
    .init(shortcut: Shortcut(",", .command), command: .accountPreferences, priority: .pageFirst),
    .init(shortcut: Shortcut("1", .command), command: .goToPage(0), priority: .pageFirst),
    .init(shortcut: Shortcut("2", .command), command: .goToPage(1), priority: .pageFirst),
    .init(shortcut: Shortcut("3", .command), command: .goToPage(2), priority: .pageFirst),
    .init(shortcut: Shortcut("4", .command), command: .goToPage(3), priority: .pageFirst),
    .init(shortcut: Shortcut("5", .command), command: .goToPage(4), priority: .pageFirst),
    .init(shortcut: Shortcut("6", .command), command: .goToPage(5), priority: .pageFirst),
    .init(shortcut: Shortcut("7", .command), command: .goToPage(6), priority: .pageFirst),
    .init(shortcut: Shortcut("8", .command), command: .goToPage(7), priority: .pageFirst),
    .init(shortcut: Shortcut("9", .command), command: .goToPage(8), priority: .pageFirst),
  ]

  /// Whether `shortcut` is one of the browser's own on `command` (`classic` or `chrome`): what Classic's hints
  /// prefer (`ShortcutStore.displayShortcut`).
  public static func isBrowserShortcut(_ shortcut: Shortcut, for command: CommandID) -> Bool {
    chrome.contains { $0.command == command && $0.shortcut == shortcut }
      || classic.contains { $0.command == command && $0.shortcut == shortcut }
  }

  /// Main-page commands and the active-page commands that hold the browser's shortcut for the same job (the main page
  /// is the active one unless the side is): Classic's hints for Go back show ⌘[, Done ⌘W, Edit link ⌘L.
  public static let activePageTwins: [CommandID: CommandID] = [
    .goBack: .goBackInActive, .goForward: .goForwardInActive, .doneMainPage: .doneActivePage,
    .editMainPageLink: .editActivePageLink, .nextPage: .nextPageInActive, .previousPage: .previousPageInActive,
  ]

  /// Chrome drops the key repeats of a held new tab / window / incognito window shortcut.
  public static let chromeUnrepeated: Set<CommandID> = [.newPage, .newWindow, .newPrivateWindow, .createWorkspace, .createPrivateWorkspace]

  /// `mapping` with Chrome's order on its shortcuts (`chrome`): reserved ones run before the page, the others after it
  /// (layer-behind). A remap keeps it on the default shortcuts it keeps (`ShortcutStore.rebuild`).
  static func chromeOrdered(_ mapping: ShortcutMapping) -> ShortcutMapping {
    var ordered = mapping
    for entry in mapping.entries {
      let shortcuts = entry.shortcuts.map { shortcut -> Shortcut in
        guard let match = Self.chrome.first(where: { $0.command == entry.id && $0.shortcut == shortcut }) else { return shortcut }
        var flagged = shortcut
        flagged.reserved = match.priority == .reserved
        flagged.layerBehind = match.priority == .pageFirst
        return flagged
      }
      ordered.set(shortcuts, for: entry.id)
    }
    return ordered
  }

  /// These run before the page: ⌘T for immediate typing, ⇧⌘T's quick search also while a page's field has the keyboard, and
  /// the recent-page switcher in both mappings. The page must not take Tab while Control is held.
  public static let modernReserved: [(shortcut: Shortcut, command: CommandID)] = [(Shortcut("t", .command), .newPage),
    (Shortcut("t", [.command, .shift]), .lazySearch),
    (Shortcut(.tab, .control), .recentPageNext), (Shortcut(.tab, [.control, .shift]), .recentPagePrevious)]

  /// Modern: underlying + classic aliases available in Modern, as layer-behind shortcuts (but `modernReserved`).
  public static let modern: ShortcutMapping = {
    var mapping = underlying
    for classic in DefaultShortcuts.classic where classic.availableInModernMapping {
      var shortcut = classic.shortcut
      if modernReserved.contains(where: { $0.command == classic.command && $0.shortcut == shortcut }) {
        shortcut.reserved = true
      } else {
        shortcut.layerBehind = true
      }
      mapping.append(shortcut, for: classic.command)
    }
    return mapping
  }()

  /// Classic: `classicStylePairs` + Chrome's shortcuts in Chrome's order (`chromeOrdered`).
  public static let classicStyle: ShortcutMapping = {
    var mapping = ShortcutMapping(classicStylePairs)
    for chrome in DefaultShortcuts.chrome where !(mapping[chrome.command] ?? []).contains(chrome.shortcut) {
      mapping.append(chrome.shortcut, for: chrome.command)
    }
    return chromeOrdered(mapping)
  }()

  public static func defaults(for mode: ShortcutMappingMode) -> ShortcutMapping {
    yieldingLast(mode == .modern ? modern : classicStyle)
  }

  /// Popup modal: commands borrowing other commands' shortcuts. Peek's own editable keys (`closePeek`,
  /// `keepPopupAsPage`) live directly in `standardMapping` (`popupOnlyOrder`).
  public static let popupBorrowing: [(CommandID, CommandID)] = [
    (.closePopup, .doneMainPage),
    (.sendPopupToSideView, .sendToSideView),
    (.sendPopupToMiniWindow, .toggleMainPagePopOut),
    (.findInPeek, .findText),
    (.zoomResetInPeek, .zoomReset),
    (.fitPageWidth, .fitPageWidth),
  ]

  /// Peek-only commands whose shortcuts live in `popupMapping` (editable in Settings › Shortcuts, never matched in the
  /// main window and never conflicting with `appMapping` commands like `doneActivePage`).
  public static let popupOnlyOrder: [CommandID] = [.closePeek, .keepPopupAsPage]
  public static let popupOnly: Set<CommandID> = Set(popupOnlyOrder)

  /// Commands whose default keys came after people had remapped theirs: a key the person added to
  /// another command takes the place of theirs (`ShortcutStore.rebuild`) instead of a conflict. Modern's New Window
  /// took ⌘N, which only New Workspace's classic alias had held: a key someone put there keeps it.
  public static func givingWayToRemaps(_ mode: ShortcutMappingMode) -> [CommandID] {
    mode == .modern ? [.savePage, .saveSidePage, .showShelves, .newWindow] : [.savePage, .saveSidePage, .showShelves]
  }

  /// Mini-window (pop-out) subset of the standard mapping, plus the browser-classic aliases of its page commands
  /// (⌘W done, ⌘[ / ⌘] back / forward act on the active page, the mini-window's).
  public static let miniWindowCommands: Set<CommandID> = [
    .doneMainPage, .toggleMainPagePopOut, .toggleSidePagePopOut, .reloadPage, .findText, .copyLinkMainPage, .favoriteExtensionsLauncher, .openPasswordManager,
    .savePage, .printPage, .goForward, .goBack, .forceReloadPage, .zoomIn, .zoomOut, .zoomTextIn, .zoomTextOut, .zoomReset, .fitPageWidth,
    .goBackToMainLockedUrl, .mutePages, .accountPreferences,
    .doneActivePage, .goBackInActive, .goForwardInActive,
    // A new browser window (or private window) from a mini-window too, and Search from anywhere's bar over it.
    .newWindow, .newPrivateWindow, .searchFromAnyApp,
    // Its address is edited there (⌥Space, ⌘L) and M opens its workspace list.
    .editMainPageLink, .editActivePageLink, .moveMainPage,
    // Picture in Picture of its page: a favorite popped out plays its video there.
    .togglePipInMainPage,
    // Close Window (⇧⌘W) closes the mini-window, as its close light does (`AppState.closeWindow`): the key did nothing
    // there, and the menu's Close Window closed the browser window behind it.
    .closeWindow,
    // DevTools for its page, docked in the mini-window or a window of its own.
    .showInspectorMain, .showConsoleMain,
  ]
}
