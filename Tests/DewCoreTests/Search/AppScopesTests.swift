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
    for app in AppletCatalog.all {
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

  /// An applet of the current workspace (shown, it stays there).
  private func applet(_ context: PreviewCommandContext, _ title: String, _ url: String) -> TabSummary {
    let applet = TabSummary(workspaceID: context.currentWorkspaceID, title: title, url: URL(string: url), lastAccessed: Date())
    context.applets.append(applet)
    context.appletIDs.append(applet.id)
    return applet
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

  /// Where each row of an app's scope opens (`docs/lazy-search-rules.md`): the app's applet here,
  /// else a new page here; only a place already open in a page here jumps to it, as it is. Nothing switches workspace,
  /// and an ordinary page of the app is never loaded over (a row of X's scope never takes the X page being read).
  func testWhereAnAppsRowsOpen() {
    enum Open { case applet, page, elsewhere, nothing }
    enum Row: String { case place, search, action }
    // (The open page is the profile's Media tab: a place is matched by the app's reading, not the whole address.)
    let expected: [(Open, Row, String, String)] = [
      (.applet, .place, "applet+load", "Open"), (.applet, .search, "applet+load", "Open"), (.applet, .action, "applet+load", "Open"),
      (.page, .place, "jump", "Jump"), (.page, .search, "new", "Open"), (.page, .action, "new", "Open"),
      (.elsewhere, .place, "new", "Open"), (.elsewhere, .search, "new", "Open"), (.elsewhere, .action, "new", "Open"),
      (.nothing, .place, "new", "Open"), (.nothing, .search, "new", "Open"), (.nothing, .action, "new", "Open"),
    ]
    for (open, row, outcome, verb) in expected {
      let label = "\(open) / \(row.rawValue)"
      let context = PreviewCommandContext.sample()
      let work = context.workspaces[0], personal = context.workspaces[1]
      context.history.append(entry("https://x.com/alexrivera", "Alex Rivera (@alexrivera) / X"))
      let profile = "Alex Rivera (@alexrivera) / X", media = "https://x.com/alexrivera/media"
      var xApplet: TabSummary?
      var xPage: TabSummary?
      switch open {
      case .applet: xApplet = applet(context, "Home / X", "https://x.com/home")
      case .page: xPage = TabSummary(workspaceID: work.id, title: profile, url: URL(string: media), lastAccessed: Date())
      case .elsewhere: xPage = TabSummary(workspaceID: personal.id, title: profile, url: URL(string: media), lastAccessed: Date())
      case .nothing: break
      }
      if let xPage { context.tabs.append(xPage) }
      let pagesBefore = context.tabs.count
      let (_, model) = bar(context, "x", "X")
      model.searchText = row == .action ? "notifications" : "Alex Rivera"
      let index = model.flatOptions.firstIndex {
        switch row {
        case .place: return $0.isAppPlace && $0.title == "Alex Rivera"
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
        XCTAssertTrue(context.log.contains("goToTab(\(xApplet!.id))"), "\(label): the applet shown: \(log)")
        XCTAssertTrue(context.log.contains("navigate(\(xApplet!.id),\(address))"), "\(label): loaded in it: \(log)")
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

  /// The cases next to the table: an applet already at the place; an applet beside an ordinary page of the same place;
  /// a page being closed; an action sharing a place's address; ⌥ and ⇧; a bar opening into another workspace; a page
  /// with no title yet; an action in an applet at its address; an applet unpinned while the bar is open.
  func testAnAppsRowsAroundTheTable() {
    let profile = "Alex Rivera (@alexrivera) / X"
    func place(_ model: LazySearchModel) -> Int? {
      model.searchText = "Alex Rivera"
      return model.flatOptions.firstIndex { $0.isAppPlace && $0.title == "Alex Rivera" }
    }

    // The applet already shows the place: shown as it is.
    var context = PreviewCommandContext.sample()
    let shown = applet(context, profile, "https://x.com/alexrivera/media")
    var (env, model) = bar(context, "x", "X")
    var index = place(model)!
    model.highlightedIndex = index
    XCTAssertEqual(model.verb(for: model.selectedOption), "Jump")
    model.choose(at: index)
    XCTAssertTrue(context.log.contains("goToTab(\(shown.id))"), "\(context.log.suffix(3))")
    XCTAssertFalse(context.log.contains { $0.hasPrefix("navigate(") || $0.hasPrefix("createTab(") }, "\(context.log.suffix(3))")

    // Slack's applet here and an ordinary page of the same DM: the applet takes it.
    context = PreviewCommandContext.sample()
    let slack = applet(context, "general (Channel) - Northwind Labs - Slack",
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
    var closing = TabSummary(workspaceID: context.workspaces[0].id, title: profile, url: URL(string: "https://x.com/alexrivera"), lastAccessed: Date())
    closing.isPendingDeletion = true
    context.tabs.append(closing)
    context.history.append(entry("https://x.com/alexrivera", profile))
    (env, model) = bar(context, "x", "X")
    model.choose(at: place(model)!)
    XCTAssertFalse(context.log.contains("goToTab(\(closing.id))"), "\(context.log.suffix(3))")
    XCTAssertTrue(context.log.contains { $0.hasPrefix("createTab(https://x.com/alexrivera") }, "\(context.log.suffix(3))")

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
    let open = TabSummary(workspaceID: context.workspaces[0].id, title: profile, url: URL(string: "https://x.com/alexrivera"), lastAccessed: Date())
    context.tabs.append(open)
    (env, model) = bar(context, "x", "X")
    index = place(model)!
    model.highlightedIndex = index
    env.keyboard.currentModifiers = [.shift]
    XCTAssertEqual(model.activeModifiers.actionDescription(actionVerb: model.verb(for: model.selectedOption)), "Open in a Side Page")
    env.keyboard.currentModifiers = [.option]
    XCTAssertEqual(model.activeModifiers.actionDescription(actionVerb: model.verb(for: model.selectedOption)), "Replace current page")
    model.choose(at: index)
    XCTAssertTrue(context.log.contains("navigate(\(context.primaryTabID!),https://x.com/alexrivera)"), "\(context.log.suffix(3))")
    XCTAssertFalse(context.log.contains("goToTab(\(open.id))"))

    // A bar opening into workspace B while the window shows A (⌘L in a mini-window, Replace off): the window's applet
    // takes it, not the place open in B (going there would switch the window).
    context = PreviewCommandContext.sample()
    let work = context.workspaces[0], personal = context.workspaces[1]
    let aApplet = applet(context, "Home / X", "https://x.com/home")
    let inB = TabSummary(workspaceID: personal.id, title: profile, url: URL(string: "https://x.com/alexrivera"), lastAccessed: Date())
    context.tabs.append(inB)
    (env, model) = bar(context, "x", "X", LazySearchRequest(workspaceID: personal.id))
    index = place(model)!
    XCTAssertFalse(model.flatOptions[index].subtitle?.contains("open") == true, "not open where it can go")
    model.choose(at: index)
    XCTAssertTrue(context.log.contains("goToTab(\(aApplet.id))"), "\(context.log.suffix(3))")
    XCTAssertTrue(context.log.contains("navigate(\(aApplet.id),https://x.com/alexrivera)"), "\(context.log.suffix(3))")
    XCTAssertEqual(context.currentWorkspaceID, work.id, "no workspace switch")
    XCTAssertFalse(context.log.contains { $0.hasPrefix("createTab(") || $0.contains("\(inB.id)") }, "\(context.log.suffix(3))")
    // With no applet there: a new page in B, the place open in B not jumped to.
    context = PreviewCommandContext.sample()
    let onlyInB = TabSummary(workspaceID: context.workspaces[1].id, title: profile, url: URL(string: "https://x.com/alexrivera"), lastAccessed: Date())
    context.tabs.append(onlyInB)
    (env, model) = bar(context, "x", "X", LazySearchRequest(workspaceID: context.workspaces[1].id))
    model.choose(at: place(model)!)
    XCTAssertTrue(context.log.contains { $0.hasPrefix("createTab(https://x.com/alexrivera") }, "\(context.log.suffix(3))")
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

    // An action in the applet already at its address loads it (it's not a place shown as it is), and says "Open".
    context = PreviewCommandContext.sample()
    let youTube = applet(context, "Watch later - YouTube", "https://www.youtube.com/playlist?list=WL")
    (env, model) = bar(context, "youtube", "YouTube")
    model.searchText = "watch later"
    index = model.flatOptions.firstIndex { $0.id.hasPrefix("Action|") && $0.title == "Watch later" }!
    model.highlightedIndex = index
    XCTAssertEqual(model.verb(for: model.selectedOption), "Open")
    model.choose(at: index)
    XCTAssertTrue(context.log.contains("navigate(\(youTube.id),https://www.youtube.com/playlist?list=WL)"), "\(context.log.suffix(3))")

    // The applet unpinned while the bar is open: the ordinary page it became isn't loaded over.
    context = PreviewCommandContext.sample()
    let unpinned = applet(context, "Home / X", "https://x.com/home")
    context.history.append(entry("https://x.com/alexrivera", profile))
    (env, model) = bar(context, "x", "X")
    index = place(model)!
    context.appletIDs.removeAll()
    model.choose(at: index)
    XCTAssertFalse(context.log.contains { $0.contains("\(unpinned.id)") }, "\(context.log.suffix(3))")
    XCTAssertTrue(context.log.contains { $0.hasPrefix("createTab(https://x.com/alexrivera") }, "\(context.log.suffix(3))")
  }
}
