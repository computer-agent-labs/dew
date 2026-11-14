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

  /// In the bar: "slack" offers Slack's scope; Tab on a Slack page enters it; a place opens in the open Slack page.
  func testTheBarListsAnAppsPlacesAndOpensThemInItsPage() {
    let context = PreviewCommandContext.sample()
    let work = context.workspaces[0]
    let slackTab = TabSummary(workspaceID: work.id, title: "general (Channel) - Northwind Labs - Slack",
                              url: URL(string: "https://app.slack.com/client/T01ABC/C02GEN"), lastAccessed: Date())
    context.tabs.append(slackTab)
    context.history.append(entry("https://app.slack.com/client/T01ABC/D03JANE",
                                 "Jane Doe (DM) - Northwind Labs - Slack", score: 400))
    let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    let request = LazySearchRequest()
    env.modals.present(.lazySearch(request))
    let model = LazySearchModel(env: env, request: request, suggestionsClient: NoSuggestionsClient())
    model.enterMode(.filter(.app(id: "slack", name: "Slack")))
    XCTAssertTrue(model.flatOptions.contains { $0.title == "Jane Doe" })
    model.searchText = "jane"
    XCTAssertEqual(model.flatOptions.first?.title, "Jane Doe")
    model.choose(at: 0)
    XCTAssertTrue(context.log.contains { $0.hasPrefix("navigate(\(slackTab.id)") && $0.contains("D03JANE") },
                  "opened in the Slack page already open: \(context.log.suffix(3))")
  }
}
