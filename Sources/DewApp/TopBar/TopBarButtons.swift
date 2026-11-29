import AppKit
import DewCore

/// "Your buttons" (`ButtonLayout`): what a place's buttons show now and what they do. A built-in in its own place is
/// drawn by the view made for it there (the top bar's `TopBarRightButtons.home`, the title pill's own), so it never
/// drifts from what the bar always did; anywhere else, and from a "…" list, it runs its command (`BuiltIn.command`).
@MainActor
enum BarButtons {
  /// Whether a built-in's rule lets it show now, in either bar: downloads while there are some, Dew Agent unless Ask Dew is
  /// off in Settings › AI (it shows while its chat is open or a reword runs, to say so; `A` still says it's off).
  static func applies(_ b: ButtonLayout.BuiltIn, app: AppState) -> Bool {
    switch b {
    case .downloads: return app.downloads.hasDownloads
    case .dewAgent:
      return (app.rightPanel.showing && app.rightPanel.sideViewType == .assistant) || app.mainPaneTab?.liveState.isDewAgentRewording == true
        || app.backend?.ai.isOn(.chat) != false
    default: return true
    }
  }

  /// Whether a command runs here now (the command bar offers its row): one of the person's own that's off, for another
  /// workspace, or an AI one with Ask Dew off doesn't. A hidden one doesn't count toward `ButtonLayout.maxOwnButtons`.
  static func runs(_ id: CommandID, app: AppState) -> Bool { app.commandSystem?.env.row(id) != nil }

  /// A command's glyph as a button: its row's, but New page's magnifier (its command-bar row's) would read as a second
  /// Lazy Search on a bar, so it's a plus there.
  static func icon(_ id: CommandID, row: CommandRow?) -> IconSpec {
    if id == .newPage { return .symbol("plus") }
    return row?.icon ?? .symbol("command")
  }

  /// The layout's `Counting`, as the editor checks a place's room.
  static func counting(_ app: AppState) -> ButtonLayout.Counting { { runs($0, app: app) } }

  /// A place's buttons that show now (by their rule), spaces only between two of them. Back and forward and reload are
  /// the title pill's to place (`TitleBarPill`); they're left out here.
  static func shown(_ place: ButtonLayout.Place, app: AppState) -> [ButtonLayout.Item] {
    ButtonLayout.spacedOut(app.preferences.buttonLayout.items(place).filter { item in
      switch item {
      case .builtIn(.backForward), .builtIn(.reload): return place != .titleBar && item == .builtIn(.reload)
      // Drawn by the sidebar's row itself, first (`TopBarLeftSegment`).
      case .builtIn(.sidebarToggle): return false
      case .builtIn(let b): return applies(b, app: app)
      case .command(let id): return runs(id, app: app)
      case .space: return true
      case .unknown: return false
      }
    })
  }

  /// Runs a button away from its own place, or from a "…" list: its command, as the command bar runs it.
  static func run(_ item: ButtonLayout.Item, app: AppState) {
    guard let command = item.command else { return }
    app.commandSystem?.env.run(command)
  }

  /// A button's name in lists, tooltips and VoiceOver: a built-in's, a command's row's, or, for one of the person's own
  /// that can't run here, its name in the library (never its id).
  static func title(_ item: ButtonLayout.Item, app: AppState) -> String {
    describe(item, env: app.commandSystem?.env, library: app.library).title
  }

  /// The glyph a built-in shows away from its own place, as it is now: focus mode's target while on, Dew Agent filled while
  /// its chat shows or a reword runs, reload's stop while loading.
  static func liveIcon(_ b: ButtonLayout.BuiltIn, app: AppState) -> IconSpec {
    switch b {
    case .focusMode: return .symbol(app.focus.focusMode ? "target" : "circle.circle")
    case .dewAgent:
      let active = (app.rightPanel.showing && app.rightPanel.sideViewType == .assistant) || app.mainPaneTab?.liveState.isDewAgentRewording == true
      return .custom(active ? "dew.sparkle.filled" : "dew.sparkle")
    case .reload: return .symbol((app.mainPaneTab ?? app.focusedTab)?.liveState.displaysLoading == true ? "xmark" : "arrow.clockwise")
    default: return b.icon
    }
  }

  /// A built-in's tooltip away from its own place, as its own says it.
  static func toolTip(_ b: ButtonLayout.BuiltIn, app: AppState) -> DewToolTip {
    switch b {
    case .focusMode:
      return DewToolTip("\(app.focus.focusMode ? "Leave" : "Enter") focus mode",
                        shortcut: app.focus.focusMode ? app.keycaps(Shortcut(.escape, .command)) : app.keycaps(.focusMode))
    case .splitScreen: return DewToolTip("\(app.rightPanel.showing ? "Close" : "Open") side page", shortcut: app.keycaps(.toggleRightPanel))
    case .downloads:
      let showing = app.rightPanel.showing && app.rightPanel.sideViewType == .downloadManager
      return DewToolTip(showing ? "Hide downloads" : "Show downloads")
    case .reload:
      let loading = (app.mainPaneTab ?? app.focusedTab)?.liveState.displaysLoading == true
      return DewToolTip(loading ? "Stop loading" : "Reload page", shortcut: app.keycaps(.reloadPage))
    default: return DewToolTip(b.title, shortcut: app.keycaps(b.command))
    }
  }

  /// A new group at downloads, and at the side page's button unless downloads is just before it (the cluster's two
  /// groups as they always were).
  static func groups(_ items: [ButtonLayout.Item]) -> [[ButtonLayout.Item]] {
    var groups: [[ButtonLayout.Item]] = []
    for item in items {
      let starts = item == .builtIn(.downloads) || (item == .builtIn(.splitScreen) && groups.last?.last != .builtIn(.downloads))
      if starts || groups.isEmpty, groups.last?.isEmpty != true { groups.append([]) }
      groups[groups.count - 1].append(item)
    }
    return groups
  }
}

/// The variants a place may be drawn as, most buttons first (the place shows the first that fits: `TopBarRightButtons`
/// and the title pill pick it from their room, the sidebar's row by `ViewThatFits`): its first `keep` buttons and, when
/// some folded, a "…" listing the rest. The last keeps none.
struct ButtonFold: Identifiable {
  let shown: [ButtonLayout.Item]
  let folded: [ButtonLayout.Item]
  /// Ask Dew shows its glyph on its key, not its words (`dewAgentWords` variants: the sidebar's row too narrow for them).
  var compactDewAgent = false
  /// How many folded: the variant with none folded is the same view whatever comes or goes (a download starting, a
  /// button added), so the place's buttons aren't torn down and rebuilt, and they glide (keyed by how many showed, a
  /// download starting would rebuild the whole cluster).
  var id: Int { folded.count * 2 + (compactDewAgent ? 1 : 0) }

  /// The most buttons first. `dewAgentWords` (the sidebar's row, where Ask Dew says its name): each fold with Ask Dew
  /// shown comes with its words, then with its glyph, before one more button folds (the narrowest sidebar keeps Ask Dew
  /// and Lazy Search whole).
  static func variants(_ items: [ButtonLayout.Item], dewAgentWords: Bool = false) -> [ButtonFold] {
    var out: [ButtonFold] = []
    var seen = Set<Int>()
    for keep in stride(from: items.count, through: 0, by: -1) {
      let (shown, folded) = ButtonLayout.fold(items, keep: keep)
      // A space folding with its neighbour gives the same variant twice.
      guard seen.insert(folded.count).inserted else { continue }
      out.append(ButtonFold(shown: shown, folded: folded))
      if dewAgentWords, shown.contains(.builtIn(.dewAgent)) { out.append(ButtonFold(shown: shown, folded: folded, compactDewAgent: true)) }
    }
    return out
  }
}

// MARK: - The "…" lists' rows (`ButtonOverflowList`)

extension BarButtons {
  /// The clicked list is the key window: the command runs in the window it came from (its modals show only in the
  /// active window), so that one is key again first. Only when the list's own popover is key (not another Dew window).
  static func giveKeyBack(_ app: AppState) {
    guard let window = app.window, let key = NSApp.keyWindow, key.parent === window else { return }
    window.makeKey()
  }

  /// A button's name, glyph and shortcut. One of the person's own whose command can't run here is named from the library
  /// (`UserCommands.name`), never shown as its id. (A newer build's token has no button: it isn't drawn.)
  static func describe(_ item: ButtonLayout.Item, env: CommandEnvironment?,
                       library: BrowserLibrary? = nil) -> (title: String, icon: IconSpec, shortcut: [String]) {
    if case .builtIn(let b) = item {
      return (b.title, b.icon, env?.shortcuts.keycaps(for: b.command) ?? [])
    }
    if item.isSpace { return ("Space", .symbol("square.dashed"), []) }
    if case .command(let id) = item, let env, let row = env.row(id) {
      return (row.title, BarButtons.icon(id, row: row), env.rowShortcutStrings(id, row: row))
    }
    if case .command(let id) = item, let named = UserCommands.name(of: id, in: library) {
      return (named.title, .symbol(named.emoji), [])
    }
    if case .command = item { return ("A command", .symbol("command"), []) }
    return (item.token, .symbol("command"), [])
  }

  static func isDisabled(_ item: ButtonLayout.Item, env: CommandEnvironment?) -> Bool {
    guard case .command(let id) = item else { return false }
    return env?.row(id)?.disabled ?? true
  }
}
