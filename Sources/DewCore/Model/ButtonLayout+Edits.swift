import Foundation

/// `dew buttons` and Dew Agent's `buttons` tool: one change to the layout, by name, held to
/// the layout's own rules (`place`, `remove`, `restore`), so the command line, Dew Agent and Customize Buttons can't
/// disagree on what's allowed. The app resolves names (a command by its id or title, as `dew run` does) and applies the
/// result as Customize Buttons does, to the synced preference, with Undo.
public enum ButtonEdit: Equatable, Sendable {
  /// A button into a place (nil: a command's at the top bar's end, a built-in's back where it goes), after `after`
  /// (nil: at the end). A built-in that's hidden is shown there; a button already on another bar moves there (no place:
  /// it stays where it is).
  case add(ButtonLayout.Item, in: ButtonLayout.Place?, after: ButtonLayout.Item?)
  /// A built-in into Hidden; a command or a space off its bar.
  case hide(ButtonLayout.Item)
  /// A hidden built-in back where it goes by default (or into `in`, after `after`); a command as `add`.
  case show(ButtonLayout.Item, in: ButtonLayout.Place?, after: ButtonLayout.Item?)
  /// A button already on a bar into `in`, after `after` (nil: at the end).
  case move(ButtonLayout.Item, in: ButtonLayout.Place, after: ButtonLayout.Item?)
  /// Dew's own buttons, as Reset to default (the person's icons stay).
  case reset
  /// A part of the sidebar hidden or shown again (`ButtonLayout.Part`).
  case hidePart(ButtonLayout.Part)
  case showPart(ButtonLayout.Part)
  /// The icon of a button's command, wherever its buttons and rows are (nil: Dew's own back).
  case icon(ButtonLayout.Item, CommandIcon?)
  /// Dew's own icons for every command (the places stay).
  case resetIcons

  /// `icon`'s new icon as `dew buttons icon --icon` takes it: its token, or `default` for Dew's.
  public var iconArgument: String {
    if case .icon(_, let icon) = self { return icon?.token ?? "default" }
    return ""
  }

  /// The verb as typed after `dew buttons`.
  public var verb: String {
    switch self {
    case .add: return "add"
    case .hide, .hidePart: return "hide"
    case .show, .showPart: return "show"
    case .move: return "move"
    case .reset: return "reset"
    case .icon: return "icon"
    case .resetIcons: return "reset-icons"
    }
  }
}

/// An edit's outcome: the layout after it, what changed ("Added Lock page to the top bar"), and the same as a question
/// for a card ("Add Lock page to the top bar?") with its button ("Add").
public struct ButtonEditResult: Equatable, Sendable {
  public var layout: ButtonLayout
  public var summary: String
  public var ask: String
  public var button: String
}

/// Why an edit didn't change anything: it can't be done (`refused`), or it's already so (`refused == false`).
public struct ButtonEditProblem: Error, Equatable, Sendable, CustomStringConvertible {
  public var message: String
  /// False: nothing to do (already there, already hidden), which isn't a failure.
  public var refused: Bool
  public init(_ message: String, refused: Bool = true) { self.message = message; self.refused = refused }
  public var description: String { message }
}

extension ButtonLayout.Place {
  /// `top`, `pill` (the title pill) or `sidebar`, as `dew buttons --in` takes them, and the names people use for them.
  public static func named(_ text: String) -> ButtonLayout.Place? {
    var key = text.lowercased().filter { $0.isLetter }
    if key.hasPrefix("the"), key.count > 3, named(String(key.dropFirst(3))) != nil { key.removeFirst(3) }
    switch key {
    case "top", "topbar", "toolbar": return .topBar
    case "pill", "title", "titlebar", "titlepill", "url", "urlbar", "addressbar": return .titleBar
    case "sidebar", "side", "sidebarrow", "sidebartop", "topofthesidebar", "sidebarstoprow", "sidebartoprow": return .sidebar
    case "sidebarbottom", "bottomofthesidebar", "sidebarsbottomrow", "sidebarbottomrow", "bottomrow", "footer", "sidebarfooter",
         "bottom":
      return .sidebarBottom
    case "sidebaractions", "actions", "aboveyourpages", "abovethepages", "abovepages", "rowaboveyourpages", "nexttoclear",
         "clearrow", "clearline":
      return .sidebarActions
    case "pagerow", "pagerows", "page", "pages", "tab", "tabs", "tabrow", "tabrows", "everypagesrow", "eachpagesrow", "everypagerow",
         "eachpagerow", "pagesrows", "pagesrow", "rowsofpages", "rowsofmypages", "myrows", "mytabs", "mypages", "pageline", "pagelines",
         "rows", "pagesinthesidebar", "tabsinthesidebar":
      return .pageRow
    default: return nil
    }
  }

  /// `top`, `pill`, `sidebar`, `sidebar-bottom`, `sidebar-actions`, `page-row`.
  public var argument: String {
    switch self {
    case .topBar: return "top"
    case .titleBar: return "pill"
    case .sidebar: return "sidebar"
    case .sidebarBottom: return "sidebar-bottom"
    case .sidebarActions: return "sidebar-actions"
    case .pageRow: return "page-row"
    }
  }

  /// Every place as `--in` takes it: "top, pill, sidebar, sidebar-bottom, sidebar-actions or page-row".
  public static var arguments: String {
    let all = allCases.map(\.argument)
    return all.dropLast().joined(separator: ", ") + " or " + all.last!
  }

  /// Where a button is, in a sentence: "in the top bar", "at the top of the sidebar", "in the row above your pages",
  /// "on every page's row".
  public var inPhrase: String {
    switch self {
    case .sidebar, .sidebarBottom: return "at \(phrase)"
    case .pageRow: return "on \(phrase)"
    default: return "in \(phrase)"
    }
  }

  /// In a sentence: "the top bar", "the top of the sidebar" (so it reads apart from the sidebar's other two), "every
  /// page's row".
  public var phrase: String {
    switch self {
    case .topBar, .titleBar: return "the \(title.lowercased())"
    case .sidebar: return "the top of the sidebar"
    case .sidebarBottom: return "the bottom of the sidebar"
    case .sidebarActions: return "the row above your pages"
    case .pageRow: return "every page's row"
    }
  }
}

extension ButtonLayout.BuiltIn {
  /// A built-in by its id or its name ("splitScreen", "Side page"), or a name people use for it ("split screen").
  public static func named(_ text: String) -> ButtonLayout.BuiltIn? {
    let key = text.lowercased().filter { $0.isLetter }
    if let b = allCases.first(where: { $0.rawValue.lowercased() == key || $0.title.lowercased().filter(\.isLetter) == key }) { return b }
    switch key {
    case "focus": return .focusMode
    case "dewagent", "assistant": return .dewAgent
    case "splitscreen", "split", "sidepanel": return .splitScreen
    case "back", "forward", "backforward", "backandforwardbuttons": return .backForward
    case "link": return .copyLink
    case "sidebarbutton", "sidebartoggle": return .sidebarToggle
    case "search": return .lazySearch
    case "allworkspacesbutton", "workspaces": return .allWorkspaces
    case "quick", "quickworkspace", "junk": return .junkDrawer
    case "agents", "agentsworkspace", "agentshub", "hub": return .agentHub
    case "recent", "recentworkspace", "lastworkspace", "previousworkspace", "backtoworkspace", "backtolastworkspace": return .recentWorkspace
    case "plus", "create", "newbutton", "newmenu", "createbutton", "createmenu": return .create
    case "broom", "organize", "tidybutton": return .tidy
    case "clearbutton", "cleanup": return .clear
    case "options", "pagemenu", "pagesmenu", "more", "moreoptions", "dots", "threedots", "thethreedots", "ellipsis", "morebutton",
         "optionsbutton", "pageoptionsbutton", "dotsbutton", "threedotsbutton":
      return .pageMenu
    case "pin", "pinbutton", "pagepin", "pinicon", "pinmark", "thepin", "pushpin":
      return .pagePin
    case "done", "donebutton", "markdone", "markasdonebutton", "check", "checkmark", "checkbutton", "checkmarkbutton", "tick",
         "tickbutton", "thecheckmark", "thecheck":
      return .pageDone
    default: return nil
    }
  }
}

extension ButtonLayout.Part {
  /// A part by its id or name, or a name people use for it ("the favorites box", "New Page").
  public static func named(_ text: String) -> ButtonLayout.Part? {
    let key = text.lowercased().filter { $0.isLetter }
    if let part = allCases.first(where: { $0.rawValue.lowercased() == key || $0.title.lowercased().filter(\.isLetter) == key }) { return part }
    switch key {
    case "addfavorite", "favorites", "favoritesbox", "addbox", "addfavoritesbox", "theaddfavoritesbox", "thefavoritesbox",
         "addapplets", "addapplet", "appletsbox":
      return .addFavorites
    case "newpage", "thenewpagerow", "newpagebutton", "newpageline", "newtabrow", "newtab":
      return .newPageRow
    case "renamehint", "therenamehint", "doubleclicktorename", "renamenudge", "renametip", "renamelabel",
         "renamecaption", "doubleclicktorenamehint", "doubleclicktorenametext", "renametext", "renameprompt", "therenamenudge",
         "therenametip", "therenametext":
      return .renameHint
    default: return nil
    }
  }
}

extension ButtonLayout {
  /// A button as the list shows it: where it is, and whether it shows now.
  public struct Entry: Equatable, Sendable {
    public enum State: String, Sendable {
      /// On its bar and drawn.
      case shown
      /// On its bar, drawn only when its rule allows (downloads while there are some, a command that can run here).
      case whenNeeded
      /// A built-in in Hidden.
      case hidden
    }
    public var item: Item
    public var title: String
    /// Nil: hidden.
    public var place: Place?
    public var state: State
    /// The person's icon for its command; nil: Dew's.
    public var icon: CommandIcon? = nil
  }

  /// Every button, place by place in order, then the hidden built-ins. `title` names one; `showsNow` says whether a
  /// button on a bar is drawn now (its rule). Spaces are listed as "space".
  public func entries(title: (Item) -> String, showsNow: (Item) -> Bool) -> [Entry] {
    var out: [Entry] = []
    for place in Place.allCases {
      for item in items(place) {
        if case .unknown = item { continue }
        let name = item.isSpace ? "space" : title(item)
        out.append(Entry(item: item, title: name, place: place, state: item.isSpace || showsNow(item) ? .shown : .whenNeeded,
                         icon: item.command.flatMap { icons[$0] }))
      }
    }
    for b in hiddenBuiltIns { out.append(Entry(item: .builtIn(b), title: title(.builtIn(b)), place: nil, state: .hidden, icon: icons[b.command])) }
    return out
  }

  /// `item` as named for `place`: a bar's built-in named for a page row is its command there, one of the person's own
  /// (`applying` adds it so), so hiding "Copy link" on page rows takes that one away and leaves the title bar's.
  public static func item(_ item: Item, for place: Place?) -> Item {
    guard place == .pageRow, case .builtIn(let b) = item, Place.bars.contains(b.defaultPlace) else { return item }
    return .command(b.command)
  }

  /// The layout after `edit`, and what changed in a few words ("Added Lock page to the top bar"), or why not.
  /// `title` names a button; `counting` is the layout's (which of the person's own count toward a place's limit).
  /// `actsOnPage`: which of the person's commands a page row takes (`PageCommands`, with their own commands looked up).
  public func applying(_ edit: ButtonEdit, title: (Item) -> String, counting: Counting = { _ in true },
                       actsOnPage: ActsOnPage = { PageCommands.acts($0) }) throws -> ButtonEditResult {
    var layout = self
    func name(_ item: Item) -> String { item.isSpace ? "A space" : title(item) }
    func current(_ item: Item) -> Place? { item.isSpace ? nil : Place.allCases.first { items($0).contains(item) } }
    /// The button `after` is followed by in `place` (nil: `after` is last, or none was named).
    /// The row above the pages takes a button at its start, left of Tidy, when none was named; a page row just before ⋯.
    func before(_ after: Item?, in place: Place) throws -> Item? {
      guard let after else {
        // A page row's own go just before ⋯ (after the person's own already there); hidden, at the row's start.
        if place == .pageRow, items(place).contains(.builtIn(.pageMenu)) { return .builtIn(.pageMenu) }
        return place == .sidebarActions || place == .pageRow ? items(place).first { !$0.isSpace } : nil
      }
      let list = items(place)
      guard let i = list.firstIndex(of: after) else { throw ButtonEditProblem("\(name(after)) isn't \(place.inPhrase).") }
      return list.indices.contains(i + 1) ? list[i + 1] : nil
    }
    func done(_ summary: String, _ ask: String, _ button: String) -> ButtonEditResult {
      ButtonEditResult(layout: layout, summary: summary, ask: ask + "?", button: button)
    }
    func explain(_ refusal: Refusal, _ item: Item) -> ButtonEditProblem {
      switch refusal {
      case .full(let place):
        return ButtonEditProblem("\(place.phrase.prefix(1).uppercased() + place.phrase.dropFirst()) is full: it takes \(Self.maxOwnButtons(in: place)) of your own buttons.")
      case .fixed(.sidebarToggle): return ButtonEditProblem("The sidebar button stays at the sidebar's left.")
      case .fixed(.allWorkspaces): return ButtonEditProblem("All workspaces stays at the bottom of the sidebar, on its left.")
      case .fixed(.create): return ButtonEditProblem("New stays at the bottom of the sidebar, on its right.")
      case .fixed(.pageMenu): return ButtonEditProblem("Page options stays where it is on every page's row: it can be hidden, not moved.")
      case .fixed: return ButtonEditProblem("Back and forward stay at the title bar's left.")
      case .home(let b):
        // A page row's own has a command that can be a button anywhere: say which.
        if let command = b.pageCommand {
          return ButtonEditProblem("\(name(.builtIn(b))) stays \(b.defaultPlace.inPhrase); \(title(.command(command))) can be a button anywhere.")
        }
        return ButtonEditProblem("\(name(.builtIn(b))) stays \(b.defaultPlace.inPhrase).")
      case .edge: return ButtonEditProblem("A space goes between two buttons.")
      case .already(let place): return ButtonEditProblem("\(name(item)) is already \(place.inPhrase): move it from there.")
      case .notOnePage(let id):
        return ButtonEditProblem("A page row's buttons act on that row's page, and \(title(.command(id))) doesn't: it can go in the top bar or the title bar.")
      case .noSpace: return ButtonEditProblem("Page rows have no room for a space.")
      }
    }
    /// Into `place` before `before`, from wherever it is.
    func put(_ item: Item, in place: Place, before: Item?) throws {
      if let refusal = layout.place(item, in: place, before: before, from: current(item), counting: counting, actsOnPage: actsOnPage) {
        throw explain(refusal, item)
      }
    }
    /// A button on a bar into `place` after `after` (nil: at the end): `move`, and `add` or `show` of one already on a bar.
    func moved(_ item: Item, to place: Place, after: Item?) throws -> ButtonEditResult {
      if after == item { throw ButtonEditProblem("Name another button for after.") }
      try put(item, in: place, before: try before(after, in: place))
      guard layout != self else { throw ButtonEditProblem("\(name(item)) is already there.", refused: false) }
      return done("Moved \(name(item)) to \(place.phrase)", "Move \(name(item)) to \(place.phrase)", "Move")
    }

    var edit = edit
    // A bar's built-in named for a page row ("put Copy link on my tabs"): its command, as one of the person's own there,
    // and the bar keeps its button; one whose command doesn't act on a page is refused, by the built-in's name.
    switch edit {
    case .add(.builtIn(let b), .pageRow?, let after), .show(.builtIn(let b), .pageRow?, let after), .move(.builtIn(let b), .pageRow, let after):
      guard Place.bars.contains(b.defaultPlace) else { break }
      guard actsOnPage(b.command) else {
        throw ButtonEditProblem("A page row's buttons act on that row's page, and \(name(.builtIn(b))) doesn't: it can go in the top bar or the title bar.")
      }
      edit = .add(.command(b.command), in: .pageRow, after: after)
    default: break
    }

    switch edit {
    case .hidePart(let part):
      guard !hides(part) else { throw ButtonEditProblem("\(part.title) is already hidden.", refused: false) }
      layout.set(part, hidden: true)
      return done("Hid \(part.phrase)", "Hide \(part.phrase)", "Hide")

    case .showPart(let part):
      guard hides(part) else { throw ButtonEditProblem("\(part.title) is already shown.", refused: false) }
      layout.set(part, hidden: false)
      return done("Put back \(part.phrase)", "Put back \(part.phrase)", "Put back")

    case .reset:
      guard !placesAreStandard else { throw ButtonEditProblem("Your buttons are already Dew's own.", refused: false) }
      layout = resettingPlaces
      return done("Put back Dew's own buttons", "Put back Dew's own buttons", "Reset")

    case .icon(let item, let icon):
      if item == .builtIn(.backForward) { throw ButtonEditProblem("Back and forward keep their arrows.") }
      // The sidebar rows' own (a workspace's button, All workspaces, New, Tidy, Clear) draw their own look, and some share
      // a command with another (the workspaces' buttons and All workspaces): an icon there would land elsewhere.
      if case .builtIn(let b) = item, !Place.bars.contains(b.defaultPlace) {
        throw ButtonEditProblem("\(name(item)) keeps its own look in the sidebar.")
      }
      guard let command = item.command else { throw ButtonEditProblem("Name the button whose icon changes.") }
      let named = name(item)
      guard let icon else {
        guard icons[command] != nil else { throw ButtonEditProblem("\(named) already has Dew's icon.", refused: false) }
        layout.setIcon(nil, for: command)
        return done("Put back the icon for \(named)", "Put back the icon for \(named)", "Put back")
      }
      let shown = CommandIcons.describe(icon)
      guard icons[command] != icon else { throw ButtonEditProblem("\(named) already shows \(shown).", refused: false) }
      guard layout.setIcon(icon, for: command) else {
        throw ButtonEditProblem("That's \(Self.maxIcons) icons already: put one back first.")
      }
      return done("\(named) now shows \(shown)", "Use \(shown) for \(named)", "Use")

    case .resetIcons:
      guard !icons.isEmpty else { throw ButtonEditProblem("Every button already has Dew's icon.", refused: false) }
      let count = icons.count
      layout.resetIcons()
      return done("Put back Dew's icons", "Put back Dew's icons for \(count) command\(count == 1 ? "" : "s")", "Put back")

    case .hide(let item):
      if case .builtIn(let b) = item, !b.removable { throw ButtonEditProblem("The sidebar button can't be hidden: it brings the sidebar back.") }
      guard !item.isSpace else { throw ButtonEditProblem("Name the button to hide.") }
      guard let place = current(item) else {
        if case .builtIn = item { throw ButtonEditProblem("\(name(item)) is already hidden.", refused: false) }
        throw ButtonEditProblem("\(name(item)) isn't on a bar.", refused: false)
      }
      layout.remove(item, from: place)
      if case .builtIn = item { return done("Hid \(name(item))", "Hide \(name(item))", "Hide") }
      return done("Removed \(name(item)) from \(place.phrase)", "Remove \(name(item)) from \(place.phrase)", "Remove")

    case .add(let item, let place, let after), .show(let item, let place, let after):
      if item.isSpace {
        let place = place ?? .topBar
        guard after != nil else { throw ButtonEditProblem("Say which button the space goes after.") }
        try put(.newSpace, in: place, before: try before(after, in: place))
        return done("Added a space to \(place.phrase)", "Add a space to \(place.phrase)", "Add")
      }
      if case .builtIn(let b) = item {
        if !b.movable {
          guard !contains(b) else { throw ButtonEditProblem("\(name(item)) is already shown, \(b.defaultPlace.inPhrase).", refused: false) }
          guard place == nil || place == b.defaultPlace, after == nil else { throw explain(.fixed(b), item) }
          layout.restore(b)
          return done("Put back \(name(item))", "Put back \(name(item))", "Put back")
        }
        if let now = current(item) {
          // No place: where it is (after another button there: a move along its bar).
          let target = place ?? now
          guard target != now || after != nil else { throw ButtonEditProblem("\(name(item)) is already shown, \(now.inPhrase).", refused: false) }
          // Asked for somewhere else: that's a move.
          return try moved(item, to: target, after: after)
        }
        if place == nil, after == nil {
          layout.restore(b)
          return done("Put back \(name(item)) \(b.defaultPlace.inPhrase)", "Put back \(name(item)) \(b.defaultPlace.inPhrase)", "Put back")
        }
        let target = place ?? b.defaultPlace
        try put(item, in: target, before: try before(after, in: target))
        return done("Put back \(name(item)) \(target.inPhrase)", "Put back \(name(item)) \(target.inPhrase)", "Put back")
      }
      // A command: one button per command. No place: where it is already, else the top bar's end.
      let target = place ?? current(item) ?? .topBar
      if let now = current(item) {
        guard now != target || after != nil else { throw ButtonEditProblem("\(name(item)) is already \(now.inPhrase).", refused: false) }
        // One button per command: asked for somewhere else, it moves there.
        return try moved(item, to: target, after: after)
      }
      try put(item, in: target, before: try before(after, in: target))
      return done("Added \(name(item)) to \(target.phrase)", "Add \(name(item)) to \(target.phrase)", "Add")

    case .move(let item, let place, let after):
      guard !item.isSpace else { throw ButtonEditProblem("Name the button to move.") }
      if case .builtIn(let b) = item, !b.movable { throw explain(.fixed(b), item) }
      if case .builtIn(let b) = item, b.staysHome, place != b.defaultPlace { throw explain(.home(b), item) }
      guard current(item) != nil else {
        if case .builtIn = item { throw ButtonEditProblem("\(name(item)) is hidden: show it first.") }
        throw ButtonEditProblem("\(name(item)) isn't on a bar: add it instead.")
      }
      return try moved(item, to: place, after: after)
    }
  }
}

extension ButtonLayout.BuiltIn {
  /// The guide anchor (`UIAnchors.catalogue`) its button carries wherever it sits: in its own place, moved to another
  /// (the title pill, the sidebar's row, the top bar) or folded into a "…" (the "…" carries it then). Nil: guides don't
  /// point at it.
  @MainActor public var anchorID: String? { Self.anchored[self] }

  /// Worked out once: a bar asks on every layout.
  @MainActor private static let anchored: [ButtonLayout.BuiltIn: String] = Dictionary(uniqueKeysWithValues: allCases.compactMap { b in
    let id = "topbar.\(b.rawValue)"
    return UIAnchors.shellAnchors.contains { $0.matches(id) } ? (b, id) : nil
  })
}

extension ButtonLayout {
  /// The guide anchors of the built-ins among `items` (a "…"'s folded buttons).
  @MainActor public static func anchorIDs(_ items: [Item]) -> [String] {
    items.compactMap { if case .builtIn(let b) = $0 { return b.anchorID } else { return nil } }
  }
}
