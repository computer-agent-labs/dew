import XCTest
@testable import DewCore

/// App scopes: places inside web apps read from history, their search and actions.
@MainActor
final class AppScopesTests: XCTestCase {
  private func entry(_ url: String, _ title: String, score: Double = 100) -> HistoryEntry {
    HistoryEntry(url: URL(string: url)!, lastVisitTitle: title, visitScore: score, lastVisit: Date())
  }

  func testSlackWorkspacesChannelsAndDMs() {
    let history = [
      entry("https://app.slack.com/client/T01ABC/C02GEN", "general (Channel) - Northwind Labs - Slack", score: 900),
      entry("https://app.slack.com/client/T01ABC/C02GEN/thread/C02GEN-123",
            "general (Channel) - Northwind Labs - Slack", score: 50),
      entry("https://app.slack.com/client/T01ABC/D03JANE", "Jane Doe (DM) - Northwind Labs - Slack", score: 400),
      entry("https://app.slack.com/client/T01ABC", "Northwind Labs - Slack", score: 300),
      entry("https://app.slack.com/client/T09XYZ/C05ANN", "announcements (Channel) - Other Co - Slack", score: 10),
      entry("https://slack.com/pricing", "Pricing | Slack", score: 5),
      // An unread count standing in for the title: no row of its own, and no "2 new items" place.
      entry("https://app.slack.com/client/T01ABC/C07RAND", "2 new items - Northwind Labs - Slack", score: 30),
      entry("https://app.slack.com/client/T01ABC/C07RAND", "* random (Channel) - 3 new items - Northwind Labs - Slack",
            score: 20),
    ]
    let places = AppScopes.places(appID: "slack", history: history, tabs: [])
    XCTAssertEqual(places.first, AppPlace(kind: "Channel", name: "general", url: URL(string: "https://app.slack.com/client/T01ABC/C02GEN")!,
                                         detail: "Northwind Labs", score: 950, lastVisit: places.first?.lastVisit),
                   "a channel's addresses merged")
    XCTAssertTrue(places.contains { $0.kind == "DM" && $0.name == "Jane Doe" && $0.detail == "Northwind Labs" })
    XCTAssertTrue(places.contains { $0.kind == "Workspace" && $0.name == "Northwind Labs" &&
                                    $0.url.absoluteString == "https://app.slack.com/client/T01ABC" })
    XCTAssertTrue(places.contains { $0.name == "announcements" && $0.detail == "Other Co" })
    XCTAssertFalse(places.contains { $0.name.contains("Pricing") }, "a page that isn't a place")
    XCTAssertFalse(places.contains { $0.name.contains("new items") })
    XCTAssertEqual(places.filter { $0.url.absoluteString.hasSuffix("C07RAND") }.map(\.name), ["random"], "one row, its real name")
    XCTAssertEqual(places.first { $0.name == "random" }?.detail, "Northwind Labs",
                   "an unread count isn't the workspace")
  }

  func testGitHubNotionLinearAndTheGenericReading() {
    let gh = AppScopes.places(appID: "github", history: [
      entry("https://github.com/northwind/dew/pull/12", "Fix the bar by someone · Pull Request #12 · northwind/dew"),
      entry("https://github.com/northwind/dew/tree/main/Sources", "dew/Sources at main · northwind/dew"),
      entry("https://github.com/settings/profile", "Your profile"),
    ], tabs: [])
    XCTAssertEqual(Set(gh.map(\.kind)), ["Pull request", "Repository"])
    let gist = AppScopes.places(appID: "github", history: [entry("https://gist.github.com/alice/0123456789abcdef", "setup.sh")], tabs: [])
    XCTAssertEqual(gist.first?.kind, "Gist")
    XCTAssertEqual(gist.first?.url.host(), "gist.github.com", "a gist isn't read as a repository")
    // Two documents with one name are two places.
    let docs = AppScopes.places(appID: "figma", history: [entry("https://www.figma.com/design/a/Untitled", "Untitled – Figma"),
                                                           entry("https://www.figma.com/design/b/Untitled", "Untitled – Figma")], tabs: [])
    XCTAssertEqual(docs.count, 2)
    XCTAssertTrue(gh.contains { $0.name == "Fix the bar" && $0.detail == "northwind/dew #12" })
    XCTAssertTrue(gh.contains { $0.name == "northwind/dew" })
    let notion = AppScopes.places(appID: "notion", history: [
      entry("https://www.notion.so/northwind/Roadmap-0123456789abcdef0123456789abcdef", "Roadmap"),
    ], tabs: [])
    XCTAssertEqual(notion.first?.name, "Roadmap")
    let linear = AppScopes.places(appID: "linear", history: [
      entry("https://linear.app/northwind/issue/NW-42/fix-bar", "NW-42 Fix the bar"),
    ], tabs: [])
    XCTAssertEqual(linear.first?.kind, "Issue")
    XCTAssertEqual(linear.first?.url.absoluteString, "https://linear.app/northwind/issue/NW-42")
    // An app without its own reading: every page of it, by its title without the app's name.
    let figma = AppScopes.places(appID: "figma", history: [entry("https://www.figma.com/design/abc/Dew-Sidebar", "Dew Sidebar – Figma")], tabs: [])
    XCTAssertEqual(figma.first?.name, "Dew Sidebar")
    XCTAssertEqual(AppScopes.app(for: URL(string: "https://northwind.slack.com/archives/C1")!)?.id, "slack",
                   "a subdomain is the app's")
  }

  func testEveryCatalogAppHasAWorkingScope() {
    for app in FavoriteCatalog.all {
      let scope = AppScopes.scope(for: app.id)
      XCTAssertEqual(scope.appID, app.id)
      XCTAssertFalse(scope.kinds.isEmpty, app.name)
      if let search = scope.search { XCTAssertTrue(search.contains("[searchTerms]"), "\(app.name)'s search") }
    }
  }

  private func bar(_ context: PreviewCommandContext, _ appID: String, _ name: String,
                   _ request: LazySearchRequest = LazySearchRequest()) -> (CommandEnvironment, LazySearchModel) {
    let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    env.modals.present(.lazySearch(request))
    let model = LazySearchModel(env: env, request: request, suggestionsClient: NoSuggestionsClient())
    model.enterMode(.filter(.app(id: appID, name: name)))
    return (env, model)
  }

  /// A favorite of the current workspace (shown, it stays there).
  private func favorite(_ context: PreviewCommandContext, _ title: String, _ url: String) -> TabSummary {
    let favorite = TabSummary(workspaceID: context.currentWorkspaceID, title: title, url: URL(string: url), lastAccessed: Date())
    context.favorites.append(favorite)
    context.favoriteIDs.append(favorite.id)
    return favorite
  }

  /// In the bar: "slack" offers Slack's scope; Tab on a Slack page enters it. An ordinary Slack page is never loaded
  /// over: a DM it doesn't show opens as a new page.
  func testTheBarListsAnAppsPlacesAndNeverLoadsOverAnOrdinaryPageOfIt() {
    let context = PreviewCommandContext.sample()
    let work = context.workspaces[0]
    let slackTab = TabSummary(workspaceID: work.id, title: "general (Channel) - Northwind Labs - Slack",
                              url: URL(string: "https://app.slack.com/client/T01ABC/C02GEN"), lastAccessed: Date())
    context.tabs.append(slackTab)
    context.history.append(entry("https://app.slack.com/client/T01ABC/D03JANE",
                                 "Jane Doe (DM) - Northwind Labs - Slack", score: 400))
    let (_, model) = bar(context, "slack", "Slack")
    XCTAssertTrue(model.flatOptions.contains { $0.title == "Jane Doe" })
    model.searchText = "jane"
    XCTAssertEqual(model.flatOptions.first?.title, "Jane Doe")
    model.choose(at: 0)
    XCTAssertFalse(context.log.contains { $0.hasPrefix("navigate(\(slackTab.id)") }, "the Slack page kept: \(context.log.suffix(3))")
    XCTAssertTrue(context.log.contains { $0.hasPrefix("createTab(https://app.slack.com/client/T01ABC/D03JANE") }, "\(context.log.suffix(3))")
  }

  /// Where each row of an app's scope opens (`docs/lazy-search-rules.md`): the app's favorite here,
  /// else a new page here; only a place already open in a page here jumps to it, as it is. Nothing switches workspace,
  /// and an ordinary page of the app is never loaded over (a row of X's scope never takes the X page being read).
  func testWhereAnAppsRowsOpen() {
    enum Open { case favorite, page, elsewhere, nothing }
    enum Row: String { case place, search, action }
    // (The open page is the profile's Media tab: a place is matched by the app's reading, not the whole address.)
    let expected: [(Open, Row, String, String)] = [
      (.favorite, .place, "applet+load", "Open"), (.favorite, .search, "applet+load", "Open"), (.favorite, .action, "applet+load", "Open"),
      (.page, .place, "jump", "Jump"), (.page, .search, "new", "Open"), (.page, .action, "new", "Open"),
      (.elsewhere, .place, "new", "Open"), (.elsewhere, .search, "new", "Open"), (.elsewhere, .action, "new", "Open"),
      (.nothing, .place, "new", "Open"), (.nothing, .search, "new", "Open"), (.nothing, .action, "new", "Open"),
    ]
    for (open, row, outcome, verb) in expected {
      let label = "\(open) / \(row.rawValue)"
      let context = PreviewCommandContext.sample()
      let work = context.workspaces[0], personal = context.workspaces[1]
      context.history.append(entry("https://x.com/adapark", "Ada Park (@adapark) / X"))
      let profile = "Ada Park (@adapark) / X", media = "https://x.com/adapark/media"
      var xFavorite: TabSummary?
      var xPage: TabSummary?
      switch open {
      case .favorite: xFavorite = favorite(context, "Home / X", "https://x.com/home")
      case .page: xPage = TabSummary(workspaceID: work.id, title: profile, url: URL(string: media), lastAccessed: Date())
      case .elsewhere: xPage = TabSummary(workspaceID: personal.id, title: profile, url: URL(string: media), lastAccessed: Date())
      case .nothing: break
      }
      if let xPage { context.tabs.append(xPage) }
      let pagesBefore = context.tabs.count
      let (_, model) = bar(context, "x", "X")
      model.searchText = row == .action ? "notifications" : "Ada Park"
      let index = model.flatOptions.firstIndex {
        switch row {
        case .place: return $0.isAppPlace && $0.title == "Ada Park"
        case .search: return $0.id == "Search|app:x"
        case .action: return $0.id.hasPrefix("Action|") && $0.title == "Notifications"
        }
      }
      guard let index else { XCTFail("\(label): no row in \(model.flatOptions.map(\.title))"); continue }
      model.highlightedIndex = index
      XCTAssertEqual(model.verb(for: model.selectedOption), verb, "\(label): what ⏎ says")
      let address = model.flatOptions[index].url?.absoluteString ?? ""
      model.choose(at: index)
      let log = context.log.suffix(4)
      switch outcome {
      case "applet+load":
        XCTAssertTrue(context.log.contains("goToTab(\(xFavorite!.id))"), "\(label): the applet shown: \(log)")
        XCTAssertTrue(context.log.contains("navigate(\(xFavorite!.id),\(address))"), "\(label): loaded in it: \(log)")
        XCTAssertEqual(context.tabs.count, pagesBefore, "\(label): no new page")
      case "jump":
        XCTAssertTrue(context.log.contains("goToTab(\(xPage!.id))"), "\(label): \(log)")
        XCTAssertFalse(context.log.contains { $0.hasPrefix("navigate(") || $0.hasPrefix("createTab(") }, "\(label): as it is: \(log)")
      default:
        XCTAssertTrue(context.log.contains { $0.hasPrefix("createTab(\(address)") }, "\(label): a new page: \(log)")
        XCTAssertEqual(context.tabs.last?.workspaceID, work.id, "\(label): in this workspace")
        XCTAssertFalse(context.log.contains { $0.hasPrefix("navigate(") || $0.hasPrefix("goToTab(") }, "\(label): \(log)")
      }
      XCTAssertEqual(context.currentWorkspaceID, work.id, "\(label): no workspace switch")
    }
  }

  /// The cases next to the table: a favorite already at the place; a favorite beside an ordinary page of the same place;
  /// a page being closed; an action sharing a place's address; ⌥ and ⇧; a bar opening into another workspace; a page
  /// with no title yet; an action in a favorite at its address; a favorite unpinned while the bar is open.
  func testAnAppsRowsAroundTheTable() {
    let profile = "Ada Park (@adapark) / X"
    func place(_ model: LazySearchModel) -> Int? {
      model.searchText = "Ada Park"
      return model.flatOptions.firstIndex { $0.isAppPlace && $0.title == "Ada Park" }
    }

    // The favorite already shows the place: shown as it is.
    var context = PreviewCommandContext.sample()
    let shown = favorite(context, profile, "https://x.com/adapark/media")
    var (env, model) = bar(context, "x", "X")
    var index = place(model)!
    model.highlightedIndex = index
    XCTAssertEqual(model.verb(for: model.selectedOption), "Jump")
    model.choose(at: index)
    XCTAssertTrue(context.log.contains("goToTab(\(shown.id))"), "\(context.log.suffix(3))")
    XCTAssertFalse(context.log.contains { $0.hasPrefix("navigate(") || $0.hasPrefix("createTab(") }, "\(context.log.suffix(3))")

    // Slack's favorite here and an ordinary page of the same DM: the favorite takes it.
    context = PreviewCommandContext.sample()
    let slack = favorite(context, "general (Channel) - Northwind Labs - Slack",
                       "https://app.slack.com/client/T01ABC/C02GEN")
    let dm = TabSummary(workspaceID: context.workspaces[0].id, title: "Jane Doe (DM) - Northwind Labs - Slack",
                        url: URL(string: "https://app.slack.com/client/T01ABC/D03JANE"), lastAccessed: Date())
    context.tabs.append(dm)
    (env, model) = bar(context, "slack", "Slack")
    model.searchText = "jane"
    model.choose(at: model.flatOptions.firstIndex { $0.title == "Jane Doe" }!)
    XCTAssertTrue(context.log.contains("goToTab(\(slack.id))"), "\(context.log.suffix(3))")
    XCTAssertTrue(context.log.contains { $0.hasPrefix("navigate(\(slack.id),") && $0.contains("D03JANE") }, "\(context.log.suffix(3))")
    XCTAssertFalse(context.log.contains("goToTab(\(dm.id))"))

    // The only page of the place is being closed: no jump to it.
    context = PreviewCommandContext.sample()
    var closing = TabSummary(workspaceID: context.workspaces[0].id, title: profile, url: URL(string: "https://x.com/adapark"), lastAccessed: Date())
    closing.isPendingDeletion = true
    context.tabs.append(closing)
    context.history.append(entry("https://x.com/adapark", profile))
    (env, model) = bar(context, "x", "X")
    model.choose(at: place(model)!)
    XCTAssertFalse(context.log.contains("goToTab(\(closing.id))"), "\(context.log.suffix(3))")
    XCTAssertTrue(context.log.contains { $0.hasPrefix("createTab(https://x.com/adapark") }, "\(context.log.suffix(3))")

    // YouTube's Watch later action, with the Watch later playlist open here: an action never jumps.
    context = PreviewCommandContext.sample()
    let playlist = TabSummary(workspaceID: context.workspaces[0].id, title: "Watch later - YouTube",
                              url: URL(string: "https://www.youtube.com/playlist?list=WL"), lastAccessed: Date())
    context.tabs.append(playlist)
    (env, model) = bar(context, "youtube", "YouTube")
    model.searchText = "watch later"
    model.choose(at: model.flatOptions.firstIndex { $0.id.hasPrefix("Action|") && $0.title == "Watch later" }!)
    XCTAssertFalse(context.log.contains("goToTab(\(playlist.id))"), "\(context.log.suffix(3))")
    XCTAssertTrue(context.log.contains { $0.hasPrefix("createTab(https://www.youtube.com/playlist?list=WL") }, "\(context.log.suffix(3))")

    // ⌥ on a place open here: Replace loads it in the current page, and says so; ⇧ says the Side Page.
    context = PreviewCommandContext.sample()
    let open = TabSummary(workspaceID: context.workspaces[0].id, title: profile, url: URL(string: "https://x.com/adapark"), lastAccessed: Date())
    context.tabs.append(open)
    (env, model) = bar(context, "x", "X")
    index = place(model)!
    model.highlightedIndex = index
    env.keyboard.currentModifiers = [.shift]
    XCTAssertEqual(model.activeModifiers.actionDescription(actionVerb: model.verb(for: model.selectedOption)), "Open in a Side Page")
    env.keyboard.currentModifiers = [.option]
    XCTAssertEqual(model.activeModifiers.actionDescription(actionVerb: model.verb(for: model.selectedOption)), "Replace current page")
    model.choose(at: index)
    XCTAssertTrue(context.log.contains("navigate(\(context.primaryTabID!),https://x.com/adapark)"), "\(context.log.suffix(3))")
    XCTAssertFalse(context.log.contains("goToTab(\(open.id))"))

    // A bar opening into workspace B while the window shows A (⌘L in a mini-window, Replace off): the window's favorite
    // takes it, not the place open in B (going there would switch the window).
    context = PreviewCommandContext.sample()
    let work = context.workspaces[0], personal = context.workspaces[1]
    let aFavorite = favorite(context, "Home / X", "https://x.com/home")
    let inB = TabSummary(workspaceID: personal.id, title: profile, url: URL(string: "https://x.com/adapark"), lastAccessed: Date())
    context.tabs.append(inB)
    (env, model) = bar(context, "x", "X", LazySearchRequest(workspaceID: personal.id))
    index = place(model)!
    XCTAssertFalse(model.flatOptions[index].subtitle?.contains("open") == true, "not open where it can go")
    model.choose(at: index)
    XCTAssertTrue(context.log.contains("goToTab(\(aFavorite.id))"), "\(context.log.suffix(3))")
    XCTAssertTrue(context.log.contains("navigate(\(aFavorite.id),https://x.com/adapark)"), "\(context.log.suffix(3))")
    XCTAssertEqual(context.currentWorkspaceID, work.id, "no workspace switch")
    XCTAssertFalse(context.log.contains { $0.hasPrefix("createTab(") || $0.contains("\(inB.id)") }, "\(context.log.suffix(3))")
    // With no favorite there: a new page in B, the place open in B not jumped to.
    context = PreviewCommandContext.sample()
    let onlyInB = TabSummary(workspaceID: context.workspaces[1].id, title: profile, url: URL(string: "https://x.com/adapark"), lastAccessed: Date())
    context.tabs.append(onlyInB)
    (env, model) = bar(context, "x", "X", LazySearchRequest(workspaceID: context.workspaces[1].id))
    model.choose(at: place(model)!)
    XCTAssertTrue(context.log.contains { $0.hasPrefix("createTab(https://x.com/adapark") }, "\(context.log.suffix(3))")
    XCTAssertEqual(context.tabs.last?.workspaceID, context.workspaces[1].id)
    XCTAssertFalse(context.log.contains("goToTab(\(onlyInB.id))"), "\(context.log.suffix(3))")

    // A page at the place's very address, its title not read yet (no name to read a video from): still the place.
    context = PreviewCommandContext.sample()
    let video = "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
    let loading = TabSummary(workspaceID: context.workspaces[0].id, title: "", url: URL(string: video), lastAccessed: Date())
    context.tabs.append(loading)
    context.history.append(entry(video, "Never Gonna Give You Up - YouTube"))
    (env, model) = bar(context, "youtube", "YouTube")
    model.searchText = "never gonna"
    model.choose(at: model.flatOptions.firstIndex { $0.isAppPlace && $0.title == "Never Gonna Give You Up" }!)
    XCTAssertTrue(context.log.contains("goToTab(\(loading.id))"), "\(context.log.suffix(3))")
    XCTAssertFalse(context.log.contains { $0.hasPrefix("createTab(") }, "\(context.log.suffix(3))")

    // An action in the favorite already at its address loads it (it's not a place shown as it is), and says "Open".
    context = PreviewCommandContext.sample()
    let youTube = favorite(context, "Watch later - YouTube", "https://www.youtube.com/playlist?list=WL")
    (env, model) = bar(context, "youtube", "YouTube")
    model.searchText = "watch later"
    index = model.flatOptions.firstIndex { $0.id.hasPrefix("Action|") && $0.title == "Watch later" }!
    model.highlightedIndex = index
    XCTAssertEqual(model.verb(for: model.selectedOption), "Open")
    model.choose(at: index)
    XCTAssertTrue(context.log.contains("navigate(\(youTube.id),https://www.youtube.com/playlist?list=WL)"), "\(context.log.suffix(3))")

    // The favorite unpinned while the bar is open: the ordinary page it became isn't loaded over.
    context = PreviewCommandContext.sample()
    let unpinned = favorite(context, "Home / X", "https://x.com/home")
    context.history.append(entry("https://x.com/adapark", profile))
    (env, model) = bar(context, "x", "X")
    index = place(model)!
    context.favoriteIDs.removeAll()
    model.choose(at: index)
    XCTAssertFalse(context.log.contains { $0.contains("\(unpinned.id)") }, "\(context.log.suffix(3))")
    XCTAssertTrue(context.log.contains { $0.hasPrefix("createTab(https://x.com/adapark") }, "\(context.log.suffix(3))")
  }

  /// "slack" + Tab enters Slack's scope even when Slack is already the front page or pinned as a favorite (so no Slack
  /// page leads), and even when Google search suggestions arrive for "slack". Inside Slack's scope: earlier words match
  /// by prefix ("north roadmap" finds #roadmap in Northwind), Slack App DMs (`(App)`) are classified as App and rank
  /// below a matching Channel, and placeholder "Slack" titles on channel URLs are ignored.
  func testSlackTabEntryPrefixMatchingAndChannelOverApp() async {
    let context = PreviewCommandContext.sample()
    let slackFavorite = favorite(context, "general (Channel) - Northwind - Slack", "https://app.slack.com/client/T01NORTH/C01GEN")
    // A higher-scored App DM and a lower-scored Channel both matching "north roadmap", plus an unloaded "Slack" title.
    context.history.append(entry("https://app.slack.com/client/T01NORTH/D09APP", "Roadmap (App) - Northwind - Slack", score: 900))
    context.history.append(entry("https://app.slack.com/client/T01NORTH/C02ROAD", "roadmap (Channel) - Northwind - Slack", score: 200))
    context.history.append(entry("https://app.slack.com/client/T01NORTH/C03LOAD", "Slack", score: 500))
    let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    let request = LazySearchRequest()
    env.modals.present(.lazySearch(request))
    let model = LazySearchModel(env: env, request: request, suggestionsClient: FixedSuggestions(["slack": ["slack download"]]))
    model.suggestionsDebounce = 0

    // "slack" typed is a keyword Tab opens: the engine's "slack download" isn't offered to the field, so the Search row
    // searches "slack" and nothing is gray.
    model.searchText = "slack"
    await model.suggestionsArrived()
    XCTAssertEqual(model.searchSuggestions, ["slack download"])
    XCTAssertFalse(model.autoCompleteSuggestions.contains("slack download"))
    model.setAutocompleteSuggestion(model.autoCompleteSuggestions.first { $0.hasPrefix("slack") && $0 != "slack" })
    XCTAssertTrue(model.ghostText.completion.isEmpty)
    XCTAssertEqual(model.flatOptions.first { $0.id == "Search|query" }?.action, .search(query: "slack"))

    // With Slack only as a favorite (not in snapshot.tabs), row 0 is Search "slack" — Tab still enters Slack scope, also
    // with a suggestion in the field.
    model.setAutocompleteSuggestion("slack download")
    XCTAssertEqual(model.tabTarget?.mode, .filter(.app(id: "slack", name: "Slack")))
    XCTAssertTrue(model.handleTab())
    XCTAssertEqual(model.filter, .app(id: "slack", name: "Slack"))

    // Typing "north roadmap": prefix-matches "Northwind" + "roadmap", and the Channel beats the App DM.
    model.searchText = "north roadmap"
    XCTAssertEqual(model.flatOptions.first?.title, "roadmap")
    XCTAssertEqual(model.flatOptions.first?.url?.absoluteString, "https://app.slack.com/client/T01NORTH/C02ROAD")
    XCTAssertEqual(model.sections.first?.title, "Channel")
    XCTAssertTrue(model.sections.contains { $0.title == "App" && $0.options.first?.title == "Roadmap" })
    XCTAssertFalse(model.appPlaces("slack").contains { $0.name == "Slack" }, "placeholder title ignored")

    // Pressing Enter navigates the Slack favorite directly to the #roadmap channel, not the App DM.
    model.choose(at: 0)
    XCTAssertTrue(context.log.contains("goToTab(\(slackFavorite.id))"), "\(context.log.suffix(3))")
    XCTAssertTrue(context.log.contains("navigate(\(slackFavorite.id),https://app.slack.com/client/T01NORTH/C02ROAD)"),
                  "\(context.log.suffix(3))")

    // Also works when Slack is the front ordinary tab (capped below leadThreshold so Search is row 0).
    let frontContext = PreviewCommandContext.sample()
    let frontSlack = TabSummary(workspaceID: frontContext.workspaces[0].id, title: "general (Channel) - Northwind - Slack",
                                url: URL(string: "https://app.slack.com/client/T01NORTH/C01GEN"), lastAccessed: Date())
    frontContext.tabs.append(frontSlack)
    frontContext.primaryTabID = frontSlack.id
    let frontEnv = CommandEnvironment(context: frontContext, settingsPersistence: InMemorySettingsPersistence())
    let frontModel = LazySearchModel(env: frontEnv, request: LazySearchRequest(), suggestionsClient: NoSuggestionsClient())
    frontModel.searchText = "slack"
    XCTAssertTrue(frontModel.handleTab())
    XCTAssertEqual(frontModel.filter, .app(id: "slack", name: "Slack"))

    // A non-app website completing in gray still takes Tab even when Slack is visited ("slack" + slackware.org highlighted).
    let webContext = PreviewCommandContext.sample()
    webContext.history.append(entry("https://app.slack.com/client/T01NORTH/C01GEN", "general (Channel) - Northwind - Slack", score: 200))
    webContext.history.append(entry("https://slackware.org/", "Slackware", score: 900))
    let webEnv = CommandEnvironment(context: webContext, settingsPersistence: InMemorySettingsPersistence())
    let webModel = LazySearchModel(env: webEnv, request: LazySearchRequest(), suggestionsClient: FixedSuggestions(["slack": ["slack download"]]))
    webModel.suggestionsDebounce = 0
    XCTAssertEqual(webModel.mode(forKeyword: "slack"), .filter(.app(id: "slack", name: "Slack")))
    webModel.searchText = "slack"
    await webModel.suggestionsArrived()
    if let row = webModel.flatOptions.firstIndex(where: { $0.url?.host() == "slackware.org" }) {
      webModel.highlightedIndex = row
      XCTAssertFalse(webModel.ghostText.completion.isEmpty)
      XCTAssertNil(webModel.tabTarget)
      XCTAssertFalse(webModel.handleTab())
    } else {
      XCTFail("expected slackware.org row")
    }
    // The same written into the field as its inline completion, Go to highlighted: nothing is gray (Go to's address is
    // the completion itself), and Tab still completes it rather than opening Slack's places. A keyword drops the engine's
    // suggestions ("slack download"), never a site: the field still takes slackware.org.
    XCTAssertEqual(webModel.searchSuggestions, ["slack download"])
    let fieldTakes = webModel.autoCompleteSuggestions.first { $0.hasPrefix("slack") && $0 != "slack" }
    XCTAssertEqual(fieldTakes, "slackware.org")
    webModel.setAutocompleteSuggestion(fieldTakes)
    let goTo = try! XCTUnwrap(webModel.flatOptions.firstIndex { if case .goTo("slackware.org") = $0.action { return true }; return false })
    webModel.highlightedIndex = goTo
    XCTAssertTrue(webModel.ghostText.completion.isEmpty)
    XCTAssertNil(webModel.tabTarget)
    XCTAssertFalse(webModel.handleTab(), "the field completes slackware.org")
    XCTAssertNil(webModel.filter)

    // Unvisited default-domain apps ("medium") don't claim Tab; visited sites with a bundled Site Search ("vimeo")
    // keep their Site Search on Tab.
    webContext.history.append(entry("https://vimeo.com/12345", "Demo – Vimeo", score: 200))
    webModel.refreshSnapshot()
    XCTAssertNil(webModel.mode(forKeyword: "medium"), "unvisited default-domain app must not claim Tab")
    if case .site(let site) = webModel.mode(forKeyword: "vimeo") {
      XCTAssertEqual(site.keyword, "vimeo")
    } else {
      XCTFail("visited Vimeo must keep its bundled Site Search keyword")
    }

    // A slack.com/signin page completing in gray belongs to Slack itself, so Tab still enters Slack's App Scope.
    let signinContext = PreviewCommandContext.sample()
    signinContext.history.append(entry("https://slack.com/signin", "Sign in | Slack", score: 900))
    signinContext.history.append(entry("https://app.slack.com/client/T01NORTH/C01GEN", "general (Channel) - Northwind - Slack", score: 200))
    let signinEnv = CommandEnvironment(context: signinContext, settingsPersistence: InMemorySettingsPersistence())
    let signinModel = LazySearchModel(env: signinEnv, request: LazySearchRequest(), suggestionsClient: NoSuggestionsClient())
    signinModel.searchText = "slack"
    if let row = signinModel.flatOptions.firstIndex(where: { $0.url?.host() == "slack.com" }) {
      signinModel.highlightedIndex = row
      XCTAssertEqual(signinModel.tabTarget?.mode, .filter(.app(id: "slack", name: "Slack")))
      XCTAssertTrue(signinModel.handleTab())
      XCTAssertEqual(signinModel.filter, .app(id: "slack", name: "Slack"))
    } else {
      XCTFail("expected slack.com row")
    }

    // When Slack Scope opens while a tab/favorite is already at #roadmap's URL with stale #general title (mid-pushState)
    // and BEFORE the delayed title reaches HistoryIndex, the live refresh updates BOTH the tab title and history so
    // #roadmap appears immediately, AND preserves the user's highlighted row by ID when another row inserts above it.
    let liveContext = PreviewCommandContext.sample()
    let liveFavorite = favorite(liveContext, "general (Channel) - Northwind - Slack", "https://app.slack.com/client/T01NORTH/C02ROAD")
    liveContext.history.append(entry("https://app.slack.com/client/T01NORTH/C01GEN", "general (Channel) - Northwind - Slack", score: 200))
    let liveEnv = CommandEnvironment(context: liveContext, settingsPersistence: InMemorySettingsPersistence())
    let liveModel = LazySearchModel(env: liveEnv, request: LazySearchRequest(), suggestionsClient: NoSuggestionsClient())
    liveModel.searchText = "slack"
    XCTAssertTrue(liveModel.handleTab())
    liveModel.searchText = "north roadmap"
    XCTAssertNotEqual(liveModel.flatOptions.first?.title, "roadmap")
    if let i = liveContext.favorites.firstIndex(where: { $0.id == liveFavorite.id }) {
      liveContext.favorites[i].title = "roadmap (Channel) - Northwind - Slack"
    }
    liveContext.history.append(entry("https://app.slack.com/client/T01NORTH/C02ROAD", "roadmap (Channel) - Northwind - Slack", score: 100))
    liveModel.refreshAppScopesFromLiveHistory()
    XCTAssertEqual(liveModel.flatOptions.first?.title, "roadmap")
    XCTAssertEqual(liveModel.flatOptions.first?.url?.absoluteString, "https://app.slack.com/client/T01NORTH/C02ROAD")

    // Highlight preservation: when a higher-scored channel arrives during a live refresh, keep the selected row by ID.
    liveModel.searchText = "north"
    let generalIndex = try! XCTUnwrap(liveModel.flatOptions.firstIndex { $0.title == "general" })
    liveModel.highlightedIndex = generalIndex
    liveContext.history.append(entry("https://app.slack.com/client/T01NORTH/C09TOP", "top (Channel) - Northwind - Slack", score: 5000))
    liveModel.refreshAppScopesFromLiveHistory()
    XCTAssertEqual(liveModel.selectedOption?.title, "general", "live refresh must keep the user's highlighted row")

    // Enter after a live route change on an ordinary Slack tab jumps to that live tab instead of opening a duplicate.
    let jumpContext = PreviewCommandContext.sample()
    let jumpWork = jumpContext.workspaces[0]
    let ordinarySlack = TabSummary(workspaceID: jumpWork.id, title: "general (Channel) - Northwind - Slack",
                                   url: URL(string: "https://app.slack.com/client/T01NORTH/C01GEN"), lastAccessed: Date())
    jumpContext.tabs.append(ordinarySlack)
    let jumpEnv = CommandEnvironment(context: jumpContext, settingsPersistence: InMemorySettingsPersistence())
    let jumpModel = LazySearchModel(env: jumpEnv, request: LazySearchRequest(), suggestionsClient: NoSuggestionsClient())
    jumpModel.searchText = "slack"
    XCTAssertTrue(jumpModel.handleTab())
    if let i = jumpContext.tabs.firstIndex(where: { $0.id == ordinarySlack.id }) {
      jumpContext.tabs[i].url = URL(string: "https://app.slack.com/client/T01NORTH/C02ROAD")
      jumpContext.tabs[i].title = "roadmap (Channel) - Northwind - Slack"
    }
    jumpContext.history.append(entry("https://app.slack.com/client/T01NORTH/C02ROAD", "roadmap (Channel) - Northwind - Slack", score: 100))
    jumpModel.refreshAppScopesFromLiveHistory()
    jumpModel.searchText = "north roadmap"
    XCTAssertEqual(jumpModel.flatOptions.first?.title, "roadmap")
    jumpModel.choose(at: 0)
    XCTAssertTrue(jumpContext.log.contains("goToTab(\(ordinarySlack.id))"), "Enter jumps to live tab: \(jumpContext.log.suffix(3))")
    XCTAssertFalse(jumpContext.log.contains { $0.hasPrefix("createTab(https://app.slack.com/client/T01NORTH/C02ROAD") },
                   "must not open a duplicate tab: \(jumpContext.log.suffix(3))")

    // When the bar opens on an older indexed history snapshot (`historyBehind == true`), Slack's scope still reads
    // current history so a channel visited a moment earlier is found instead of falling through to Google.
    let behindContext = PreviewCommandContext.sample()
    _ = favorite(behindContext, "general (Channel) - Northwind - Slack", "https://app.slack.com/client/T01NORTH/C01GEN")
    behindContext.history.append(entry("https://app.slack.com/client/T01NORTH/C01GEN", "general (Channel) - Northwind - Slack", score: 200))
    let behindEnv = CommandEnvironment(context: behindContext, settingsPersistence: InMemorySettingsPersistence())
    let prevFlag = LazySearchSnapshot.opensOnIndexedHistory
    LazySearchSnapshot.opensOnIndexedHistory = true
    defer { LazySearchSnapshot.opensOnIndexedHistory = prevFlag }
    // Seed the indexed history cache before #roadmap is visited.
    _ = LazySearchSnapshot.capture(behindEnv, indexedHistoryOnly: true)
    // User visits #roadmap, moves back to #general, and immediately opens Lazy Search before prewarm finishes.
    behindContext.history.append(entry("https://app.slack.com/client/T01NORTH/C02ROAD", "roadmap (Channel) - Northwind - Slack", score: 100))
    let behindModel = LazySearchModel(env: behindEnv, request: LazySearchRequest(), suggestionsClient: NoSuggestionsClient())
    XCTAssertTrue(behindModel.snapshot.historyBehind)
    behindModel.searchText = "slack"
    XCTAssertTrue(behindModel.handleTab())
    behindModel.searchText = "north roadmap"
    XCTAssertEqual(behindModel.flatOptions.first?.title, "roadmap")
    XCTAssertEqual(behindModel.flatOptions.first?.url?.absoluteString, "https://app.slack.com/client/T01NORTH/C02ROAD")
  }

  /// Cached `IndexedAppPlace` matches identically to `SearchTokens` across ASCII prefix, inside-word non-matches,
  /// dropped `www`, NFC/NFD Unicode equivalence, Slack >12 App-vs-Channel ordering, and cache invalidation.
  @MainActor func testIndexedAppPlaceParityUnicodeOrderingAndCacheInvalidation() {
    let samplePlaces = [
      AppPlace(kind: "Channel", name: "Cafe\u{0301} Lounge", url: URL(string: "https://app.slack.com/client/T1/C1")!, detail: "Northwind"),
      AppPlace(kind: "Channel", name: "Caf\u{00E9} Design", url: URL(string: "https://app.slack.com/client/T1/C2")!, detail: "Northwind"),
      AppPlace(kind: "Channel", name: "www-ops", url: URL(string: "https://app.slack.com/client/T1/C3")!, detail: "Northwind"),
      AppPlace(kind: "Channel", name: "www", url: URL(string: "https://app.slack.com/client/T1/C4")!, detail: nil),
      AppPlace(kind: "Channel", name: "\u{212A}elvin Metrics", url: URL(string: "https://app.slack.com/client/T1/C5")!, detail: "Eng"),
      AppPlace(kind: "Channel", name: "foobar", url: URL(string: "https://app.slack.com/client/T1/C6")!, detail: "backend"),
      AppPlace(kind: "Channel", name: "東京-roadmap", url: URL(string: "https://app.slack.com/client/T1/C7")!, detail: "Northwind"),
    ]
    let indexed = samplePlaces.map(IndexedAppPlace.init)
    let queries = [
      "caf\u{00E9}", "cafe\u{0301}", "north caf\u{00E9}", "north cafe\u{0301}",
      "www", "ops", "bar", "foo", "kel", "kelvin eng", "東京 road", "back foo",
    ]
    for query in queries {
      let terms = query.lowercased().split(omittingEmptySubsequences: true, whereSeparator: SearchTokens.isSeparator)
      let asciiTermsUTF8: [[UInt8]] = terms.compactMap { term in
        let utf8 = term.utf8
        return utf8.allSatisfy { $0 < 0x80 } ? Array(utf8) : nil
      }
      for entry in indexed {
        let referenceTokens = SearchTokens("\(entry.place.name) \(entry.place.detail ?? "")".lowercased()).tokens
        let expected = terms.allSatisfy { term in referenceTokens.contains { $0.hasPrefix(term) } }
        XCTAssertEqual(entry.matches(terms: terms, asciiTermsUTF8: asciiTermsUTF8), expected,
                       "parity mismatch for place=\(entry.place.name) query=\(query)")
      }
    }
    // NFC query matches NFD place and vice versa; inside-word "bar" does not match "foobar"; bare "www" is dropped.
    func matchingNames(_ query: String) -> [String] {
      let terms = query.lowercased().split(omittingEmptySubsequences: true, whereSeparator: SearchTokens.isSeparator)
      let ascii = terms.compactMap { $0.utf8.allSatisfy { $0 < 0x80 } ? Array($0.utf8) : nil }
      return indexed.filter { $0.matches(terms: terms, asciiTermsUTF8: ascii) }.map(\.place.name)
    }
    XCTAssertEqual(matchingNames("caf\u{00E9}"), ["Cafe\u{0301} Lounge", "Caf\u{00E9} Design"])
    XCTAssertEqual(matchingNames("cafe\u{0301}"), ["Cafe\u{0301} Lounge", "Caf\u{00E9} Design"])
    XCTAssertEqual(matchingNames("bar"), [])
    XCTAssertEqual(matchingNames("www"), [])
    XCTAssertEqual(matchingNames("kel"), ["\u{212A}elvin Metrics"])

    // Slack >12 matches: Channels rank ahead of higher-scored App bots, capped at 12 total; refresh invalidates cache.
    let context = PreviewCommandContext.sample()
    for i in 1...15 {
      context.history.append(entry("https://app.slack.com/client/T01NORTH/D\(String(format: "%02d", i))APP",
                                   "AlphaBot\(i) (App) - Northwind - Slack", score: Double(2000 - i)))
    }
    for i in 1...4 {
      context.history.append(entry("https://app.slack.com/client/T01NORTH/C\(String(format: "%02d", i))CH",
                                   "alpha-ch-\(i) (Channel) - Northwind - Slack", score: Double(500 - i)))
    }
    let (_, model) = bar(context, "slack", "Slack")
    model.searchText = "alpha"
    let placeRows = model.flatOptions.filter(\.isAppPlace)
    XCTAssertEqual(placeRows.count, 12)
    XCTAssertEqual(placeRows.prefix(4).map(\.title), ["alpha-ch-1", "alpha-ch-2", "alpha-ch-3", "alpha-ch-4"])
    XCTAssertEqual(placeRows.dropFirst(4).map(\.title), (1...8).map { "AlphaBot\($0)" })

    // Adding 10 more higher-priority Channels and calling `refreshSnapshot()` invalidates the indexed cache.
    for i in 5...14 {
      context.history.append(entry("https://app.slack.com/client/T01NORTH/C\(String(format: "%02d", i))CH",
                                   "alpha-ch-\(i) (Channel) - Northwind - Slack", score: Double(400 - i)))
    }
    model.refreshSnapshot()
    let refreshedRows = model.flatOptions.filter(\.isAppPlace)
    XCTAssertEqual(refreshedRows.count, 12)
    XCTAssertEqual(refreshedRows.map(\.title), (1...12).map { "alpha-ch-\($0)" })
  }
}
