import XCTest
@testable import DewCore

@MainActor
final class LazySearchModelTests: XCTestCase {
  private var context: PreviewCommandContext!
  private var env: CommandEnvironment!

  override func setUp() async throws {
    context = PreviewCommandContext.sample()
    env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
  }

  private func makeModel(_ request: LazySearchRequest = LazySearchRequest(),
                         suggestions: any SearchSuggestionsFetching = NoSuggestionsClient()) -> LazySearchModel {
    env.modals.present(.lazySearch(request))
    return LazySearchModel(env: env, request: request, suggestionsClient: suggestions)
  }

  /// A server, as a build with one has: reports (Customer support, Report a problem) need it (`serverCommands`).
  private func withServer() {
    let defaults = UserDefaults(suiteName: "LazySearchServer-\(UUID().uuidString)")!
    env.backend = DewBackend(config: DewTestConfig.config, transport: FakeDewTransport(), tokenStore: MemoryDewTokenStore(), defaults: defaults)
  }

  /// Last recorded app action (modal presentation bookkeeping excluded).
  private var lastAction: String? { context.log.last { !$0.hasPrefix("modalPresented") } }

  private func titles(_ model: LazySearchModel) -> [String] { model.sections.map(\.title) }
  private func rows(_ model: LazySearchModel, _ section: String) -> [LazySearchOption] {
    model.sections.first { $0.title == section }?.options ?? []
  }

  // MARK: Empty state

  func testEmptyStateSections() {
    withServer()
    let model = makeModel()
    XCTAssertEqual(titles(model), ["Top Hits", "", "Active Media", "Workspaces", "Recent Workspaces", "Recent Pages"])
    XCTAssertEqual(rows(model, "Top Hits").map(\.title), ["GitHub", "Hacker News", "SwiftUI | Apple Developer Documentation"],
                   "current workspace has ≤1 top hit → global top 3 by score")
    XCTAssertEqual(rows(model, "").map(\.title), ["Search all Dew Commands"])
    XCTAssertEqual(rows(model, "").first?.keycaps, ["command", "k"])
    let media = rows(model, "Active Media")
    XCTAssertEqual(media.map(\.title), ["YouTube – lo-fi beats", "Mute all pages currently playing audio"])
    XCTAssertEqual(media.first?.subtitle, "– currently playing")
    XCTAssertEqual(media.first?.subtitleIcon, .symbol("speaker.wave.2.fill"))
    XCTAssertEqual(media.first?.secondaryAction, .duplicate)
    XCTAssertEqual(rows(model, "Workspaces").map(\.title), ["Work", "Personal", "Research"])
    XCTAssertEqual(rows(model, "Workspaces").map(\.subtitle), ["– 3 open pages", "– 2 open pages", "– 1 open page"])
    XCTAssertEqual(rows(model, "Recent Workspaces").map(\.title), ["Personal", "Research"])
    XCTAssertEqual(rows(model, "Recent Workspaces").first?.subtitle, "– 1 hour ago")
    let recent = rows(model, "Recent Pages")
    XCTAssertEqual(recent.map(\.title), ["YouTube – lo-fi beats", "Linear – Issues", "The Verge"], "excludes the main tab")
    XCTAssertEqual(recent[1].subtitle, "– 10 minutes ago in Work")
    XCTAssertEqual(recent[1].subtitleIcon, .symbol("💼"))
    XCTAssertEqual(model.placeholder, "Search or ask a question…")
    XCTAssertEqual(model.modifierChips, [.here, .side])
  }

  func testWalkthroughPagesStepHidesPageSections() {
    context.chrome.walkthroughOnPagesStep = true
    XCTAssertEqual(titles(makeModel()), [""])
  }

  // MARK: Typing

  func testTypingRanksOpenTabsAsTopHits() {
    let model = makeModel()
    model.searchText = "git"
    XCTAssertEqual(titles(model).prefix(2), ["Search", "Top Hits"])
    let search = rows(model, "Search")[0]
    XCTAssertEqual(search.title, "git")
    XCTAssertEqual(search.subtitle, "– on Google")
    let hit = rows(model, "Top Hits")[0]
    XCTAssertEqual(hit.title, "GitHub")
    XCTAssertEqual(hit.subtitle, "– already open here")
    XCTAssertEqual(hit.action, .historyItem(url: URL(string: "https://github.com")!, openTabID: context.tabs[0].id, pendingDeletion: false))
    XCTAssertEqual(rows(model, "Top Hits").count, 1, "the history item of an open tab isn't listed twice")
    XCTAssertEqual(model.highlightedIndex, 0)
    XCTAssertEqual(model.ghostText.completion, "")
    XCTAssertEqual(model.ghostHint(fullText: "git"), " - Google Search")
  }

  func testOtherWorkspaceTabsSayWhereTheyAre() {
    let model = makeModel()
    model.searchText = "verge"
    let hit = rows(model, "Top Hits")[0]
    XCTAssertEqual(hit.subtitle, "– already open in Personal")
    XCTAssertEqual(hit.subtitleIcon, .symbol("🏠"))
  }

  func testInlineDomainSuggestionAddsGoTo() {
    let model = makeModel()
    model.searchText = "git"
    model.setAutocompleteSuggestion("github.com")
    XCTAssertEqual(titles(model).first, "Go to")
    XCTAssertEqual(rows(model, "Go to")[0].title, "github.com")
    XCTAssertTrue(model.isGoToHighlighted)
    XCTAssertEqual(model.ghostText.typed, "github.com")
    XCTAssertNil(model.ghostHint(fullText: "github.com"))
    XCTAssertTrue(model.autoCompleteSuggestions.contains("github.com"))
    XCTAssertEqual(model.autoCompleteSuggestions.first, "github.com", "history domain outranks the defaults")
    XCTAssertEqual(rows(model, "Search")[0].title, "git", "Search isn't highlighted: it keeps the typed text")
  }

  func testHighlightedSearchRowSearchesTheInlineSuggestion() {
    let model = makeModel()
    model.searchText = "swift c"
    model.setAutocompleteSuggestion("swift concurrency")
    XCTAssertEqual(titles(model).first, "Search")
    XCTAssertEqual(model.flatOptions[0].title, "swift concurrency")
    model.choose(at: 0)
    XCTAssertEqual(lastAction, "createTab(https://www.google.com/search?q=swift%20concurrency,side:false,last:false)")
  }

  func testGhostCompletionFromHighlightedURLAndTitle() {
    let model = makeModel()
    model.searchText = "hacker"
    let index = model.flatOptions.firstIndex { $0.title == "Hacker News" }!
    model.highlightedIndex = index
    XCTAssertEqual(model.ghostText.completion, " News")
    XCTAssertEqual(model.ghostHint(fullText: "hacker News"), " - news.ycombinator.com")
    model.searchText = "news.y"
    model.highlightedIndex = model.flatOptions.firstIndex { $0.title == "Hacker News" }!
    XCTAssertEqual(model.ghostText.completion, "combinator.com")
    model.acceptGhostCompletion()
    XCTAssertEqual(model.searchText, "news.ycombinator.com/")
  }

  /// A title completes what was typed past "www." / "https://" (the title has neither): "www.hacker" ghosts " News",
  /// not the title's last character.
  func testGhostCompletionFromTitleAfterATypedScheme() {
    let model = makeModel()
    for typed in ["www.hacker", "https://hacker", "https://www.Hacker"] {
      model.searchText = typed
      model.highlightedIndex = model.flatOptions.firstIndex { $0.title == "Hacker News" } ?? -1
      XCTAssertEqual(model.ghostText.completion, " News", typed)
    }
  }

  func testWebsiteTextGoesToAndCommandsSection() {
    let model = makeModel()
    model.searchText = "example.com"
    XCTAssertEqual(titles(model).prefix(2), ["Go to", "Search"])
    XCTAssertEqual(rows(model, "Go to")[0].url?.absoluteString, "https://example.com")
    model.searchText = "new page"
    let commands = rows(model, "Commands")
    XCTAssertFalse(commands.isEmpty)
    XCTAssertLessThanOrEqual(commands.count, 3)
    XCTAssertEqual(commands.first?.action, .command(.newPage), "critical priority first")
    XCTAssertEqual(commands.first?.style, .command)
  }

  func testShowAllCommandsRowRules() {
    let model = makeModel()
    model.searchText = "search all"
    XCTAssertTrue(model.flatOptions.contains { $0.title == "Search all Dew Commands" })
    model.searchText = "dew"
    XCTAssertTrue(model.flatOptions.contains { $0.title == "Search all Dew Commands" }, "the app's name brings it up")
    model.searchText = "zzzz"
    XCTAssertFalse(model.flatOptions.contains { $0.title == "Search all Dew Commands" })
    XCTAssertEqual(titles(model), ["Search"])
  }

  func testAWorkspaceTypedByNameLeads() {
    let model = makeModel()
    model.searchText = "pers"
    XCTAssertEqual(rows(model, "Workspaces").map(\.title), ["Personal"])
  }

  // MARK: Execution

  func testChoosingSearchOpensANewTabAndDismisses() {
    let model = makeModel()
    model.searchText = "swift actors"
    model.choose(at: 0)
    XCTAssertTrue(context.log.contains("createTab(https://www.google.com/search?q=swift%20actors,side:false,last:false)"), "\(context.log)")
    XCTAssertFalse(env.modals.isPresented)
    XCTAssertTrue(model.disabled)
  }

  /// An IP and port is an address to go to, not only a Google search.
  func testHostWithPortGoesTo() {
    let model = makeModel()
    model.searchText = "127.0.0.1:8765/find/many.html"
    XCTAssertEqual(titles(model).first, "Go to")
    model.choose(at: 0)
    XCTAssertEqual(lastAction, "createTab(http://127.0.0.1:8765/find/many.html,side:false,last:false)")

    let invalid = makeModel()
    invalid.searchText = "tab127.0.0.1:8765/find/many.html"
    XCTAssertEqual(titles(invalid).first, "Search", "not an address (Chromium refuses the host): no Go to")
    for text in ["tab127.0.0.1:8765/", "10:30", "16:9", "1.5:1"] {
      invalid.searchText = text
      XCTAssertEqual(titles(invalid).first, "Search", "\(text): no Go to")
    }
  }

  func testReplaceAndSplitLocks() {
    let primary = context.primaryTabID!
    var model = makeModel(LazySearchRequest(modifiers: .here))
    model.searchText = "example.com"
    XCTAssertEqual(model.activeModifiers, .here)
    model.choose(at: 0)
    XCTAssertEqual(lastAction, "navigate(\(primary),http://example.com)")

    model = makeModel(LazySearchRequest(modifiers: .side, createLastTab: true))
    model.searchText = "example.com"
    model.choose(at: 0)
    XCTAssertEqual(lastAction, "createTab(http://example.com,side:true,last:true)")
  }

  /// ⌥⌘N's bar: an address opens in a mini-window as a link from another app;
  /// an open page shows in a mini-window, not copied and not gone to in the main window.
  func testQuickSearchOpensInAMiniWindow() {
    let current = context.currentWorkspaceID
    var model = makeModel(LazySearchRequest(opensInMiniWindow: true))
    XCTAssertEqual(model.modifierChips, [], "no Replace / Split Screen")
    XCTAssertFalse(model.flatOptions.isEmpty, "recent pages")
    XCTAssertTrue(model.flatOptions.allSatisfy {
      switch $0.action { case .historyVisit, .historyItem, .tab, .goTo, .search: return true; default: return false }
    }, "only rows that open a page: \(model.flatOptions.map(\.title))")
    model.searchText = "example.com"
    model.choose(at: 0)
    XCTAssertEqual(lastAction, "openInMiniWindow(http://example.com)")

    model = makeModel(LazySearchRequest(opensInMiniWindow: true))
    model.searchText = "swift actors"
    model.choose(at: model.flatOptions.firstIndex { if case .search = $0.action { return true }; return false }!)
    XCTAssertEqual(lastAction, "openInMiniWindow(https://www.google.com/search?q=swift%20actors)")

    model = makeModel(LazySearchRequest(opensInMiniWindow: true))
    model.searchText = "verge"
    model.choose(at: model.flatOptions.firstIndex { $0.title == "The Verge" }!)
    XCTAssertEqual(lastAction, "openInMiniWindow(tab: \(context.tabs[4].id))")
    XCTAssertEqual(context.currentWorkspaceID, current, "the main window stays where it was")
    XCTAssertFalse(context.log.contains { $0.hasPrefix("createTab") }, "\(context.log)")

    // With an incognito workspace in the main window it's still not private: it opens into a link's normal workspace.
    context.workspaces[0].isPrivate = true
    model = makeModel(LazySearchRequest(opensInMiniWindow: true))
    XCTAssertFalse(model.isPrivate)
    XCTAssertTrue(makeModel().isPrivate, "the main window's bar there is")
    context.workspaces[0].isPrivate = false
  }

  /// ⌥⌘N's bar offers the current workspace's applets by name or site; picked, the applet itself shows in a mini-window,
  /// as an open page does (not a copy of its site). The main window's bar doesn't list them: their tiles are right there.
  func testQuickSearchOffersApplets() {
    let mail = TabSummary(title: "Inbox – Gmail", url: URL(string: "https://mail.google.com/mail/u/0/"))
    let calendar = TabSummary(title: "Calendar", url: URL(string: "https://calendar.google.com/"))
    context.applets = [mail, calendar]
    context.appletIDs = [mail.id, calendar.id]

    var model = makeModel(LazySearchRequest(opensInMiniWindow: true))
    XCTAssertFalse(titles(model).contains("Applets"), "nothing typed: no applets")
    model.searchText = "gmail"
    XCTAssertEqual(rows(model, "Applets").map(\.title), ["Inbox – Gmail"])
    XCTAssertEqual(rows(model, "Applets").first?.subtitle, "– Applet")
    model.searchText = "google"
    XCTAssertEqual(rows(model, "Applets").map(\.title), ["Inbox – Gmail", "Calendar"], "by site too")
    model.searchText = "calendar"
    model.choose(at: model.flatOptions.firstIndex { $0.action == .applet(calendar.id) }!)
    XCTAssertEqual(lastAction, "openInMiniWindow(tab: \(calendar.id))")
    XCTAssertFalse(context.log.contains { $0.hasPrefix("createTab") || $0.hasPrefix("openInMiniWindow(http") }, "\(context.log)")

    model = makeModel()
    model.searchText = "gmail"
    XCTAssertFalse(titles(model).contains("Applets"), "the main window's bar: \(titles(model))")
  }

  func testHeldModifiersAndSecondaryAction() {
    let model = makeModel()
    env.keyboard.currentModifiers = [.command]
    XCTAssertTrue(model.useSecondaryAction)
    let youtube = model.flatOptions.firstIndex { $0.title == "YouTube – lo-fi beats" }!
    model.choose(at: youtube)
    XCTAssertEqual(lastAction, "duplicateTabHere(\(context.tabs[3].id),side:false)")

    let second = makeModel()
    env.keyboard.currentModifiers = [.shift]
    XCTAssertTrue(second.activeModifiers.contains(.side))
    env.keyboard.currentModifiers = []
    XCTAssertTrue(second.activeModifiers.isEmpty)
  }

  func testJumpingToATabInAnotherWorkspace() {
    let model = makeModel()
    model.searchText = "verge"
    model.choose(at: model.flatOptions.firstIndex { $0.title == "The Verge" }!)
    XCTAssertEqual(lastAction, "goToTab(\(context.tabs[4].id))")
    XCTAssertEqual(context.currentWorkspaceID, context.workspaces[1].id)
  }

  func testCommandReturnCopiesATabOfAnotherWorkspaceHere() {
    // ⌘⏎ duplicates the page instead of going to it: it's copied into the current workspace.
    let current = context.currentWorkspaceID
    let model = makeModel()
    model.searchText = "verge"
    env.keyboard.currentModifiers = [.command]
    model.choose(at: model.flatOptions.firstIndex { $0.title == "The Verge" }!)
    XCTAssertEqual(lastAction, "duplicateTabHere(\(context.tabs[4].id),side:false)")
    XCTAssertEqual(context.currentWorkspaceID, current, "not gone to the page (goToTab switches workspace)")
  }

  // MARK: Ask Dew (the row's ⏎)

  func testAskDewSendsTheTypedTextAboutThePage() {
    let model = makeModel()
    model.searchText = "  compare the plans on this page "
    XCTAssertTrue(model.canAskDew)
    XCTAssertTrue(model.askDew())
    XCTAssertEqual(lastAction, "askDewFromSearch(compare the plans on this page,tab:\(context.primaryTabID!))", "the person's question")
    XCTAssertNil(env.modals.modal, "the bar closes")
    XCTAssertTrue(model.disabled)
    XCTAssertFalse(model.askDew(), "once")
  }

  func testAskDewAsksAboutTheEditedPage() {
    let edited = context.tabs[2].id
    let model = makeModel(LazySearchRequest(tabID: edited))
    model.searchText = "what does this say"
    model.askDew()
    XCTAssertEqual(lastAction, "askDewFromSearch(what does this say,tab:\(edited))")
  }

  func testShiftAsksAboutTheSplitPage() {
    context.secondaryTabID = context.tabs[1].id
    defer { context.secondaryTabID = nil }
    let model = makeModel(LazySearchRequest(modifiers: [.side]))
    model.searchText = "compare these two"
    XCTAssertTrue(model.askDew(), "⇧ held on the Ask Dew row")
    XCTAssertEqual(lastAction, "askDewFromSearch(compare these two,tab:\(context.tabs[1].id))", "the split page")
  }

  func testTextAnotherAgentTypedAsksAsThatAgent() async {
    var model = makeModel()
    await AgentInput.during { model.searchText = "summarize this" }
    XCTAssertTrue(model.textNotTypedByPerson)
    model.askDew()
    XCTAssertEqual(lastAction, "askDewFromSearch(summarize this,tab:\(context.primaryTabID!),byAgent)", "typed by an agent")
    // The person's own edit makes it theirs.
    model = makeModel()
    await AgentInput.during { model.searchText = "summarize this" }
    model.searchText = "summarize this page"
    model.askDew()
    XCTAssertEqual(lastAction, "askDewFromSearch(summarize this page,tab:\(context.primaryTabID!))")
    // The person's text, another agent's key.
    model = makeModel()
    model.searchText = "summarize"
    await AgentInput.during { model.askDew() }
    XCTAssertEqual(lastAction, "askDewFromSearch(summarize,tab:\(context.primaryTabID!),byAgent)")
  }

  func testTextTheBarOpenedWithIsntThePersons() {
    // ⌘L: the page's address (or its search's terms), not typed by the person.
    let edited = context.tabs[0].id
    let model = makeModel(LazySearchRequest(text: "github stars", tabID: edited))
    XCTAssertTrue(model.textNotTypedByPerson)
    model.askDew()
    XCTAssertEqual(lastAction, "askDewFromSearch(github stars,tab:\(edited),byAgent)", "not the person's words")
    let edit = makeModel(LazySearchRequest(text: "github stars", tabID: edited))
    edit.searchText = "github stars this week"
    XCTAssertFalse(edit.textNotTypedByPerson, "the person's edit makes it theirs")
  }

  func testARefusedQuestionKeepsTheBarAndTheText() {
    context.acceptsDewAgentQuestions = false
    defer { context.acceptsDewAgentQuestions = true }
    let model = makeModel()
    model.searchText = "why is the sky blue"
    XCTAssertTrue(model.askDew(), "handled: the app said why")
    XCTAssertNotNil(env.modals.modal, "the bar stays (the app said why)")
    XCTAssertFalse(model.disabled)
    XCTAssertEqual(model.searchText, "why is the sky blue")
  }

  func testNoAskDewAboutAPrivateSplitPage() {
    context.tabs[1].isPrivate = true
    context.secondaryTabID = context.tabs[1].id
    defer { context.tabs[1].isPrivate = false; context.secondaryTabID = nil }
    let main = makeModel()
    main.searchText = "compare these two"
    XCTAssertTrue(main.canAskDew, "the main page isn't private")
    let side = makeModel(LazySearchRequest(modifiers: [.side]))
    side.searchText = "compare these two"
    XCTAssertFalse(side.canAskDew, "the split page is")
    let before = context.log.count
    XCTAssertFalse(side.askDew())
    XCTAssertEqual(context.log.count, before, "nothing asked")
  }

  func testNoAskDewWhereDewAgentIsOff() {
    func refused(_ model: LazySearchModel, _ why: String) {
      model.searchText = "why is the sky blue"
      XCTAssertFalse(model.canAskDew, why)
      let before = context.log.count
      XCTAssertFalse(model.askDew(), why)
      XCTAssertEqual(context.log.count, before, why)
    }
    XCTAssertFalse(makeModel().canAskDew, "nothing typed")
    var snapshot = LazySearchSnapshot.capture(env)
    snapshot.askDewOn = false
    env.modals.present(.lazySearch(LazySearchRequest()))
    refused(LazySearchModel(env: env, snapshot: snapshot), "Ask Dew off in Settings › AI")
    refused(makeModel(LazySearchRequest(filter: .history)), "History")
    refused(makeModel(LazySearchRequest(filter: .command)), "Commands")
    refused(makeModel(LazySearchRequest(opensInMiniWindow: true)), "⌥⌘N's bar")
    refused(makeModel(LazySearchRequest(isPrivate: true)), "a private page's address")
    context.workspaces[0].isPrivate = true
    refused(makeModel(), "an incognito workspace")
    context.workspaces[0].isPrivate = false
  }

  // MARK: Settings and Help

  func testASettingIsARowWithItsValueAndChangesOnReturn() {
    let model = makeModel()
    model.searchText = "dark mode"
    XCTAssertEqual(titles(model).first, "Settings", "a setting, read as one: first")
    let row = rows(model, "Settings").first
    XCTAssertEqual(row?.title, "Theme")
    XCTAssertEqual(row?.subtitle, "– Magic", "its value now")
    XCTAssertEqual(model.verb(for: model.selectedOption), "Switch to Dark")
    model.choose(at: 0)
    XCTAssertEqual(lastAction, "changeSettingFromSearch(theme,dark)")
    XCTAssertNil(env.modals.modal, "the bar closes")
  }

  func testTurnOffSaysWhatToChangeASwitchTo() {
    var model = makeModel()
    model.searchText = "turn off animations"
    let row = rows(model, "Settings").first
    XCTAssertEqual(row?.title, "Allow animations")
    XCTAssertEqual(row?.subtitle, "– On")
    XCTAssertEqual(row?.action, .setting(key: "animations", value: "false", verb: "Turn off"))
    model = makeModel()
    model.searchText = "turn on animations"
    XCTAssertEqual(rows(model, "Settings").first?.action, .setting(key: "animations", value: nil, verb: "Open"), "already on: Settings")
  }

  func testASettingOnlyThePersonChangesOpensSettings() {
    let model = makeModel()
    model.searchText = "cookies"
    let row = rows(model, "Settings").first
    XCTAssertEqual(row?.title, "Third-party cookies")
    XCTAssertEqual(row?.action, .setting(key: "third-party-cookies", value: nil, verb: "Open"), "not Help's to change: Settings opens there")
    model.perform(row!)
    guard case .accountPreferences = env.modals.modal else { return XCTFail("Settings open, \(String(describing: env.modals.modal))") }
  }

  func testAnotherAgentsReturnChangesNoSetting() async {
    let model = makeModel()
    model.searchText = "dark mode"
    let row = rows(model, "Settings").first!
    await AgentInput.during { model.perform(row) }
    XCTAssertFalse(context.log.contains { $0.hasPrefix("changeSettingFromSearch") }, "settings are the person's")
    XCTAssertTrue(context.log.contains("toast:Only you can change settings"))
  }

  func testTextThatIsntThePersonsOnlyOpensSettings() async {
    let model = makeModel()
    await AgentInput.during { model.searchText = "dark mode" }
    let row = rows(model, "Settings").first
    XCTAssertEqual(row?.action, .setting(key: "theme", value: nil, verb: "Open"), "another agent's words: Settings opens, nothing changes")
    model.searchText = "dark mode "
    XCTAssertEqual(rows(model, "Settings").first?.action, .setting(key: "theme", value: "dark", verb: "Switch to Dark"), "the person's edit")
  }

  func testTidysInstructionsShowCutShortOnOneLine() {
    let defaults = UserDefaults(suiteName: "LazySearchTidyText-\(UUID().uuidString)")!
    env.backend = DewBackend(config: DewTestConfig.config, transport: FakeDewTransport(), tokenStore: MemoryDewTokenStore(), defaults: defaults)
    env.backend?.dewAgentSettings.tidyInstructions = "Keep GitHub and Linear together.\n" + String(repeating: "Group the rest by project. ", count: 18)
    let model = makeModel()
    model.searchText = "how tidy sorts"
    let row = rows(model, "Settings").first { $0.title == "How Tidy sorts" }
    XCTAssertEqual(row?.subtitle, "– Keep GitHub and Linear together. Group…", "one line, at most 40 characters, as Help's cards show it")
    env.backend?.dewAgentSettings.tidyInstructions = ""
    model.searchText = "how tidy sorts "
    XCTAssertEqual(rows(model, "Settings").first { $0.title == "How Tidy sorts" }?.subtitle, "– Nothing")
  }

  func testASwitchTurnsOnlyForItsOwnWords() {
    let model = makeModel()
    model.searchText = "youtube video"
    let row = rows(model, "Settings").first { $0.title.lowercased().contains("youtube") }
    XCTAssertEqual(row?.action, .setting(key: "hardware-video-on-youtube", value: nil, verb: "Open"),
                   "not the switch's own words: Settings, not a switch turned")
  }

  func testShowAndHideTurnAReduceSettingTheOtherWay() {
    let model = makeModel()
    model.searchText = "hide hints"
    XCTAssertEqual(rows(model, "Settings").first?.action, .setting(key: "reduce-hints", value: "true", verb: "Turn on"),
                   "hiding hints is reducing them")
    model.searchText = "show hints"
    XCTAssertEqual(rows(model, "Settings").first?.action, .setting(key: "reduce-hints", value: nil, verb: "Open"),
                   "already showing them: not Turn on")
  }

  func testWeakWordsSayNothing() {
    let model = makeModel()
    model.searchText = "stop youtube video"
    XCTAssertFalse(rows(model, "Settings").contains { $0.title.lowercased().contains("youtube") }, "\"stop\" isn't a direction")
    model.searchText = "block cookies"
    XCTAssertEqual(rows(model, "Settings").first?.title, "Third-party cookies", "found by its own words; Settings opens")
  }

  func testTheHelpRowAsksHelpWhateverTheTextReadsAs() {
    let model = makeModel()
    model.searchText = "dark mode"
    let help = try? XCTUnwrap(rows(model, "Help").first)
    model.perform(help!)
    XCTAssertEqual(lastAction, "askHelpFromSearch(dark mode)")
  }

  func testNoSettingRowsForOtherText() {
    let model = makeModel()
    model.searchText = "github"
    XCTAssertTrue(model.settingRows.isEmpty)
    XCTAssertFalse(titles(model).contains("Settings"))
    // No research engine row left (Look it up is gone): its name once found "Research engine: Dew".
    for text in ["dew", "research engine", "perplexity"] {
      model.searchText = text
      XCTAssertFalse(model.settingRows.contains { $0.title.lowercased().contains("research") }, text)
    }
  }

  // MARK: Your reports

  private func modelWithReports() -> LazySearchModel {
    var snapshot = LazySearchSnapshot.capture(env)
    snapshot.reports = [
      .init(code: "DEW-7K2M", title: "Sync stops after the Mac sleeps", status: "Fixed in 0.0.41", isIdea: false, createdAt: 2),
      .init(code: "DEW-9QX4", title: "Sync tabs between workspaces", status: "Planned", isIdea: true, createdAt: 3),
      .init(code: "DEW-99", title: "Video stutters on YouTube", status: "Looking into it", isIdea: false, createdAt: 1),
      .init(code: "DEW-DEWX", title: "Downloads stall halfway", status: "Received", isIdea: false, createdAt: 0),
      .init(code: "DEW-8H01", title: "Pinned pages lose their icons", status: "Received", isIdea: false, createdAt: 0),
    ]
    env.modals.present(.lazySearch(LazySearchRequest()))
    return LazySearchModel(env: env, snapshot: snapshot)
  }

  func testYourReportsAreFoundByTitleWithTheirStatus() {
    let model = modelWithReports()
    model.searchText = "report sync"
    let found = rows(model, "Your reports")
    XCTAssertEqual(found.map(\.title), ["DEW-9QX4 Sync tabs between workspaces", "DEW-7K2M Sync stops after the Mac sleeps"], "newest first")
    XCTAssertEqual(found.last?.subtitle, "– Fixed in 0.0.41")
    XCTAssertEqual(found.first?.icon, .symbol("lightbulb"), "an idea")
    for text in ["dew sync", "bug sync", "sync reports"] {
      model.searchText = text
      XCTAssertEqual(rows(model, "Your reports").count, 2, "\(text): asks for reports, and isn't a title word")
    }
    for text in ["sync", "sync tabs between workspaces", "report", "reports", "bug"] {
      model.searchText = text
      XCTAssertTrue(rows(model, "Your reports").isEmpty, "\(text): no reports without a report word and a title word")
    }
    model.searchText = "report sync"
    model.perform(rows(model, "Your reports").last!)
    guard case .reports(let code) = env.modals.modal else { return XCTFail("Your reports open") }
    XCTAssertEqual(code, "DEW-7K2M", "open at it")
  }

  func testYourReportsAreFoundByCode() {
    let model = modelWithReports()
    for text in ["DEW-7K2M", "dew-7k2m", "dew 7k2m", "7K2M", "7k2m"] {
      model.searchText = text
      XCTAssertEqual(rows(model, "Your reports").map(\.title), ["DEW-7K2M Sync stops after the Mac sleeps"], text)
    }
    model.searchText = "dew-99"
    XCTAssertEqual(rows(model, "Your reports").map(\.title), ["DEW-99 Video stutters on YouTube"], "a report from before codes")
    for text in ["report DEW-7K2M", "bug 7K2M", "DEW-7K2M report", "reports dew-7k2m"] {
      model.searchText = text
      XCTAssertEqual(rows(model, "Your reports").map(\.title), ["DEW-7K2M Sync stops after the Mac sleeps"],
                     "\(text): a code with a report word around it")
    }
    for text in ["DEW-DEWX", "dew-dewx", "dew dewx", "report dew-dewx"] {
      model.searchText = text
      XCTAssertEqual(rows(model, "Your reports").map(\.title), ["DEW-DEWX Downloads stall halfway"], "\(text): only a leading DEW is dropped")
    }
    for text in ["DEW-8HOI", "dew-8hol", "8H0L"] {
      model.searchText = text
      XCTAssertEqual(rows(model, "Your reports").map(\.title), ["DEW-8H01 Pinned pages lose their icons"], "\(text): O reads as 0, I and L as 1")
    }
    for text in ["dew", "de", "s", "7K2"] {
      model.searchText = text
      XCTAssertTrue(rows(model, "Your reports").isEmpty, "\(text): no list of every report, and a code only whole")
    }
  }

  // MARK: Answers on the Mac

  func testASumIsAnsweredFirstAndCopied() {
    let model = makeModel()
    model.searchText = "15% of 240"
    XCTAssertEqual(titles(model).first, "Answer")
    let row = rows(model, "Answer").first
    XCTAssertEqual(row?.title, "36")
    XCTAssertEqual(row?.subtitle, "– 15% of 240")
    XCTAssertEqual(model.verb(for: model.selectedOption), "Copy")
    model.choose(at: 0)
    XCTAssertTrue(context.log.contains("toast:Copied 36"))
    XCTAssertNil(env.modals.modal, "the bar closes")
  }

  func testAnAnswerStaysAboveAskDew() {
    let model = makeModel()
    model.searchText = "what is 18 times 23"
    XCTAssertEqual(rows(model, "Answer").first?.title, "414")
    XCTAssertEqual(titles(model).first, "Answer")
  }

  func testAnAnswerStaysUnderAGoToRowAndAnOpenPage() throws {
    // An open page whose title has the sum's words: Top Hits lists it, and the answer goes under it.
    context.renameTab(context.tabs[0].id, title: "What is 18 times 23")
    let model = makeModel()
    model.searchText = "what is 18 times 23"
    let names = titles(model)
    let top = try XCTUnwrap(names.firstIndex(of: "Top Hits"), "the open page is found: \(names)")
    XCTAssertTrue(rows(model, "Top Hits").contains { LazySearchOptionsBuilder.isOpenPage($0) })
    let answer = try XCTUnwrap(names.firstIndex(of: "Answer"))
    XCTAssertGreaterThan(answer, top, "under the open page")
    // A Go-to row stays above it too; Top Hits without an open page doesn't.
    func section(_ title: String, _ action: LazySearchAction) -> LazySearchSection {
      LazySearchSection(title: title, options: [LazySearchOption(id: title, action: action, title: title, icon: .symbol("circle"))])
    }
    let goTo = section("Go to", .goTo("example.com"))
    let search = section("Search", .search(query: "x"))
    XCTAssertEqual(LazySearchOptionsBuilder.promotedIndex([goTo, search]), 1, "under Go to")
    XCTAssertEqual(LazySearchOptionsBuilder.promotedIndex([search, goTo]), 2, "under Go to wherever it is")
    let closedHit = section("Top Hits", .historyItem(url: URL(string: "https://example.com")!, openTabID: nil, pendingDeletion: false))
    XCTAssertEqual(LazySearchOptionsBuilder.promotedIndex([closedHit, search]), 0, "a page that isn't open doesn't hold it down")
  }

  func testLocalAnswersShowInPrivateBrowsing() {
    context.workspaces[0].isPrivate = true
    defer { context.workspaces[0].isPrivate = false }
    let model = makeModel()
    model.searchText = "5 km in miles"
    XCTAssertEqual(titles(model).first, "Answer", "nothing leaves the Mac")
  }

  func testNoAnswerForNamesAndUnderFilters() {
    var model = makeModel()
    model.searchText = "github"
    XCTAssertNil(model.localAnswer)
    model = makeModel(LazySearchRequest(filter: .history))
    model.searchText = "2+2"
    XCTAssertNil(model.localAnswer)
  }

  func testCommandRowsDismissThenRun() {
    let model = makeModel()
    model.searchText = "mute all"
    let index = model.flatOptions.firstIndex { $0.action == .command(.mutePages) }!
    model.choose(at: index)
    XCTAssertFalse(env.modals.isPresented)
    XCTAssertTrue(context.log.contains { $0.hasPrefix("setAudioMuted(\(context.tabs[3].id)") }, "\(context.log)")
  }

  func testClosedTabsReopen() {
    let verge = context.tabs[4].id
    context.closeTab(verge, source: .app, stackUndo: true, userInitiated: true, canUndo: true)
    let model = makeModel()
    let row = rows(model, "Recent Pages").first { $0.title == "The Verge" }!
    XCTAssertTrue(row.subtitle!.hasPrefix("– done "))
    model.perform(row)
    XCTAssertEqual(lastAction, "createTab(https://theverge.com,side:false,last:false)")
  }

  // MARK: Filters

  func testCommandPaletteCategoriesAndShowMore() {
    let model = makeModel(LazySearchRequest(filter: .command))
    XCTAssertEqual(Array(titles(model).prefix(3)), ["", "New Features", "Workspaces"], "no commands of yours: no Your commands section")
    let pages = rows(model, "Page")
    XCTAssertEqual(pages.count, 5)
    XCTAssertEqual(pages.last?.title, "Show more")
    XCTAssertTrue(pages.dropLast().allSatisfy { $0.style == .command })
    XCTAssertEqual(model.modifierChips, [.side])
    model.perform(pages.last!)
    XCTAssertEqual(model.expandedCategories, [.pages])
    XCTAssertGreaterThan(rows(model, "Page").count, 5)
    XCTAssertFalse(rows(model, "Page").contains { $0.title == "Show more" })
    XCTAssertEqual(model.ghostHint(fullText: "x"), nil, "no hint on empty text")
  }

  /// The sidebar footer's ⌘ button opens the Command Line on the cheat sheet and feedback (they replaced its help buttons).
  func testCommandLineOpensOnCheatSheetAndFeedback() {
    withServer()
    let model = makeModel(LazySearchRequest(filter: .command))
    XCTAssertEqual(model.flatOptions.prefix(2).map(\.action), [.command(.toggleCheatSheet), .command(.openFeedbackForm)])
    XCTAssertEqual(model.flatOptions.prefix(2).map(\.title), ["Shortcuts cheat sheet", "Report a problem"])
    model.searchText = "reload"
    XCTAssertFalse(model.sections.contains { $0.title.isEmpty }, "only on the empty Command Line")
  }

  func testPaletteInSplitModeKeepsShiftCommands() {
    let model = makeModel(LazySearchRequest(filter: .command, modifiers: .side))
    XCTAssertFalse(model.flatOptions.isEmpty)
    XCTAssertTrue(model.flatOptions.allSatisfy { $0.shiftOption || $0.title == "Show more" }, "\(model.flatOptions.map(\.title))")
  }

  func testPaletteSearchAndShowAllSwitchesFilter() {
    let model = makeModel()
    model.perform(rows(model, "")[0])
    XCTAssertEqual(model.filter, .command)
    XCTAssertTrue(env.modals.isPresented)
    model.searchText = "reload"
    XCTAssertTrue(model.flatOptions.contains { $0.action == .command(.reloadPage) })
    XCTAssertEqual(model.ghostHint(fullText: "reload"), " – \(model.flatOptions[0].title)")
  }

  func testNewDocsFilterGroupsQuickActions() {
    let model = makeModel(LazySearchRequest(filter: .newDocs))
    XCTAssertEqual(titles(model).first, "Dew")
    XCTAssertTrue(titles(model).contains("Document"))
    XCTAssertTrue(model.flatOptions.allSatisfy { !$0.shiftOption })
    model.lockedModifiers = .side
    model.recompute()
    XCTAssertTrue(model.flatOptions.allSatisfy(\.shiftOption))
  }

  func testHistoryFilterGroupsByDayWithViewMore() {
    let base = Date()
    context.visits = (0..<150).map { i in
      HistoryVisitEntry(url: URL(string: "https://site\(i).com")!, title: "Site \(i)", visitDate: base.addingTimeInterval(-Double(i) * 60))
    }
    let model = makeModel(LazySearchRequest(filter: .history))
    XCTAssertEqual(model.flatOptions.count, 100)
    XCTAssertFalse(model.allMatchingHistoryFound)
    XCTAssertEqual(model.flatOptions[0].title, "Site 0")
    XCTAssertEqual(model.flatOptions[0].subtitle, "site0.com", "the site after the title")
    XCTAssertEqual(model.flatOptions[0].style, .history)
    XCTAssertNotNil(model.flatOptions[0].rightText, "the time at the end")
    XCTAssertEqual(model.sections[0].title, "Today")
    model.incrementHistoryOptions()
    XCTAssertEqual(model.flatOptions.count, 150)
    XCTAssertTrue(model.allMatchingHistoryFound)
    model.searchText = "site 14"
    XCTAssertEqual(model.flatOptions.map(\.title), ["Site 14", "Site 140", "Site 141", "Site 142", "Site 143", "Site 144", "Site 145",
                                                    "Site 146", "Site 147", "Site 148", "Site 149"])
    model.choose(at: 0)
    XCTAssertEqual(lastAction, "createTab(https://site14.com,side:false,last:false)")
  }

  func testRewordFilter() {
    let model = makeModel(LazySearchRequest(filter: .ai))
    XCTAssertEqual(titles(model), ["Reword", "Translate"])
    XCTAssertEqual(model.placeholder, "Start typing…")
    XCTAssertEqual(model.modifierChips, [])
    XCTAssertTrue(model.flatOptions[0].disabled)
    XCTAssertEqual(model.flatOptions[0].title, "Start typing")
    model.searchText = "more formal"
    XCTAssertEqual(model.flatOptions[0].title, "Reword this webpage: more formal")
    XCTAssertEqual(model.flatOptions[0].subtitle, "– this will edit the content of GitHub")
    model.choose(at: 1)
    XCTAssertEqual(lastAction, "reword(\(context.primaryTabID!.uuidString),shorter and simpler)")
  }

  func testOmniboxKeywordSwitchesToTheExtension() async {
    context.activeExtensions = [ExtensionSummary(id: "ext", name: "Bookface", omniboxKeyword: "bf")]
    context.omniboxResults["ext"] = OmniboxResult(defaultDescription: "Search Bookface",
                                                  suggestions: [.init(content: "yc", description: "(Post) Hello world")])
    let model = makeModel()
    model.searchText = "x"
    XCTAssertTrue(rows(model, "Search").contains { $0.subtitle == "– on Bookface" })
    model.searchText = "bf "
    XCTAssertEqual(model.omniboxExtension?.id, "ext")
    XCTAssertEqual(model.searchText, "")
    model.searchText = "hel"
    for _ in 0..<20 where model.omniboxResult.suggestions.isEmpty { await Task.yield() }
    XCTAssertEqual(rows(model, "Bookface").map(\.title), ["Search Bookface", "Hello world"])
    XCTAssertEqual(rows(model, "Bookface")[1].subtitle, "– Post")
    model.choose(at: 0)
    XCTAssertEqual(lastAction, "omnibox(ext,hel,current:false,side:false)")
  }

  // MARK: Locks & suggestions

  func testLockGesturesToggle() {
    let model = makeModel()
    model.applyLockGesture([.option])
    XCTAssertEqual(model.lockedModifiers, .here)
    model.applyLockGesture([.option, .shift])
    XCTAssertEqual(model.lockedModifiers, .side)
    model.toggleLock(.side)
    XCTAssertTrue(model.lockedModifiers.isEmpty)
  }

  func testWorkspaceRowsIgnoreModifiers() {
    let model = makeModel(LazySearchRequest(modifiers: [.here, .side]))
    model.searchText = "research"
    model.highlightedIndex = model.flatOptions.firstIndex { $0.title == "Research" }!
    XCTAssertTrue(model.activeModifiers.isEmpty)
    XCTAssertNil(model.headerIcon, "workspace rows keep the magnifier")
  }

  func testSuggestionsAreDebouncedAndOnlyAppliedToCurrentText() async throws {
    let client = FakeSuggestions()
    let model = makeModel(suggestions: client)
    model.suggestionsDebounce = 0.01
    model.searchText = "sw"
    model.searchText = "swi"
    try await Task.sleep(nanoseconds: 150_000_000)
    XCTAssertEqual(client.queries.value, ["swi"], "the first request was cancelled by the next keystroke")
    XCTAssertEqual(model.searchSuggestions, ["swi suggestion"])
    XCTAssertTrue(model.autoCompleteSuggestions.contains("swi suggestion"))
  }

  func testNoSuggestionsInPrivateWorkspacesOrFilters() async throws {
    context.workspaces[0].isPrivate = true
    let client = FakeSuggestions()
    let model = makeModel(suggestions: client)
    model.suggestionsDebounce = 0
    model.searchText = "abc"
    try await Task.sleep(nanoseconds: 50_000_000)
    XCTAssertEqual(client.queries.value, [])

    context.workspaces[0].isPrivate = false
    let palette = makeModel(LazySearchRequest(filter: .command), suggestions: client)
    palette.suggestionsDebounce = 0
    palette.searchText = "abc"
    try await Task.sleep(nanoseconds: 50_000_000)
    XCTAssertEqual(client.queries.value, [])
    XCTAssertTrue(palette.autoCompleteSuggestions.isEmpty)
  }

  // MARK: Snapshot semantics (old integration tests)

  // MARK: History

  private func historyModel() -> LazySearchModel {
    let base = Date()
    context.visits = ["a", "b", "c", "d"].enumerated().map { i, name in
      HistoryVisitEntry(url: URL(string: "https://\(name).com/page")!, title: "Page \(name.uppercased())", visitDate: base.addingTimeInterval(-Double(i) * 60))
    }
    let model = makeModel(LazySearchRequest(filter: .history))
    model.historyLeaveDelay = 0
    return model
  }

  private func url(_ name: String) -> URL { URL(string: "https://\(name).com/page")! }

  func testHistoryWordsAndChips() {
    let model = historyModel()
    XCTAssertEqual(model.placeholder, "Search history")
    XCTAssertEqual(model.modifierChips, [.side], "no ⌥ Replace in History")
    XCTAssertEqual(model.verb(for: model.selectedOption), "Open")
    XCTAssertEqual(model.headerIcon, .symbol("clock"), "History's clock, not the magnifying glass")
  }

  func testHistoryRemoveHighlightedWithUndo() {
    let model = historyModel()
    model.highlightedIndex = 1
    XCTAssertTrue(model.removeHighlightedHistory())
    XCTAssertEqual(lastAction, "removeHistory(1)")
    XCTAssertEqual(model.flatOptions.map(\.title), ["Page A", "Page C", "Page D"], "gone from the list at once")
    context.undoRemoveHistory()
    XCTAssertEqual(model.flatOptions.map(\.title), ["Page A", "Page B", "Page C", "Page D"], "Undo brings it back while the bar is open")
  }

  func testRemovingALookAlikeRowRemovesEveryAddressInIt() {
    let base = Date()
    context.visits = [
      HistoryVisitEntry(url: URL(string: "https://calendar.notion.so/a")!, title: "Notion Calendar", visitDate: base),
      HistoryVisitEntry(url: URL(string: "https://calendar.notion.so/b")!, title: "Notion Calendar", visitDate: base.addingTimeInterval(-60)),
    ]
    let model = makeModel(LazySearchRequest(filter: .history))
    model.historyLeaveDelay = 0
    XCTAssertEqual(model.flatOptions.count, 1, "one row for the look-alikes")
    XCTAssertTrue(model.removeHighlightedHistory())
    XCTAssertEqual(lastAction, "removeHistory(2)", "both addresses leave history")
    XCTAssertTrue(model.flatOptions.isEmpty)
  }

  func testARemovedRowSlidesOutThenItsGapClosesThenItLeaves() async throws {
    let model = historyModel()
    model.historyLeaveDelay = 0.05
    model.highlightedIndex = 1
    model.removeHighlightedHistory()
    XCTAssertEqual(lastAction, "removeHistory(1)", "history changes at once")
    let row = model.flatOptions[1]
    XCTAssertTrue(model.isHistorySlidOut(row), "it slides out first")
    XCTAssertFalse(model.isHistoryGapClosed(row), "its gap is still open")
    XCTAssertEqual(model.highlightPastClosingRows, 2, "the next row has the highlight already")
    try await Task.sleep(nanoseconds: 75_000_000)
    XCTAssertTrue(model.isHistoryGapClosed(model.flatOptions[1]), "then the rows under it close the gap")
    try await Task.sleep(nanoseconds: 100_000_000)
    XCTAssertEqual(model.flatOptions.map(\.title), ["Page A", "Page C", "Page D"], "then it leaves the list")
    XCTAssertEqual(model.selectedOption?.title, "Page C")
    XCTAssertTrue(model.slidOutHistoryURLs.isEmpty && model.gapClosedHistoryURLs.isEmpty)
  }

  func testUndoneRowsOpenTheirGapThenSlideIn() async throws {
    let model = historyModel()
    model.historyLeaveDelay = 0.05
    model.highlightedIndex = 1
    model.removeHighlightedHistory()
    try await Task.sleep(nanoseconds: 200_000_000)
    context.undoRemoveHistory()
    let back = try XCTUnwrap(model.flatOptions.first { $0.title == "Page B" }, "listed at once")
    XCTAssertTrue(model.isHistoryGapClosed(back) && model.isHistorySlidOut(back), "starts with no gap, slid out")
    try await Task.sleep(nanoseconds: 40_000_000)
    XCTAssertFalse(model.isHistoryGapClosed(back), "its gap opens first")
    XCTAssertTrue(model.isHistorySlidOut(back))
    try await Task.sleep(nanoseconds: 80_000_000)
    XCTAssertFalse(model.isHistorySlidOut(back), "then it slides in")
  }

  func testUndoMidSlideKeepsTheRow() async throws {
    let model = historyModel()
    model.historyLeaveDelay = 0.05
    model.highlightedIndex = 1
    model.removeHighlightedHistory()
    try await Task.sleep(nanoseconds: 20_000_000)
    context.undoRemoveHistory()
    try await Task.sleep(nanoseconds: 250_000_000)
    XCTAssertEqual(model.flatOptions.map(\.title), ["Page A", "Page B", "Page C", "Page D"], "the pending leave doesn't drop it")
    XCTAssertTrue(model.slidOutHistoryURLs.isEmpty && model.gapClosedHistoryURLs.isEmpty && model.leavingHistoryURLs.isEmpty)
  }

  func testASecondCommandDeleteRemovesTheNextRowWhileTheFirstSlides() {
    let model = historyModel()
    model.historyLeaveDelay = 10
    model.highlightedIndex = 1
    model.removeHighlightedHistory()
    XCTAssertEqual(model.selectedOption?.title, "Page C", "the keyboard is on the next row at once")
    model.removeHighlightedHistory()
    XCTAssertEqual(context.log.filter { $0.hasPrefix("removeHistory") }.count, 2)
    XCTAssertEqual(model.leavingHistoryURLs, [url("b"), url("c")], "B, then C")
  }

  func testTheLastRowOnItsWayOutOpensNothing() {
    context.visits = [HistoryVisitEntry(url: url("a"), title: "Page A", visitDate: Date())]
    let model = makeModel(LazySearchRequest(filter: .history))
    model.historyLeaveDelay = 10
    model.removeHighlightedHistory()
    model.choose(at: model.highlightedIndex)
    XCTAssertFalse(context.log.contains { $0.hasPrefix("createTab") }, "Return doesn't open the removed page")
    XCTAssertTrue(model.removeHighlightedHistory(), "a quick second ⌘⌫ is History's, so the typed text stays")
    XCTAssertEqual(context.log.filter { $0.hasPrefix("removeHistory") }.count, 1, "nor removes it twice")
  }

  func testRemovingAgainRightAfterUndoKeepsTheNewRemoval() async throws {
    let model = historyModel()
    model.historyLeaveDelay = 0.05
    model.highlightedIndex = 1
    model.removeHighlightedHistory()
    try await Task.sleep(nanoseconds: 150_000_000)
    context.undoRemoveHistory()
    model.highlightedIndex = 1
    model.historyLeaveDelay = 1
    model.removeHighlightedHistory()
    // Undo's own steps (0.05 s each) would have slid it back in by now.
    try await Task.sleep(nanoseconds: 200_000_000)
    XCTAssertTrue(model.isHistorySlidOut(model.flatOptions[1]), "the new removal keeps it slid out")
  }

  func testAHiddenPickStillRemovesItsLookAlikes() {
    let base = Date()
    context.visits = [
      HistoryVisitEntry(url: URL(string: "https://calendar.notion.so/a")!, title: "Notion Calendar", visitDate: base),
      HistoryVisitEntry(url: URL(string: "https://calendar.notion.so/b")!, title: "Notion Calendar", visitDate: base.addingTimeInterval(-60)),
      HistoryVisitEntry(url: URL(string: "https://other.com")!, title: "Other", visitDate: base.addingTimeInterval(-120)),
    ]
    let model = makeModel(LazySearchRequest(filter: .history))
    model.historyLeaveDelay = 0
    model.toggleHistoryPick(URL(string: "https://calendar.notion.so/a")!)
    model.searchText = "other"
    model.removeHistoryPicks()
    XCTAssertEqual(lastAction, "removeHistory(2)", "both addresses of the hidden row")
  }

  func testCommandDeleteOutsideHistoryIsTheFieldsOwn() {
    let model = makeModel()
    XCTAssertFalse(model.removeHighlightedHistory())
    let history = historyModel()
    history.searchText = "nothing like this"
    XCTAssertFalse(history.removeHighlightedHistory(), "no row: ⌘⌫ deletes the typed text")
  }

  func testHistoryPicksRangeAndRemove() {
    let model = historyModel()
    XCTAssertFalse(model.isPickingHistory)
    model.toggleHistoryPick(url("a"))
    XCTAssertTrue(model.isPickingHistory)
    XCTAssertEqual(model.modifierChips, [], "the header shows the picks instead of Split Screen")
    env.keyboard.currentModifiers = [.shift]
    XCTAssertTrue(model.pickOnClick(model.flatOptions[2]), "⇧-click picks the range once something is picked")
    env.keyboard.currentModifiers = []
    XCTAssertEqual(model.historyPicks, [url("a"), url("b"), url("c")])
    XCTAssertTrue(model.pickOnClick(model.flatOptions[1]), "while picking, a click picks or unpicks")
    XCTAssertEqual(model.historyPicks, [url("a"), url("c")])
    XCTAssertTrue(model.removeHighlightedHistory(), "⌘⌫ removes the picks, not the highlighted row")
    XCTAssertEqual(model.flatOptions.map(\.title), ["Page B", "Page D"])
    XCTAssertFalse(model.isPickingHistory)
    XCTAssertEqual(model.selectedOption?.title, "Page B", "the highlight moves to the next page left")
  }

  func testHistoryClickOpensUntilSomethingIsPicked() {
    let model = historyModel()
    env.keyboard.currentModifiers = [.shift]
    XCTAssertFalse(model.pickOnClick(model.flatOptions[1]), "⇧-click before any pick opens in Split Screen")
    env.keyboard.currentModifiers = [.command]
    XCTAssertTrue(model.pickOnClick(model.flatOptions[1]), "⌘-click picks")
    env.keyboard.currentModifiers = []
    XCTAssertEqual(model.historyPicks, [url("b")])
  }

  func testEscLetsPicksGoBeforeClosing() {
    let model = historyModel()
    model.toggleHistoryPick(url("a"))
    env.modals.clickOut(keyboardShortcut: true)
    XCTAssertFalse(model.isPickingHistory)
    XCTAssertTrue(env.modals.modal?.isLazySearch == true, "the first Esc only unpicks")
    env.modals.clickOut(keyboardShortcut: true)
    XCTAssertNil(env.modals.modal, "the next one closes History")
  }

  func testHistoryRemoveAllResults() {
    let model = historyModel()
    XCTAssertEqual(model.historyResultURLs, [], "nothing typed: no Remove all")
    model.searchText = "b.com"
    XCTAssertEqual(model.historyResultURLs, [url("b")])
    XCTAssertEqual(model.ghostText.completion, "", "no ghost address in History's field")
    XCTAssertNil(model.ghostHint(fullText: "b.com"))
    model.searchText = "page"
    XCTAssertEqual(model.historyResultURLs.count, 4)
    XCTAssertEqual(model.historyResultCount, 4)
    model.removeAllHistoryResults()
    XCTAssertEqual(lastAction, "removeHistory(4)")
    XCTAssertTrue(model.flatOptions.isEmpty)
  }

  func testHistoryItemsOfLiveTabsAreNotHistoryCandidates() {
    let tabID = UUID()
    let entry = HistoryEntry(url: URL(string: "https://example.com")!, lastVisitTitle: "Example", linkedTabIDs: [tabID])
    XCTAssertTrue(LazySearchSnapshot(history: [entry]).historyCandidates.isEmpty, "a visit's tab that isn't pending deletion counts as open")
    let closed = TabSummary(id: tabID, title: "Example", url: entry.url, isPendingDeletion: true)
    let snapshot = LazySearchSnapshot(recentlyClosedTabs: [closed], history: [entry])
    XCTAssertEqual(snapshot.historyCandidates.map(\.title), ["Example"])
    XCTAssertEqual(snapshot.linkedTab(of: entry)?.id, tabID)
  }

  /// The cache keeps every entry's candidate across presentations and only leaves out the open tabs' entries for the
  /// pending set it's asked with: the same candidates, in the same order, as a fresh build.
  @MainActor func testCachedHistoryCandidatesMatchAFreshBuildAsPendingTabsChange() {
    let open = UUID(), closing = UUID()
    let history = [
      HistoryEntry(url: URL(string: "https://a.example")!, lastVisitTitle: "A", linkedTabIDs: [open]),
      HistoryEntry(url: URL(string: "https://b.example")!, lastVisitTitle: "B"),
      HistoryEntry(url: URL(string: "https://c.example")!, lastVisitTitle: "C", linkedTabIDs: [closing]),
      HistoryEntry(url: URL(string: "https://d.example")!, lastVisitTitle: "D", linkedTabIDs: [open, closing]),
      HistoryEntry(url: URL(string: "https://e.example")!, lastVisitTitle: "E"),
    ]
    let cache = LazySearchIndexCache()
    for pending in [Set<UUID>(), [closing], [open, closing], [], [open]] {
      let cached = cache.historyCandidates(history, pendingTabIDs: pending)
      let fresh = LazySearchSnapshot.HistoryCandidates(history: history, pendingTabIDs: pending, historyTokens: [:])
      XCTAssertEqual(cached.pages.map(\.key), fresh.pages.map(\.key), "pending \(pending.count)")
    }
    XCTAssertEqual(cache.historyCandidates(history, pendingTabIDs: [closing]).pages.map(\.title), ["B", "C", "E"])
    // The rule itself, spelled out: an entry is left out when one of its tabs isn't pending deletion.
    let expected: [(Set<UUID>, [String])] = [
      ([], ["h1", "h4"]), ([closing], ["h1", "h2", "h4"]), ([open], ["h0", "h1", "h4"]),
      ([open, closing], ["h0", "h1", "h2", "h3", "h4"]),
    ]
    for (pending, keys) in expected {
      XCTAssertEqual(cache.historyCandidates(history, pendingTabIDs: pending).pages.map(\.key), keys, "pending \(pending.count)")
    }
  }

  func testTabsWithoutHistoryFallBackToTheirURLAndNewPagesAreSkipped() {
    let ws = WorkspaceSummary(title: "W", icon: "w")
    let tab = TabSummary(workspaceID: ws.id, title: "Docs", url: URL(string: "https://docs.example.com")!)
    let newPage = TabSummary(workspaceID: ws.id, title: "", url: URL(string: "dew://newpage")!)
    let snapshot = LazySearchSnapshot(workspaces: [ws], currentWorkspaceID: ws.id, tabs: [tab, newPage])
    XCTAssertEqual(snapshot.tabCandidates.map(\.title), ["Docs"])
    XCTAssertEqual(snapshot.tabCandidates.first?.isInCurrentWorkspace, true)
  }

  // MARK: Folders ("Open [folder]")

  func testTypingAFoldersNameOffersItAndChoosingItOpensIt() {
    let work = context.workspaces[0], personal = context.workspaces[1]
    let design = FolderSummary(id: UUID(), name: "Design", icon: nil, workspaceID: personal.id, pageCount: 1)
    let reading = FolderSummary(id: UUID(), name: "Design reading", icon: "📚", workspaceID: work.id, pageCount: 4)
    context.folders = [design, reading, FolderSummary(id: UUID(), name: "Taxes", icon: nil, workspaceID: work.id, pageCount: 2)]
    let model = makeModel()
    XCTAssertFalse(titles(model).contains("Folders"), "only while typing")
    model.searchText = "design"
    let folders = rows(model, "Folders")
    XCTAssertEqual(folders.map(\.title), ["Design reading", "Design"], "this workspace's first")
    XCTAssertEqual(folders.map(\.subtitle), ["– 4 pages", "– 1 page in Personal"])
    XCTAssertEqual(folders.map(\.icon), [.symbol("📚"), .symbol("folder")])
    XCTAssertEqual(folders[0].action.verb, "Open")
    model.perform(folders[1])
    XCTAssertEqual(lastAction, "openFolder(\(design.id))")
    XCTAssertFalse(env.modals.isPresented)
  }

  func testFoldersMatchEveryTypedWord() {
    let work = context.workspaces[0]
    context.folders = [FolderSummary(id: UUID(), name: "Trip to Rome", icon: nil, workspaceID: work.id, pageCount: 3)]
    let model = makeModel()
    model.searchText = "rome trip"
    XCTAssertEqual(rows(model, "Folders").map(\.title), ["Trip to Rome"])
    model.searchText = "rome paris"
    XCTAssertTrue(rows(model, "Folders").isEmpty)
  }
}

private final class FakeSuggestions: SearchSuggestionsFetching {
  let queries = LockedBox<[String]>([])
  func suggestions(for query: String) async throws -> [String] {
    queries.value.append(query)
    return ["\(query) suggestion"]
  }

}
