import Foundation

/// A hint's name, as the ledger keeps it. Never rename one that shipped: the ledger would forget who learned it.
public struct HintID: RawRepresentable, Hashable, Sendable, Codable, ExpressibleByStringLiteral, CustomStringConvertible {
  public let rawValue: String
  public init(rawValue: String) { self.rawValue = rawValue }
  public init(stringLiteral value: String) { self.rawValue = value }
  public var description: String { rawValue }

  // Set off by what the person just did:
  /// Lazy Search from any app, for someone who came back to Dew to search.
  public static let lazyAnywhere: HintID = "lazy-anywhere"
  /// The Workspaces sheet, for someone who just made a second workspace.
  public static let overview: HintID = "overview"
  /// ⌘⌥-click, for someone who opens link after link as pages.
  public static let peek: HintID = "peek"
  /// A page out in its own small window, for someone whose video just began.
  public static let popOut: HintID = "pop-out"
  public static let lock: HintID = "lock"
  /// A folder, for a page list that no longer fits and has a site's pages in a row.
  public static let folder: HintID = "folder"
  public static let tidy: HintID = "tidy"
  /// Clear, for a page list that no longer fits.
  public static let clear: HintID = "clear"
  /// A link rule, for someone who carries a page to another workspace by hand.
  public static let sendHome: HintID = "send-home"
  /// History, for someone who left Lazy Search empty-handed.
  public static let history: HintID = "history"
  /// The page they just left, for someone going back and forth between two.
  public static let boomerang: HintID = "boomerang"
  /// Focus mode, for someone who hides the sidebar.
  public static let focus: HintID = "focus"
  public static let cheatSheet: HintID = "cheat-sheet"
  // The tour's steps again, for someone who didn't take it to its end (`HintDefinition.repeatsTour`):
  public static let doneKey: HintID = "done-key"
  public static let findPage: HintID = "find-page"
  public static let workspace: HintID = "workspace"
  public static let split: HintID = "split"
  /// "Next time, use the shortcut!": one hint for every command, remembered per command (`HintLedger.shortcuts`).
  public static let shortcut: HintID = "shortcut"
  /// "Next time, try the Dew way!": a classic shortcut used where Dew has its own.
  public static let dewWay: HintID = "dew-way"
}

/// How far back a count looks.
public enum HintWindow: Sendable, Equatable {
  /// Since Dew opened (or since half an hour away from it).
  case session
  case seconds(TimeInterval)
  case ever
}

/// A hint's rule, as data: it can be printed, compared and tested, and the catalogue stays `Sendable`.
public indirect enum HintCondition: Sendable, Equatable {
  case count(HintSignal, atLeast: Int, within: HintWindow)
  case stat(HintStat, atLeast: Int)
  case statAtMost(HintStat, Int)
  case flag(HintFlag)
  case all([HintCondition])
}

public enum HintStyle: String, Sendable {
  /// The nudge card, beside the control it's about.
  case card
  /// One line and its keys, where toasts show.
  case compact
}

public struct HintCopy: Sendable, Equatable {
  /// SF Symbol.
  public var icon: String
  public var title: String
  /// One or two short sentences. `{keys}` stands for the hint's command's keycaps, in the mode and layout in use.
  public var body: String
  /// What it says when the command has no key (single-key shortcuts off, or none by default): it points at the control.
  /// Nil: the hint has nothing to say without a key, and doesn't show.
  public var bodyWithoutKey: String?
  public init(icon: String, title: String, body: String, bodyWithoutKey: String? = nil) {
    self.icon = icon; self.title = title; self.body = body; self.bodyWithoutKey = bodyWithoutKey
  }

  /// The body for a command that has a key or not; nil when the hint can't be shown without one.
  public func text(hasKey: Bool) -> String? {
    if hasKey || !body.contains("{keys}") { return body }
    return bodyWithoutKey
  }
}

public struct HintDefinition: Sendable, Equatable {
  public var id: HintID
  /// Higher shows first when two are due.
  public var priority: Int
  public var style: HintStyle
  /// The control it points at: it waits until that's on screen. Nil: no control (a compact hint).
  public var anchor: HintAnchorID?
  /// What the person does that sets it off: any of these signals (an empty set: none, it's offered some other way)…
  public var on: Set<HintSignal>
  /// …or running any of these commands, by key, click or Lazy Search.
  public var onCommands: Set<CommandID>
  /// What must hold at that moment.
  public var trigger: HintCondition
  /// Doing any of these, `masteryCount` times in all, retires it for good: shown or not.
  public var mastery: Set<HintSignal>
  public var masteryCommands: Set<CommandID>
  public var masteryCount: Int
  /// Its `{keys}`.
  public var command: CommandID?
  /// Shown under "Reduce informational hints" too.
  public var showsWhenReduced: Bool
  /// A crucial hint: after this much use since the tour it shows without its moment, once, when `netNeeds` holds.
  public var byUse: TimeInterval?
  public var netNeeds: HintCondition
  /// Busy moments that don't hold it back, because it's about them.
  public var ignores: HintBusy
  /// One of the tour's steps again: only for someone who didn't take the tour to its end.
  public var repeatsTour: Bool
  public var copy: HintCopy

  public init(id: HintID, priority: Int, style: HintStyle, anchor: HintAnchorID? = nil, on: Set<HintSignal> = [],
              onCommands: Set<CommandID> = [], trigger: HintCondition = .all([]), mastery: Set<HintSignal> = [],
              masteryCommands: Set<CommandID> = [], masteryCount: Int = 1, command: CommandID? = nil,
              showsWhenReduced: Bool = true, byUse: TimeInterval? = nil, netNeeds: HintCondition = .all([]),
              ignores: HintBusy = [], repeatsTour: Bool = false, copy: HintCopy) {
    self.id = id; self.priority = priority; self.style = style; self.anchor = anchor; self.on = on
    self.onCommands = onCommands; self.trigger = trigger; self.mastery = mastery; self.masteryCommands = masteryCommands
    self.masteryCount = masteryCount; self.command = command; self.showsWhenReduced = showsWhenReduced
    self.byUse = byUse; self.netNeeds = netNeeds; self.ignores = ignores; self.repeatsTour = repeatsTour; self.copy = copy
  }
}

/// The hints Dew knows. Each is set off by something the person just did and shows right then, beside what it's
/// about; none repeats the tour for
/// someone who took it (the drip feed teaches what the tour did not). Copy keeps the nudge voice
/// ("Stay Lazy", "Like a todo-list", "My precious 💍"). Two short sentences at most, plain words,
/// and a hint never does the thing for the person. Short enough to stay a hint (a long card reads as a dialog): a
/// title is one line of `titleLimit` characters at most, a body `bodyLimit`.
public enum HintCatalogue {
  public static let titleLimit = 26
  public static let bodyLimit = 95

  public static let all: [HintDefinition] = [
    // MARK: Set off by what the person just did
    // Came back to Dew from another app and opened a New Page: they came to look something up, and next time Lazy
    // Search can come to them. Within a minute of coming back. Crucial: by half an hour of use.
    HintDefinition(
      id: .lazyAnywhere, priority: 5, style: .card, anchor: .lazySearchButton, on: [.newPageOpened],
      trigger: .count(.cameBackToDew, atLeast: 1, within: .seconds(60)),
      mastery: [.searchedFromAnyApp], command: .searchFromAnyApp, byUse: 30 * 60,
      copy: HintCopy(icon: "magnifyingglass", title: "Stay where you are",
                     body: "Looking something up? Press {keys} in any app and Lazy Search comes to you.")),
    // A third workspace made, or gone to: every workspace and its pages in one sheet. It points at the All workspaces
    // button. Crucial: by three hours of use, for someone with three or more.
    HintDefinition(
      id: .overview, priority: 5, style: .card, anchor: .allWorkspacesButton, on: [.workspaceCreated, .workspaceSwitched],
      trigger: .stat(.workspaces, atLeast: 3),
      masteryCommands: [.showAllWorkspaces], command: .showAllWorkspaces, byUse: 3 * 3600,
      netNeeds: .stat(.workspaces, atLeast: 3),
      copy: HintCopy(icon: "rectangle.3.group.fill", title: "The bird's-eye view",
                     body: "Lost track of a page? See every workspace and its pages at once with {keys}.",
                     bodyWithoutKey: "Lost track of a page? “Show all workspaces” in Lazy Search shows them all at once.")),
    // A page they keep coming back to (`HintSignal.keptPageRevisited`). Crucial: by an hour of use.
    HintDefinition(
      id: .lock, priority: 4, style: .card, anchor: .activePageRow, on: [.keptPageRevisited],
      trigger: .count(.keptPageRevisited, atLeast: 1, within: .session),
      mastery: [.pageLocked], command: .lockMainPage, byUse: 3600, netNeeds: .stat(.pagesInWorkspace, atLeast: 3),
      copy: HintCopy(icon: "lock.fill", title: "My precious 💍",
                     body: "Keep coming back to this page? Lock it with {keys} and it stays put, even when you Clear.",
                     bodyWithoutKey: "Keep coming back to this page? Lock it and it stays put, even when you Clear.")),
    // The page list no longer fits the sidebar: a folder when a site has three loose pages or more, then the broom,
    // then Clear.
    HintDefinition(
      id: .folder, priority: 4, style: .card, anchor: .activePageRow, on: [.pageOpened],
      trigger: .all([.stat(.pageListOverflows, atLeast: 1), .stat(.pagesOfOneSite, atLeast: 3)]),
      mastery: [.folderMade],
      copy: HintCopy(icon: "folder.fill", title: "Keep them together",
                     body: "Pages that belong together? Right-click one and pick Turn into Folder.")),
    // Tidy asks Dew (it sends the pages' titles and addresses): the hint says so, and never starts it.
    HintDefinition(
      id: .tidy, priority: 3, style: .card, anchor: .tidyBroom, on: [.pageOpened],
      trigger: .all([.stat(.pageListOverflows, atLeast: 1), .flag(.dewAgentOn)]),
      mastery: [.tidyUsed, .workspaceCleared],
      copy: HintCopy(icon: "sparkles", title: "A little breathing room",
                     body: "Too many pages? The broom asks Dew to sort them into groups, and you can undo it.")),
    // Crucial: by two hours of use, in a workspace with enough pages for it to mean something.
    HintDefinition(
      id: .clear, priority: 2, style: .card, anchor: .clearButton, on: [.pageOpened],
      trigger: .stat(.pageListOverflows, atLeast: 1),
      mastery: [.workspaceCleared], byUse: 2 * 3600, netNeeds: .stat(.unlockedPagesInWorkspace, atLeast: 6),
      copy: HintCopy(icon: "tornado", title: "Clean slate",
                     body: "Want a fresh start? Clear closes every page that isn't locked, and one undo brings them back.")),
    // The third link opened as a page of its own in one sitting.
    HintDefinition(
      id: .peek, priority: 3, style: .compact, on: [.linkOpenedPage],
      trigger: .count(.linkOpenedPage, atLeast: 3, within: .session),
      mastery: [.peekOpened],
      copy: HintCopy(icon: "eye.fill", title: "Just a peek",
                     body: "Only checking a link? ⌘⌥-click opens it over the page.")),
    // A video with sound just began: not held back by it (it's a toast, never over the page).
    HintDefinition(
      id: .popOut, priority: 3, style: .compact, on: [.videoStarted],
      trigger: .count(.videoStarted, atLeast: 1, within: .session),
      masteryCommands: [.toggleMainPagePopOut, .toggleSidePagePopOut], command: .toggleMainPagePopOut, ignores: [.media],
      copy: HintCopy(icon: "pip.fill", title: "Pocket-sized", body: "This video can float while you work: {keys}.")),
    // A page carried to another workspace by hand: a rule can do that.
    HintDefinition(
      id: .sendHome, priority: 2, style: .compact, on: [.pageMovedToWorkspace],
      trigger: .count(.pageMovedToWorkspace, atLeast: 1, within: .session),
      mastery: [.linkRuleSaved],
      copy: HintCopy(icon: "airplane.arrival", title: "Send it home",
                     body: "A site's links can land in their workspace every time: “Always open in”, in Settings.")),
    // Looked for something and left without it (`HintSignal.lookedLost`).
    HintDefinition(
      id: .history, priority: 2, style: .compact, on: [.lookedLost],
      trigger: .count(.lookedLost, atLeast: 1, within: .session),
      masteryCommands: [.lazySearchHistory], command: .lazySearchHistory,
      copy: HintCopy(icon: "clock.arrow.circlepath", title: "Time machine", body: "Everything you've opened, by day: {keys}.")),
    HintDefinition(
      id: .boomerang, priority: 2, style: .compact, on: [.flipBetweenTwoPages],
      trigger: .count(.flipBetweenTwoPages, atLeast: 1, within: .seconds(120)),
      masteryCommands: [.previousLastAccessedPage], masteryCount: 2, command: .previousLastAccessedPage,
      copy: HintCopy(icon: "arrow.uturn.backward", title: "Boomerang", body: "Back to the page you just left: {keys}.")),
    // The sidebar shown or hidden by hand.
    HintDefinition(
      id: .focus, priority: 1, style: .compact, onCommands: [.toggleLeftPanel],
      masteryCommands: [.focusMode], command: .focusMode,
      copy: HintCopy(icon: "rectangle.inset.filled", title: "Just the page", body: "Nothing but the page: {keys}.")),
    HintDefinition(
      id: .cheatSheet, priority: 1, style: .compact, on: [.commandByKey],
      trigger: .stat(.distinctKeyCommands, atLeast: 6),
      mastery: [.cheatSheetOpened], command: .toggleCheatSheet,
      copy: HintCopy(icon: "command.circle.fill", title: "Run even faster", body: "Every shortcut, in one place: {keys}.")),
    // MARK: The tour's steps again (only for someone who didn't take the tour to its end)
    HintDefinition(
      id: .doneKey, priority: 3, style: .compact, on: [.doneByPointer],
      trigger: .count(.doneByPointer, atLeast: 3, within: .session),
      mastery: [.doneByKey], masteryCount: 2, command: .doneMainPage, repeatsTour: true,
      copy: HintCopy(icon: "checkmark", title: "Like a to-do list", body: "Next time, press {keys}.")),
    HintDefinition(
      id: .findPage, priority: 3, style: .card, anchor: .lazySearchButton, on: [.switchByPointer],
      trigger: .all([.count(.switchByPointer, atLeast: 5, within: .seconds(180)), .stat(.pagesInWorkspace, atLeast: 12)]),
      mastery: [.foundPageInLazySearch], masteryCount: 2, command: .lazySearch, repeatsTour: true,
      copy: HintCopy(icon: "magnifyingglass", title: "Stay Lazy", body: "Hunting for a page? Press {keys} and type its name to jump right to it.",
                     bodyWithoutKey: "Hunting for a page? Click Lazy Search and type its name to jump right to it.")),
    HintDefinition(
      id: .workspace, priority: 2, style: .card, anchor: .workspaceRow, on: [.pageOpened],
      trigger: .all([.stat(.pagesInWorkspace, atLeast: 20), .statAtMost(.workspaces, 1)]),
      mastery: [.workspaceCreated, .workspaceSwitched], command: .createWorkspace, repeatsTour: true,
      copy: HintCopy(icon: "rectangle.3.group", title: "Room for another project",
                     body: "Pages for different things piling up? Give each project its own workspace with {keys}.",
                     bodyWithoutKey: "Pages for different things piling up? Give each project its own workspace.")),
    HintDefinition(
      id: .split, priority: 1, style: .card, anchor: .activePageRow, on: [.flipBetweenTwoPages],
      trigger: .all([.count(.flipBetweenTwoPages, atLeast: 1, within: .seconds(120)), .stat(.windowWidth, atLeast: 1000)]),
      mastery: [.sideOpened], command: .sendToSideView, repeatsTour: true,
      copy: HintCopy(icon: "rectangle.righthalf.inset.filled", title: "Two things at once",
                     body: "Flipping between two pages? Press {keys}, or drag this one to the right side, to see both.",
                     bodyWithoutKey: "Flipping between two pages? Drag this one to the right side to see both.")),
    // MARK: Per command (offered by `HintEvent.shortcutChance`, never by a signal)
    HintDefinition(
      id: .shortcut, priority: 1, style: .compact, showsWhenReduced: false,
      copy: HintCopy(icon: "keyboard.fill", title: "Next time, the shortcut!", body: "{keys}")),
    HintDefinition(
      id: .dewWay, priority: 1, style: .compact, showsWhenReduced: false,
      copy: HintCopy(icon: "keyboard.fill", title: "Next time, the Dew way!", body: "Hit {keys}")),
  ]

  public static func definition(_ id: HintID, in catalogue: [HintDefinition] = all) -> HintDefinition? {
    catalogue.first { $0.id == id }
  }
}

// MARK: - The tour

/// The tour's steps, in order: where things live, find, finish, workspaces, moving between them, two at once, ask.
/// Each is done by doing it, in the Playground. Two at once is split screen.
public enum TourStep: String, Codable, Sendable, CaseIterable {
  /// The sidebar's parts, shown empty in the Playground, each as its dashed drop area with a short line saying what it
  /// is for. Read, then "Next". Only with the Locked section (Classic sidebar off).
  case sidebar
  /// Open Lazy Search and pick the practice page.
  case lazySearch
  /// Mark a practice page done.
  case done
  /// Open the workspace row from the workspace's name: it shows that hovering or clicking the name opens the row, shows
  /// the row open, then says how to move between workspaces. Only with the workspace row (Classic sidebar off).
  case workspaceRow
  /// Go to another workspace and come back: the steps after it are in the Playground too. With the workspace row its
  /// card comes with the row open.
  case workspaces
  /// Send a practice page to the side: two pages at once. Left out in a window too narrow for two.
  case split
  /// Open Dew Agent: nothing in Dew has to be memorised, it can be asked. Left out where Ask Dew is off. Last.
  case askDew
  /// Set Up with Dew, when the person kept its tick on the welcome card after an import. No Show me: they answer it,
  /// Go ahead or Not now, and with AI off the card asks for it to be turned on first. Left out without the tick.
  case dewAgentSetup
  /// "You're all set!"
  case finale

  /// The step a tour starts at.
  public static let first = TourStep.sidebar

  /// How many cards the sidebar step has when it shows its parts one at a time (`TourScript.sidebarPart`). `locked`: the
  /// sidebar has its Locked section (Classic sidebar off); without it (a new account's sidebar) Pages and Side.
  public static func sidebarParts(locked: Bool, side: Bool = true) -> Int { TourScript.sidebarPartList(locked: locked, side: side).count }

  /// A step a ledger kept that this build doesn't have (a tour caught mid-way by an update that changed the steps)
  /// reads as the last card: never a failed read of everything that was learned.
  public init(from decoder: Decoder) throws {
    self = TourStep(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .finale
  }

  public var next: TourStep? {
    let all = Self.allCases
    guard let index = all.firstIndex(of: self), index + 1 < all.count else { return nil }
    return all[index + 1]
  }
}

public struct TourCopy: Sendable, Equatable {
  /// The small line under the title, in the step's colour. Empty: none.
  public var subtitle: String
  public var title: String
  /// `{keys}`: the step's command's keycaps. `{more}`: the ⋯ button's icon, drawn as it is, not three periods;
  /// `{done}`: a row's ✓.
  public var body: String
  /// The body when the command has no key.
  public var bodyWithoutKey: String
  /// The body when the command has no key and the control isn't on screen either (the card points at nothing).
  public var bodyWithoutControl: String?
  /// What Lazy Search's own hint line says while the step has it open (the card steps aside for it), over the bar.
  public var inLazySearch: String?
  /// The step's second half, where it has one ("Hop between them": gone to another workspace, now come back).
  /// `{keys2}`: `command2`'s keycaps.
  public var bodyAway: String?
  public var bodyAwayWithoutKey: String?
  /// The second half while Show me does it (it went there itself, and comes back by itself): no ask, no keys.
  public var bodyDemo: String?
  public var command: CommandID?
  /// `{keys2}`: a second command's keycaps (the next workspace beside the previous one).
  public var command2: CommandID?
  public var anchor: HintAnchorID?

  /// `away`: the step's second half (`bodyAway`); `demo`: Show me is doing it (`bodyDemo`).
  public func text(hasKey: Bool, hasControl: Bool = true, away: Bool = false, demo: Bool = false) -> String {
    if away, demo, let bodyDemo { return bodyDemo }
    if away, let bodyAway { return hasKey ? bodyAway : bodyAwayWithoutKey ?? bodyAway }
    if hasKey || !body.contains("{keys}") { return body }
    return hasControl ? bodyWithoutKey : bodyWithoutControl ?? bodyWithoutKey
  }
}

/// The tour's words: a subtitle in the step's colour, a big title, a line or two.
public enum TourScript {
  /// What the practice page the first step asks for is called (its title, and what the card says to type).
  public static let practicePage = "Page two"
  /// A step's words at their longest: more than a hint's (`HintCatalogue.bodyLimit`), since a step says what the thing
  /// is for before what to do.
  public static let bodyLimit = 150

  /// `dewAgent`: Ask Dew is on (Settings › AI); off, the tour has no Dew Agent step and its last card doesn't name it.
  /// `row`: the workspaces are a row that opens from the workspace's name (Classic sidebar off), not a column.
  /// The words say what each thing is for, then what to do.
  /// The sidebar step one part at a time: part `index` of `TourStep.sidebarParts`, top to bottom, each ringing its own
  /// drop area. The areas keep their usual words ("Drop here to lock"); the card says what the part is for. `locked`:
  /// the sidebar has its Locked section; without it (Classic sidebar on, as a new account starts) the step is Pages and
  /// Side (found 2026-11-18 on a fresh account: the step was left out there).
  /// `side`: the Side part too. Where Two things at once runs it teaches the side hands-on, so the part is left out
  /// there; a narrow window has no Two things at once, and keeps it.
  public static func sidebarPart(_ index: Int, locked: Bool = true, side: Bool = true) -> TourCopy {
    let parts = sidebarPartList(locked: locked, side: side)
    let at = min(max(index, 0), parts.count - 1)
    var (title, body, anchor) = parts[at]
    // The tour's first card says where they are, before its first ask (setup ends and the tour starts in a workspace
    // they've never seen).
    if at == 0 { body = "You're in the Playground. These are practice pages. " + body }
    return TourCopy(subtitle: "Where things live", title: title, body: body, bodyWithoutKey: body, command: nil, anchor: anchor)
  }

  static func sidebarPartList(locked: Bool, side: Bool = true) -> [(String, String, HintAnchorID)] {
    let all: [(String, String, HintAnchorID)] = [
      ("Locked pages", "Pages you come back to every day? Drag them here to lock them. Clear never closes them.", .sidebarLocked),
      // (Its ✓ is taught on the practice page's row, in Done: the area this card rings is empty.)
      ("Pages", "Your open pages show up here.", .sidebarPages),
      ("Side", "Want a second page next to this one? Drop it here and the two sit side by side.", .sidebarSide),
    ]
    return all.filter { (locked || $0.2 != .sidebarLocked) && (side || $0.2 != .sidebarSide) }
  }

  /// `setup`: what Set Up with Dew would sort, for its card ("your 214 pages and 1,300 bookmarks").
  public static func copy(_ step: TourStep, cohort: TourCohort, dewAgent: Bool = true, row: Bool = false, setup: SetupCounts? = nil) -> TourCopy {
    switch step {
    case .sidebar:
      let body = "Where does a page go? Wherever you drag it. The sidebar has \(row ? "three" : "two") parts, and each one tells you what it's for."
      return TourCopy(subtitle: "Where things live", title: "A place for everything", body: body, bodyWithoutKey: body,
                      command: nil, anchor: .sidebarParts)
    case .lazySearch:
      let what = "Looking for a page, a site or a command? It's all in one box."
      return TourCopy(subtitle: "One box for everything", title: "Lazy Search",
                      body: "\(what) Press {keys}, type “page two” and pick it.",
                      bodyWithoutKey: "\(what) Click it, type “page two” and pick it.",
                      inLazySearch: "Type “page two” and pick it", command: .lazySearch, anchor: .lazySearchButton)
    case .done:
      // (Pages: mark them as done with the tick.)
      let what = "Finished with a page? Mark it as done, like ticking off a to-do."
      return TourCopy(subtitle: "Like a to-do list", title: "Done",
                      body: "\(what) Press {keys}, or click its {done}.", bodyWithoutKey: "\(what) Click its {done}.",
                      command: .doneMainPage, anchor: .practiceDoneButton)
    case .workspaceRow:
      let body = cohort == .imported
        ? "Your spaces came over as workspaces, one place for each project and its pages. Hover or click the name to see them all. Click the {more} to edit one."
        : "One place for all your projects and their pages. Hover or click the name to see them all. Want to edit one? Click the {more} for its name and settings."
      return TourCopy(subtitle: "Group your pages", title: "Workspaces", body: body, bodyWithoutKey: body,
                      command: nil, anchor: .workspaceRow)
    case .workspaces:
      // Both keys, as the person has them. Gone to another one, the card asks them back: Split and Dew Agent are in the
      // Playground.
      let back = "That's a hop! Now come back to the Playground. Click it, or press {keys2}."
      let backWithoutKey = "That's a hop! Now come back to the Playground. Click it, or swipe back."
      // Show me goes there and back by itself (its second half showed Show me, then went on by
      // itself; it is timed so it reads clearly).
      let demo = "That's a hop to another workspace. And now back to the Playground…"
      // With the row: one card for the row and the hop (the two cards and the switch between them were confusing). It
      // comes with the row open, and its ⋯ lit.
      if row {
        let what = cohort == .imported ? "Your spaces came over as workspaces, one for each project." : "One place for each project and its pages."
        return TourCopy(subtitle: "Group your pages", title: "Workspaces",
                        body: "\(what) Click one to go there, or press {keys}/{keys2}. To edit one, click its {more}.",
                        bodyWithoutKey: "\(what) Click one to go there, or swipe. To edit one, click its {more}.",
                        bodyAway: back, bodyAwayWithoutKey: backWithoutKey, bodyDemo: demo,
                        command: .previousWorkspace, command2: .nextWorkspace, anchor: .homeWorkspaceTile)
      }
      let body = cohort == .imported
        ? "Your spaces came over as workspaces, one for each project. Click one, swipe, or press {keys}/{keys2} to go up and down. Try it."
        : "One place for all your projects and their pages. Click one, swipe, or press {keys}/{keys2} to go up and down. Try it."
      let without = cohort == .imported
        ? "Your spaces came over as workspaces, one for each project. Click one, or swipe, to go there. Try it."
        : "One place for all your projects and their pages. Click one, or swipe, to go there. Try it."
      return TourCopy(subtitle: "Group your pages", title: "Workspaces", body: body, bodyWithoutKey: without,
                      bodyAway: back, bodyAwayWithoutKey: backWithoutKey, bodyDemo: demo,
                      command: .previousWorkspace, command2: .nextWorkspace, anchor: .homeWorkspaceTile)
    case .split:
      // (Sent to the side with the keys, or with a drag to the right side.)
      return TourCopy(subtitle: "Side by side", title: "Two things at once",
                      body: "Need two pages at once? Press {keys} to send this one to the side, or just click and drag it to the right side.",
                      bodyWithoutKey: "Need two pages at once? Just click and drag this one to the right side of the page.",
                      command: .sendToSideView, anchor: .playgroundPageRow)
    case .askDew:
      // What to ask it: how to do something, to change something, or to get tasks done. Lazy Search finds "Ask
      // Dew Agent" by name.
      let what = "Not sure how to do something? Want a setting changed, or a task done for you?"
      // AI off: Dew Agent is still where to ask, once it's on; its button turns AI on.
      guard dewAgent else {
        let off = "\(what) Ask Dew. It needs AI on first."
        return TourCopy(subtitle: "Nothing to memorise", title: "Just ask Dew", body: off, bodyWithoutKey: off)
      }
      return TourCopy(subtitle: "Nothing to memorise", title: "Just ask Dew",
                      body: "\(what) Press {keys} and ask Dew.",
                      bodyWithoutKey: "\(what) Click Dew Agent up here and ask.",
                      bodyWithoutControl: "\(what) Type “Ask Dew” in Lazy Search.",
                      command: .toggleAssistant, anchor: .dewAgentButton)
    case .dewAgentSetup:
      // Their pages and bookmarks, sorted by Dew Agent, by their live counts; what it reads, said before it starts: it
      // asks a few questions, then shows the plan before anything moves.
      let sorts = "Dew Agent can sort \((setup?.text ?? "your pages and bookmarks")) into workspaces."
      // The card points at the prompt in Dew Agent's list: picking it is the go-ahead.
      // What it reads, said before it starts, in the tour's room.
      let what = "\(sorts) It reads them and your site visits. Pick “Set up my browser”."
      return dewAgent
        ? TourCopy(subtitle: "", title: "Let Dew Agent sort your pages", body: what, bodyWithoutKey: what, anchor: .dewAgentSetupPrompt)
        : TourCopy(subtitle: "", title: "Let Dew Agent sort your pages", body: "\(sorts) It needs AI on.",
                   bodyWithoutKey: "\(sorts) It needs AI on.")
    case .finale:
      // What stays with them: tips that come when they fit, and asking. (Where Ask Dew is off: Lazy Search.)
      let body = dewAgent
        ? "That's the tour, so the Playground goes away now. Dew will show you a new trick when it fits what you're doing. Stuck? Ask Dew."
        : "That's the tour, so the Playground goes away now. Dew will show you a new trick when it fits what you're doing. Lazy Search has every command."
      return TourCopy(subtitle: "", title: "You're all set!", body: body, bodyWithoutKey: body)
    }
  }
}
