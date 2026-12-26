import AppKit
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
    let defaults = UserDefaults(suiteName: TestDefaults.name("LazySearchServer-"))!
    env.backend = DewBackend(config: DewTestConfig.config, transport: FakeDewTransport(), tokenStore: MemoryDewTokenStore(), defaults: defaults)
  }

  /// Last recorded app action (modal presentation bookkeeping excluded).
  private var lastAction: String? { context.log.last { !$0.hasPrefix("modalPresented") } }

  private func titles(_ model: LazySearchModel) -> [String] { model.sections.map(\.title) }
  private func rows(_ model: LazySearchModel, _ section: String) -> [LazySearchOption] {
    model.sections.first { $0.title == section }?.options ?? []
  }
  private func isSearch(_ option: LazySearchOption?) -> Bool { if case .search = option?.action { return true }; return false }
  /// A History row is slid out (`slidOutHistoryURLs`, which the AppKit list reads).
  private func isSlidOut(_ model: LazySearchModel, _ option: LazySearchOption) -> Bool {
    guard case .historyVisit(let url) = option.action else { return false }
    return model.slidOutHistoryURLs.contains(url)
  }
  private func isGoTo(_ option: LazySearchOption?) -> Bool { if case .goTo = option?.action { return true }; return false }
  private func searchRow(_ model: LazySearchModel) -> LazySearchOption? { model.flatOptions.first { isSearch($0) } }
  private func isJump(_ option: LazySearchOption?, to tab: UUID) -> Bool {
    if case .historyItem(_, let id?, false) = option?.action { return id == tab && option?.id.hasPrefix("Jump|") == true }
    return false
  }
  /// The bar's top rows: what they are, in order ("search", "go", "jump", "dewAgent", "mode").
  private func top(_ model: LazySearchModel) -> [String] {
    (model.sections.first?.options ?? []).map { option in
      switch option.action {
      case .search: return "search"
      case .goTo: return "go"
      case .historyItem: return "jump"
      case .askDew: return "dewAgent"
      case .enterMode: return "mode"
      default: return option.action.name
      }
    }
  }

  /// What was typed in a New Page's search, left and shown again (`Draft`): its text, mode and ⇧ chip, with rows of its own,
  /// and still not the person's when it wasn't. Nothing is kept of an empty field, or once a row ran.
  func testADraftPutsBackWhatWasInTheField() throws {
    let page = context.newPage(inSide: false)
    let request = LazySearchRequest(createLastTab: true, newPageID: page)
    let left = makeModel(request)
    XCTAssertNil(left.draft, "an empty field")
    left.filter = .history
    left.lockedModifiers = .side
    left.searchText = "git hub"
    let draft = try XCTUnwrap(left.draft)
    XCTAssertEqual(draft.caret, NSRange(location: 7, length: 0), "the caret after the text")
    left.releaseClosedState()

    let back = makeModel(request)
    back.restore(draft)
    XCTAssertEqual(back.searchText, "git hub")
    XCTAssertEqual(back.filter, .history)
    XCTAssertEqual(back.lockedModifiers, .side)
    XCTAssertEqual(back.restoredCaret, draft.caret)
    XCTAssertFalse(back.textNotTypedByPerson)

    // Its page sent to the other pane meanwhile: that pane's ⇧, not the one it opened with.
    let side = LazySearchRequest(modifiers: .side, createLastTab: true, newPageID: page)
    let inMain = makeModel(request), inSide = makeModel(side)
    inMain.searchText = "git"
    inSide.searchText = "git"
    let (fromMain, fromSide) = (try XCTUnwrap(inMain.draft), try XCTUnwrap(inSide.draft))
    let nowInSide = makeModel(side), nowInMain = makeModel(request)
    nowInSide.restore(fromMain)
    nowInMain.restore(fromSide)
    XCTAssertEqual(nowInSide.lockedModifiers, .side)
    XCTAssertEqual(nowInMain.lockedModifiers, [])

    let plain = makeModel(request)
    plain.searchText = "github"
    let rows = plain.flatOptions.map(\.id)
    let again = makeModel(request)
    again.restore(try XCTUnwrap(plain.draft))
    XCTAssertEqual(again.flatOptions.map(\.id), rows, "the rows for it")
    XCTAssertFalse(rows.isEmpty)
    again.choose(at: 0)
    XCTAssertNil(again.draft, "a row ran: nothing left to keep")

    let prefilled = makeModel(LazySearchRequest(text: "from a page", createLastTab: true, newPageID: page))
    let other = makeModel(request)
    other.restore(try XCTUnwrap(prefilled.draft))
    XCTAssertTrue(other.textNotTypedByPerson, "text the person didn't type stays so")
  }

  // MARK: Empty state

  /// The empty bar: the page you were last on first, then recent pages and the other workspaces,
  /// each once; no "Search all Dew Commands" row (⌘K is in the footer).
  func testEmptyStateSections() {
    withServer()
    let model = makeModel()
    XCTAssertEqual(titles(model), ["Recent pages", "Workspaces", ""])
    // The two commands always there: every command (Tab) and customer support.
    XCTAssertEqual(model.flatOptions.suffix(2).map(\.title), ["Commands", "Customer support"])
    XCTAssertEqual(model.flatOptions.suffix(2).first?.action, .enterMode(.filter(.command)))
    let recent = rows(model, "Recent pages")
    XCTAssertEqual(recent.map(\.title), ["YouTube – lo-fi beats", "Linear – Issues", "The Verge"], "up to 3, the main tab left out")
    XCTAssertEqual(recent[1].subtitle, "– 10 minutes ago in Work")
    XCTAssertNil(recent[1].subtitleIcon, "no workspace emoji after the text")
    XCTAssertEqual(recent.first?.secondaryAction, .duplicate)
    XCTAssertEqual(rows(model, "Workspaces").map(\.title), ["Personal", "Research"], "the others, the current one left out")
    XCTAssertEqual(rows(model, "Workspaces").first?.subtitle, "– 1 hour ago")
    XCTAssertFalse(model.flatOptions.contains { $0.title == "Search all Dew Commands" })
    XCTAssertEqual(model.highlightedIndex, 0, "Enter goes back to the last page")
    XCTAssertEqual(model.placeholder, "Search or ask a question")
    XCTAssertEqual(model.modifierChips, [.here, .side])
  }

  func testWalkthroughPagesStepHidesPageSections() {
    context.chrome.walkthroughOnPagesStep = true
    XCTAssertEqual(titles(makeModel()), [])
  }

  // MARK: Typing

  /// A row's hover takes the highlight only once the pointer has moved since the rows last changed under it. Before, a
  /// pointer resting where the bar's rows open took the highlight from the first row as the typed rows came in.
  func testARowsHoverWaitsForThePointerToMoveSinceTheRowsChanged() {
    var pointer = CGPoint(x: 500, y: 400)
    let model = makeModel()
    model.restingPointer = RestingPointer { pointer }
    model.searchText = "git"
    XCTAssertFalse(model.restingPointer.pointerMoved(), "typed rows under a still pointer: its hover is the rows moving")
    pointer.x += 0.5
    XCTAssertFalse(model.restingPointer.pointerMoved(), "within a point, it still rests")
    pointer.y -= 3
    XCTAssertTrue(model.restingPointer.pointerMoved(), "moved: a hover takes the highlight")
    XCTAssertTrue(model.restingPointer.pointerMoved(), "and every hover after it")
    model.searchText = "gith"
    XCTAssertFalse(model.restingPointer.pointerMoved(), "the rows changed again under it: resting again")
  }

  func testTypingRanksOpenTabsAsPages() {
    let model = makeModel()
    model.searchText = "git"
    let search = searchRow(model)!
    XCTAssertEqual(search.title, "git")
    XCTAssertEqual(search.subtitle, "– on Google")
    let hit = rows(model, "Pages").first { $0.title == "GitHub" } ?? model.flatOptions.first { $0.title == "GitHub" }!
    XCTAssertEqual(hit.subtitle, "– already open here")
    XCTAssertEqual(hit.action, .historyItem(url: URL(string: "https://github.com")!, openTabID: context.tabs[0].id, pendingDeletion: false))
    XCTAssertEqual(model.flatOptions.filter { $0.title == "GitHub" && $0.url?.host() == "github.com" && $0.style != .command }.count, 1,
                   "the history item of an open tab isn't listed twice")
    XCTAssertEqual(model.highlightedIndex, 0)
  }

  func testOtherWorkspaceTabsSayWhereTheyAre() {
    let model = makeModel()
    model.searchText = "verge"
    let hit = model.flatOptions.first { $0.title == "The Verge" }!
    XCTAssertEqual(hit.subtitle, "– already open in Personal")
    XCTAssertNil(hit.subtitleIcon, "the workspace's name, not its emoji too")
  }

  /// A site the person visits, offered by the inline completion, leads the list above Search.
  func testInlineDomainSuggestionLeadsWithGoTo() {
    let model = makeModel()
    model.searchText = "git"
    model.setAutocompleteSuggestion("github.com")
    XCTAssertTrue(isGoTo(model.flatOptions.first))
    XCTAssertEqual(model.flatOptions.first?.title, "github.com")
    XCTAssertTrue(model.isGoToHighlighted)
    XCTAssertEqual(model.ghostText.typed, "github.com")
    XCTAssertNil(model.ghostHint(fullText: "github.com"))
    XCTAssertEqual(model.autoCompleteSuggestions.first, "github.com", "history domain outranks the defaults")
    XCTAssertEqual(searchRow(model)?.title, "git", "Search isn't highlighted: it keeps the typed text")
  }

  /// Search suggestions never overwrite the typed Search row: up to two appear as separate rows under the top rows,
  /// deduplicating the typed query and any Go-to site, supporting spelling fixes, keeping the highlight pinned when
  /// arriving late, and pruning stale suggestions on edit.
  func testSearchRowKeepsTypedTextAndListsUpToTwoSuggestionsBelow() async throws {
    let client = FixedSuggestions([
      "tes": ["tes", "TES", "  ", "test", "Test", "tesla", "tesla stock"],
      "reciepe": ["recipe", "recipe finder", "recipes"],
      "git": ["github.com", "git rebase", "git stash", "git log"],
      "xyz": [],
    ])
    let model = makeModel(suggestions: client)
    model.suggestionsDebounce = 0
    model.searchText = "tes"
    await model.suggestionsArrived()

    // Search row stays exact; Return searches "tes", never "test".
    XCTAssertEqual(model.flatOptions.first?.id, "Search|query")
    XCTAssertEqual(model.flatOptions.first?.title, "tes")
    XCTAssertEqual(model.flatOptions.first?.action, .search(query: "tes"))
    XCTAssertEqual(model.ghostText.completion, "", "no gray completion on the typed Search row")
    XCTAssertFalse(model.autoCompleteSuggestions.contains("test"), "search suggestions stay out of inline autocomplete")

    // Up to two deduplicated suggestions sit right under the top rows (Search + Ask Dew), ahead of other groups,
    // carrying the active search engine's icon.
    let suggestionRows = model.flatOptions.filter(\.isSearchSuggestion)
    XCTAssertEqual(suggestionRows.map(\.title), ["test", "tesla"])
    XCTAssertEqual(suggestionRows.map(\.icon), [SearchEngine.google.icon, SearchEngine.google.icon])
    let askIndex = try XCTUnwrap(model.flatOptions.firstIndex { $0.action == .askDew })
    XCTAssertEqual(askIndex, 1)
    XCTAssertEqual(model.flatOptions[2].title, "test")
    XCTAssertEqual(model.flatOptions[3].title, "tesla")

    // Even a stray non-domain autocomplete suggestion never overwrites Search.
    model.setAutocompleteSuggestion("test")
    XCTAssertEqual(model.flatOptions.first?.title, "tes")
    model.choose(at: 0)
    XCTAssertEqual(lastAction, "createTab(https://www.google.com/search?q=tes,side:false,last:false)")

    // Choosing a suggestion row searches that suggestion; with Ask Dew off, suggestions sit directly under Search.
    var noDewAgentSnapshot = LazySearchSnapshot.capture(env)
    noDewAgentSnapshot.askDewOn = false
    env.modals.present(.lazySearch(LazySearchRequest()))
    let noDewAgent = LazySearchModel(env: env, suggestionsClient: client, snapshot: noDewAgentSnapshot)
    noDewAgent.suggestionsDebounce = 0
    noDewAgent.searchText = "tes"
    await noDewAgent.suggestionsArrived()
    XCTAssertEqual(noDewAgent.flatOptions.prefix(3).map(\.title), ["tes", "test", "tesla"])
    noDewAgent.choose(at: 2)
    XCTAssertEqual(lastAction, "createTab(https://www.google.com/search?q=tesla,side:false,last:false)")

    // Non-prefix spelling corrections appear as rows too, with no ghost text.
    let typo = makeModel(suggestions: client)
    typo.suggestionsDebounce = 0
    typo.searchText = "reciepe"
    await typo.suggestionsArrived()
    XCTAssertEqual(typo.flatOptions.first?.title, "reciepe")
    XCTAssertEqual(typo.flatOptions.filter(\.isSearchSuggestion).map(\.title), ["recipe", "recipe finder"])
    typo.highlightedIndex = try XCTUnwrap(typo.flatOptions.firstIndex { $0.title == "recipe" })
    XCTAssertEqual(typo.ghostText.completion, "")
    typo.choose(at: typo.highlightedIndex)
    XCTAssertEqual(lastAction, "createTab(https://www.google.com/search?q=recipe,side:false,last:false)")

    // Under Go to ("git" -> github.com), suggestions skip the Go-to domain and sit directly under the Search row.
    let underGoTo = makeModel(suggestions: client)
    underGoTo.suggestionsDebounce = 0
    underGoTo.searchText = "git"
    underGoTo.setAutocompleteSuggestion("github.com")
    await underGoTo.suggestionsArrived()
    let searchIdx = try XCTUnwrap(underGoTo.flatOptions.firstIndex { $0.id == "Search|query" })
    XCTAssertEqual(underGoTo.flatOptions[searchIdx].title, "git")
    XCTAssertEqual(underGoTo.flatOptions[searchIdx + 1].title, "git rebase")
    XCTAssertEqual(underGoTo.flatOptions[searchIdx + 2].title, "git stash")
    XCTAssertFalse(underGoTo.flatOptions.filter(\.isSearchSuggestion).map(\.title).contains("github.com"))

    // Highlighting a prefix suggestion over a keyword ("agents" -> "agents near me") gives Tab to the ghost suffix,
    // while Row 1 keeps keyword Tab.
    let keywordClient = FixedSuggestions(["agents": ["agents near me", "agents list"]])
    let keywordModel = makeModel(suggestions: keywordClient)
    keywordModel.suggestionsDebounce = 0
    keywordModel.searchText = "agents"
    await keywordModel.suggestionsArrived()
    XCTAssertEqual(keywordModel.tabTarget?.mode, .filter(.agents), "exact Search row keeps keyword Tab")
    keywordModel.highlightedIndex = try XCTUnwrap(keywordModel.flatOptions.firstIndex { $0.title == "agents near me" })
    XCTAssertEqual(keywordModel.ghostText.completion, " near me")
    XCTAssertNil(keywordModel.tabTarget, "highlighted prefix suggestion owns Tab")
    XCTAssertFalse(keywordModel.handleTab(), "handleTab yields to ghost completion on highlighted prefix suggestion")
    keywordModel.acceptGhostCompletion()
    XCTAssertEqual(keywordModel.searchText, "agents near me")

    // Disappearing carried-over suggestion snaps back to exact Search (never whatever moved into its slot); arriving
    // late keeps a highlighted non-suggestion row below pinned; editing clears stale non-matching suggestions.
    let controlled = ControlledSuggestions()
    let late = makeModel(suggestions: controlled)
    late.suggestionsDebounce = 0
    late.searchText = "tes"
    await controlled.waitForRequest("tes")
    controlled.deliver("tes", ["tesla", "tesla stock"])
    await late.suggestionsArrived()
    late.searchText = "tesl"
    await controlled.waitForRequest("tesl")
    let stockIdx = try XCTUnwrap(late.flatOptions.firstIndex { $0.title == "tesla stock" })
    late.highlightedIndex = stockIdx
    controlled.deliver("tesl", ["tesla", "tesla model 3"])
    await late.suggestionsArrived()
    XCTAssertEqual(late.selectedOption?.id, "Search|query", "dropped suggestion snaps highlight back to exact Search")
    XCTAssertEqual(late.selectedOption?.title, "tesl")
    late.searchText = "xyz"
    XCTAssertTrue(late.flatOptions.filter(\.isSearchSuggestion).isEmpty, "stale suggestions clear on edit")
    await controlled.waitForRequest("xyz")
    controlled.deliver("xyz", [])
    await late.suggestionsArrived()

    // Late suggestions arriving above a highlighted row below (Pages) keep that row pinned.
    late.searchText = "verge"
    await controlled.waitForRequest("verge")
    let vergeIdx = try XCTUnwrap(late.flatOptions.firstIndex { $0.title == "The Verge" })
    late.highlightedIndex = vergeIdx
    controlled.deliver("verge", ["verge tech", "verge reviews"])
    await late.suggestionsArrived()
    XCTAssertEqual(late.selectedOption?.title, "The Verge", "late suggestions keep lower highlighted row pinned")

    // Closing a mode chip (Ask Dew) with text still in the field does not immediately send that prompt to search suggestions.
    let modeProbe = FakeSuggestions()
    let modeModel = makeModel(suggestions: modeProbe)
    modeModel.suggestionsDebounce = 0
    modeModel.filter = .askDew
    modeModel.searchText = "private page question"
    modeModel.filter = nil
    await modeModel.suggestionsArrived()
    XCTAssertTrue(modeProbe.queries.value.isEmpty, "closing a mode chip waits for the next edit")

    // Switching search engine on snapshot refresh clears stale suggestions from the previous engine.
    let switched = makeModel(suggestions: client)
    switched.suggestionsDebounce = 0
    switched.searchText = "tes"
    await switched.suggestionsArrived()
    XCTAssertEqual(switched.flatOptions.filter(\.isSearchSuggestion).map(\.title), ["test", "tesla"])
    env.settings.settings.preferredSearchEngine = .duckDuckGo
    switched.refreshSnapshot()
    XCTAssertTrue(switched.flatOptions.filter(\.isSearchSuggestion).isEmpty, "engine change clears previous engine suggestions")
  }

  func testGhostCompletionFromHighlightedURLAndTitle() {
    let model = makeModel()
    model.searchText = "hacker"
    // (The page's row, not the Hacker News app's: that one has no address.)
    let index = model.flatOptions.firstIndex { $0.title == "Hacker News" && $0.url != nil }!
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

  /// A typed address goes first, alone (no Ask Dew for a web page), then Search; a command named by what's typed comes
  /// after the top rows, its group first ("new page" → New page), never above Search.
  func testTypedAddressGoesFirstAndACommandNamedSoUnderTheTopRows() {
    let model = makeModel()
    model.searchText = "example.com"
    XCTAssertEqual(top(model), ["go"])
    XCTAssertEqual(model.flatOptions.first?.url?.absoluteString, "https://example.com")
    XCTAssertTrue(isSearch(model.flatOptions[1]), "Search under the top rows")
    XCTAssertFalse(model.flatOptions.contains { $0.action == .askDew || $0.action == .askHelp }, "no Dew Agent for a web page")
    // A word naming a setting has Dew Agent's Help under Settings, unless it completes to a site: then it's a web page.
    model.searchText = "youtube"
    XCTAssertFalse(rows(model, "Settings").isEmpty, "\(titles(model))")
    XCTAssertEqual(rows(model, "Help").first?.action, .askHelp)
    model.setAutocompleteSuggestion("youtube.com")
    XCTAssertEqual(top(model), ["go", "jump"])
    XCTAssertFalse(rows(model, "Settings").isEmpty, "the setting still listed")
    XCTAssertTrue(rows(model, "Help").isEmpty, "no Dew Agent's Help for a web page")
    // Ask Dew's keyword: its mode, unless the word completes to a site (ask.com, visited): then no Ask Dew row,
    // and Tab doesn't open it.
    context.history.append(HistoryEntry(url: URL(string: "https://ask.com/")!, lastVisitTitle: "Ask", visitScore: 400))
    let ask = makeModel()
    ask.searchText = "ask"
    XCTAssertTrue(ask.flatOptions.contains { $0.id == "Mode|ask" }, "Ask Dew's mode by its keyword")
    XCTAssertEqual(ask.tabTarget?.mode, .filter(.askDew))
    ask.setAutocompleteSuggestion("ask.com")
    XCTAssertEqual(top(ask).first, "go")
    XCTAssertFalse(ask.flatOptions.contains { $0.id == "Mode|ask" }, "nor its mode when ask.com completes")
    XCTAssertNotEqual(ask.tabTarget?.mode, .filter(.askDew), "Tab completes the site")
    _ = ask.handleTab()
    XCTAssertNil(ask.filterValue, "Tab didn't open Ask Dew")
    model.setAutocompleteSuggestion(nil)
    model.searchText = "new page"
    XCTAssertEqual(top(model), ["search", "dewAgent"])
    XCTAssertEqual(titles(model).first { !$0.isEmpty }, "Commands", "the command named so: its group first")
    XCTAssertEqual(rows(model, "Commands").first?.action, .command(.newPage))
    XCTAssertLessThanOrEqual(rows(model, "Commands").count, 4)
    XCTAssertEqual(rows(model, "Settings").first?.title, "Open new pages at", "matching setting stays listed under the exact command")
    model.searchText = "new page bottom"
    XCTAssertEqual(rows(model, "Settings").first?.action, .setting(key: "new-page-position", value: "bottom", verb: "Switch to Bottom"))
    model.searchText = "switching workspaces new"
    XCTAssertEqual(rows(model, "Settings").first?.action,
                   .setting(key: "workspace-switch-landing", value: "new-page", verb: "Switch to New page"))
    model.searchText = "when closing a page"
    XCTAssertEqual(rows(model, "Settings").first?.title, "When closing a page")
  }

  func testNoShowAllCommandsRow() {
    let model = makeModel()
    for text in ["search all", "dew", "zzzz"] {
      model.searchText = text
      XCTAssertFalse(model.flatOptions.contains { $0.title == "Search all Dew Commands" }, text)
    }
    XCTAssertEqual(top(model), ["search", "dewAgent"], "nothing matches zzzz: Search and Ask Dew alone")
    XCTAssertEqual(model.flatOptions.count, 2)
  }

  func testAWorkspaceTypedByNameComesUnderTheTopRows() {
    let model = makeModel()
    model.searchText = "pers"
    XCTAssertEqual(top(model), ["search", "dewAgent"])
    XCTAssertEqual(titles(model).first { !$0.isEmpty }, "Workspaces", "the workspace typed by name: its group first")
    XCTAssertEqual(rows(model, "Workspaces").first?.title, "Personal")
  }

  /// "/ " lists only commands; ⌫ on the empty field goes back.
  func testSlashSpaceListsCommands() {
    let model = makeModel()
    model.searchText = "/ "
    XCTAssertEqual(model.filter, .command)
    XCTAssertEqual(model.searchText, "")
    model.searchText = "reload"
    XCTAssertTrue(model.flatOptions.contains { $0.action == .command(.reloadPage) })
    model.searchText = ""
    model.stepBack()
    XCTAssertNil(model.filter)
  }

  /// Tab on the empty bar lists every command; with text typed it moves the highlight or accepts the gray text.
  func testTabOnTheEmptyBarListsCommands() {
    let model = makeModel()
    XCTAssertEqual(model.modeEntryCount, 0)
    XCTAssertTrue(model.handleTab())
    XCTAssertEqual(model.filter, .command)
    XCTAssertEqual(model.modeEntryCount, 1, "the bar bounces on Tab into every command")
    model.highlightedIndex = 3
    model.stepBack()
    XCTAssertNil(model.filter, "⌫ on the empty field goes back")
    // …to the empty bar's first row (the page you were last on), not the row the commands' highlight was on: Enter there
    // ran a workspace or a command.
    XCTAssertEqual(model.highlightedIndex, 0)

    // With text typed, Tab goes where the highlighted row goes, and only there: GitHub's row to its places.
    let typing = makeModel()
    typing.searchText = "git"
    let github = try! XCTUnwrap(typing.flatOptions.firstIndex { typing.tabMode(for: $0) == .filter(.app(id: "github", name: "GitHub")) })
    for index in typing.flatOptions.indices where typing.tabMode(for: typing.flatOptions[index]) == nil {
      typing.highlightedIndex = index
      XCTAssertNil(typing.tabTargetIndex, "\(typing.flatOptions[index].title): no tab key, Tab completes or moves on")
    }
    typing.highlightedIndex = github
    XCTAssertEqual(typing.tabTargetIndex, github)
    XCTAssertTrue(typing.handleTab())
    XCTAssertEqual(typing.filter, .app(id: "github", name: "GitHub"))
    XCTAssertEqual(typing.modeEntryCount, 1, "and on Tab into an app's places")
    // Nothing to go to: Tab moves the highlight or accepts the gray text, as before.
    let plain = makeModel()
    plain.searchText = "zzqx"
    XCTAssertNil(plain.tabTargetIndex)
    XCTAssertFalse(plain.handleTab())
    XCTAssertEqual(plain.modeEntryCount, 0, "a Tab that moves the highlight doesn't bounce")
  }

  /// Whatever's typed, Search first and Ask Dew right under it: a question, an instruction, a
  /// search, a word. One Ask Dew row, the bar's own, and ⏎ on Search never asks Dew.
  func testSearchFirstAndAskDewSecondWhateverIsTyped() {
    let model = makeModel()
    for typed in ["what does this page say about pricing", "summarize this page", "weather tomorrow", "best running shoes",
                  "is this open on sundays?", "how do i pin a tab", "zzqx"] {
      model.searchText = typed
      XCTAssertEqual(top(model), ["search", "dewAgent"], typed)
      XCTAssertEqual(model.flatOptions.filter { option in
        switch option.action { case .ask, .askDew: return true; default: return false }
      }.count, 1, typed)
      XCTAssertEqual(model.highlightedIndex, 0, typed)
      XCTAssertEqual(model.verb(for: model.selectedOption), "Search", typed)
    }
    model.choose(at: 0)
    XCTAssertEqual(lastAction, "createTab(https://www.google.com/search?q=zzqx,side:false,last:false)", "⏎ searches")
  }

  /// Agents driving Dew lead the empty bar (the one asking first); typed by name, the agent leads, and Enter shows its
  /// page.
  func testAgentsOnTheEmptyBarAndByName() {
    let page = context.tabs[0].id
    env.lazySearchAgents = {
      [LazySearchAgent(id: "a", name: "Claude Code", status: "asks: Which card?", tabID: page, isAsking: true),
       LazySearchAgent(id: "b", name: "Codex", status: "working", tabID: page, isAsking: false)]
    }
    let model = makeModel()
    XCTAssertEqual(titles(model).first, "Agents")
    XCTAssertEqual(rows(model, "Agents").map(\.title), ["Claude Code", "Codex"])
    XCTAssertEqual(model.verb(for: rows(model, "Agents").first), "Answer")
    XCTAssertFalse(titles(model).contains("Workspaces"), "with agents listed the empty bar stays short")
    model.searchText = "cla"
    XCTAssertEqual(top(model), ["search", "dewAgent"])
    XCTAssertEqual(titles(model).first { !$0.isEmpty }, "Agents", "the agent named: its group first")
    XCTAssertEqual(rows(model, "Agents").first?.title, "Claude Code")
    XCTAssertEqual(rows(model, "Agents").first?.action, .tab(id: page, pendingDeletion: false))
    model.searchText = "agents"
    XCTAssertEqual(top(model), ["search", "dewAgent"])
    XCTAssertTrue(model.flatOptions.contains { $0.action == .enterMode(.filter(.agents)) }, "\"agents\" offers Agents mode")
    XCTAssertTrue(model.flatOptions.contains { $0.title == "Claude Code" }, "and lists the agents at work under it")
    XCTAssertTrue(model.flatOptions.contains { $0.title == "Codex" })
  }

  /// The order: the site first (Go to), its page already open elsewhere second (Jump), and no Ask
  /// Dew Agent for a web page. Typed words with no site completing are a search: Ask Dew second, the open page with the
  /// pages.
  func testGoToThenTheOpenPageToJumpToThenAskDew() throws {
    let youtube = context.tabs[3].id
    let model = makeModel()
    model.searchText = "you"
    model.setAutocompleteSuggestion("youtube.com")
    XCTAssertEqual(top(model), ["go", "jump"])
    XCTAssertEqual(model.flatOptions.first?.title, "youtube.com")
    XCTAssertTrue(isJump(model.flatOptions[1], to: youtube), "YouTube's open page second: \(model.flatOptions[1])")
    XCTAssertEqual(model.verb(for: model.flatOptions[1]), "Jump")
    XCTAssertEqual(model.flatOptions[1].subtitle, "– already open in Personal")
    XCTAssertEqual(model.flatOptions.filter { if case .historyItem(_, youtube?, _) = $0.action { return true }; return false }.count, 1,
                   "listed once, on top")
    XCTAssertEqual(model.verb(for: model.selectedOption), "Go", "⏎ goes to the site")
    model.choose(at: 1)
    XCTAssertEqual(lastAction, "goToTab(\(youtube))", "the second row jumps to it")

    // No site completing: a search, then Ask Dew; the open page comes with the pages.
    let linear = context.tabs[1].id
    let search = makeModel()
    search.searchText = "linear issues"
    XCTAssertEqual(top(search), ["search", "dewAgent"])
    XCTAssertTrue(rows(search, "Pages").contains { if case .historyItem(_, linear?, _) = $0.action { return true }; return false })
  }

  /// An open page's title typed whole leads the top rows, so ⏎ goes to it: the engine's completion on the Search row
  /// under it ("page two publishing") never takes ⏎ (the tour's "type “page two”", 0.0.154). A title only starting so
  /// stays with the pages.
  func testAnOpenPagesTitleTypedWholeLeadsAboveSearch() {
    let page = TabSummary(workspaceID: context.workspaces[0].id, title: "Page two", url: URL(string: "https://dew.example/two"),
                          lastAccessed: Date(timeIntervalSinceNow: -60))
    context.tabs.append(page)
    let model = makeModel()
    model.searchText = "page two"
    model.setAutocompleteSuggestion("page two publishing")
    XCTAssertEqual(top(model), ["jump", "search", "dewAgent"])
    XCTAssertTrue(isJump(model.selectedOption, to: page.id), "\(String(describing: model.selectedOption))")
    XCTAssertEqual(model.ghostText.completion, "", "no gray completion after what's typed")
    XCTAssertEqual(model.flatOptions.filter { if case .historyItem(_, page.id?, _) = $0.action { return true }; return false }.count, 1)
    model.choose(at: model.highlightedIndex)
    XCTAssertEqual(lastAction, "goToTab(\(page.id))")

    let start = makeModel()
    start.searchText = "page t"
    XCTAssertEqual(top(start), ["search", "dewAgent"])
  }

  /// Which open page a title typed whole names: the title as it reads, in any case, short or not a word; one in front
  /// with that title hides no other; and an address typed is Go to's, whatever a page's title says.
  func testWhichOpenPageATitleTypedWholeNames() {
    let here = context.workspaces[0].id
    func open(_ title: String, _ url: String, ago: TimeInterval = 60) -> TabSummary {
      let tab = TabSummary(workspaceID: here, title: title, url: URL(string: url), lastAccessed: Date(timeIntervalSinceNow: -ago))
      context.tabs.append(tab)
      return tab
    }
    let x = open("X", "https://x.com/home")
    let party = open("🎈🎉", "https://party.example/")
    let street = open("Straße", "https://strasse.example/")
    let front = open("Plans", "https://plans.example/front", ago: 1)
    let plans = open("Plans", "https://plans.example/other", ago: 600)
    _ = open("https://example.com/docs", "https://elsewhere.example/docs")
    context.primaryTabID = front.id
    for (typed, tab) in [("x", x), ("🎈🎉", party), ("STRASSE", street), ("plans", plans)] {
      let model = makeModel()
      model.searchText = typed
      XCTAssertTrue(isJump(model.flatOptions.first, to: tab.id), "\(typed): \(model.flatOptions.prefix(3).map(\.title))")
    }
    let address = makeModel()
    address.searchText = "https://example.com/docs"
    XCTAssertEqual(top(address).first, "go", "an address typed goes to it, not to a page titled so")

    // A site completing in grey stays first letter by letter, as the field completes it: at "google" as at "google.",
    // its own open page titled "Google" is the jump under Go to, not above it.
    let google = open("Google", "https://www.google.com/")
    let typing = makeModel()
    let site = "google.com"
    for end in site.indices {
      let typed = String(site[...end])
      typing.searchText = typed
      typing.setAutocompleteSuggestion(typing.autoCompleteSuggestions.first { $0.hasPrefix(typed) })
      XCTAssertTrue(isGoTo(typing.flatOptions.first), "\(typed): \(typing.flatOptions.prefix(3).map(\.title))")
      if typed.count >= 2 { XCTAssertEqual(typing.flatOptions.first?.url?.host(), site, typed) }
      if typed.hasPrefix("google") { XCTAssertTrue(isJump(typing.flatOptions[1], to: google.id), "\(typed): \(top(typing))") }
    }
  }

  /// A row closed under the highlight: Ask Dew never takes it (⏎ would have sent the text to Dew Agent); the first row
  /// (Search) does. The jump row closed leaves the highlight on a row of the web.
  func testClosingARowNeverLeavesAskDewHighlighted() throws {
    let youtube = context.tabs[3].id
    let model = makeModel()
    model.searchText = "you"
    model.setAutocompleteSuggestion("youtube.com")
    model.highlightedIndex = 1
    XCTAssertTrue(isJump(model.selectedOption, to: youtube))
    XCTAssertTrue(model.closePage(try XCTUnwrap(model.selectedOption)))
    XCTAssertEqual(top(model), ["go"])
    XCTAssertTrue(isSearch(model.selectedOption), "Search under Go to: \(String(describing: model.selectedOption))")

    // Search, Ask Dew and one page: the page closed, the highlight would fall back onto Ask Dew.
    // (Its title not typed whole: a page so named would lead the top rows.)
    let page = TabSummary(workspaceID: context.workspaces[1].id, title: "Zqxwv plans for 2027", url: URL(string: "https://zqxwv.example/plans"),
                          lastAccessed: Date())
    context.tabs.append(page)
    let search = makeModel()
    search.searchText = "zqxwv plans"
    XCTAssertEqual(top(search), ["search", "dewAgent"])
    let index = try XCTUnwrap(search.flatOptions.firstIndex { if case .historyItem(_, page.id?, _) = $0.action { return true }; return false })
    XCTAssertEqual(index, search.flatOptions.count - 1, "the last row: \(search.flatOptions.map(\.title))")
    search.highlightedIndex = index
    XCTAssertTrue(search.closePage(try XCTUnwrap(search.selectedOption)))
    XCTAssertNotEqual(search.selectedOption?.action, .askDew)
    // Ask Dew highlighted on purpose stays so as rows come and go under it.
    search.highlightedIndex = 1
    search.recompute()
    XCTAssertEqual(search.selectedOption?.action, .askDew)
  }

  /// The page to jump to is that site's page open elsewhere: not the page in front, not another site whose title starts
  /// alike, not one closing, not a search's results; a path or a port typed keeps its own pages.
  func testTheJumpRowIsThatSitesPageOpenElsewhere() throws {
    let model = makeModel()
    model.searchText = "git"
    model.setAutocompleteSuggestion("github.com")
    XCTAssertEqual(top(model), ["go"], "GitHub is the page in front: nothing to jump to")

    // Another GitHub page in another workspace: that one.
    let other = TabSummary(workspaceID: context.workspaces[1].id, title: "apple/swift", url: URL(string: "https://github.com/apple/swift"),
                           lastAccessed: Date())
    context.tabs.append(other)
    let open = makeModel()
    open.searchText = "git"
    open.setAutocompleteSuggestion("github.com")
    XCTAssertEqual(top(open), ["go", "jump"])
    XCTAssertTrue(isJump(open.flatOptions[1], to: other.id))
    open.setAutocompleteSuggestion(nil)
    open.searchText = "github.com/torvalds/"
    XCTAssertEqual(top(open), ["go"], "a path typed: that path's pages only")
    open.searchText = "github.com/apple/"
    XCTAssertTrue(isJump(open.flatOptions[1], to: other.id), "this path's page")

    // Search under Go to searches what was typed, highlighted or not ("git", not the completed "github.com").
    open.searchText = "git"
    open.setAutocompleteSuggestion("github.com")
    open.highlightedIndex = try XCTUnwrap(open.flatOptions.firstIndex { if case .search = $0.action { return true }; return false })
    open.recompute(keepingHighlight: true)
    XCTAssertEqual(open.selectedOption?.action, .search(query: "git"))

    // A site whose name only starts alike isn't it ("gitlab.com" has no open page here).
    open.searchText = "gitl"
    open.setAutocompleteSuggestion("gitlab.com")
    XCTAssertFalse(top(open).contains("jump"))

    // A port typed keeps its own server's pages.
    context.tabs.append(TabSummary(workspaceID: context.workspaces[0].id, title: "Dev", url: URL(string: "http://localhost:3000/app"),
                                   lastAccessed: Date()))
    let port = makeModel()
    port.searchText = "localhost:4000"
    XCTAssertFalse(top(port).contains("jump"), "another port")
    port.searchText = "localhost:3000"
    XCTAssertEqual(top(port), ["go", "jump"])

    // A Google search open isn't google.com.
    context.tabs.append(TabSummary(workspaceID: context.workspaces[0].id, title: "cats – Google Search",
                                   url: URL(string: "https://www.google.com/search?q=cats"), lastAccessed: Date()))
    let google = makeModel()
    google.searchText = "google.com"
    XCTAssertFalse(top(google).contains("jump"), "a search's results aren't the site")
  }

  /// A page of an archived workspace would open as a copy here, so it's no open page to jump to or duplicate; a port left out is the
  /// site's usual one; an address open as typed beats a newer page of the site whose path differs only in case.
  func testTheJumpRowSkipsArchivedPagesAndKeepsPortsAndCase() {
    let archived = WorkspaceSummary(title: "Old", icon: "archivebox", archivedAt: Date(), tabCount: 1)
    context.archivedWorkspaces.append(archived)  // as the app has it: not among `workspaces`
    context.tabs.append(TabSummary(workspaceID: archived.id, title: "Docs", url: URL(string: "https://docs.example.com/a"),
                                   lastAccessed: Date()))
    let model = makeModel()
    model.searchText = "docs.example.com"
    XCTAssertEqual(top(model), ["go"], "archived: nothing to jump to")
    // Nor an open page anywhere else: its history row says Go and opens a new page.
    context.history.append(HistoryEntry(url: URL(string: "https://docs.example.com/a")!, lastVisitTitle: "Docs", visitScore: 400))
    let byTitle = makeModel()
    byTitle.searchText = "docs"
    let docs = byTitle.flatOptions.first { $0.title == "Docs" }
    XCTAssertEqual(docs?.action, .historyItem(url: URL(string: "https://docs.example.com/a")!, openTabID: nil, pendingDeletion: false))
    XCTAssertNil(docs?.secondaryAction, "no Duplicate")
    XCTAssertEqual(byTitle.verb(for: docs), "Go")

    context.tabs.append(TabSummary(workspaceID: context.workspaces[0].id, title: "Dev", url: URL(string: "http://localhost:3000/"),
                                   lastAccessed: Date()))
    let local = makeModel()
    local.searchText = "localhost"
    XCTAssertFalse(top(local).contains("jump"), "no port typed: not the server on 3000")

    let exact = TabSummary(workspaceID: context.workspaces[0].id, title: "Admin", url: URL(string: "https://app.example.com/Admin"),
                           lastAccessed: Date(timeIntervalSinceNow: -600))
    let newer = TabSummary(workspaceID: context.workspaces[0].id, title: "admin", url: URL(string: "https://app.example.com/admin"),
                           lastAccessed: Date())
    context.tabs += [exact, newer]
    let cased = makeModel()
    cased.searchText = "app.example.com/Admin"
    XCTAssertTrue(isJump(cased.flatOptions[1], to: exact.id), "the address as typed: \(cased.flatOptions[1].title)")
  }

  /// A private page is the page to jump to only from a bar that opens into private browsing: the incognito workspace's
  /// own bar, not ⌥⌘N's (it opens into an ordinary mini-window).
  func testAPrivatePageIsNoJumpRowForAnOrdinaryBar() {
    context.workspaces[0].isPrivate = true
    for i in 0..<3 { context.tabs[i].isPrivate = true }
    let figma = context.tabs[2].id
    let incognito = makeModel()
    incognito.searchText = "fig"
    incognito.setAutocompleteSuggestion("figma.com")
    XCTAssertEqual(top(incognito), ["go", "jump"], "its own private page, no Dew Agent in incognito")
    XCTAssertTrue(isJump(incognito.flatOptions[1], to: figma))
    let mini = makeModel(LazySearchRequest(opensInMiniWindow: true))
    mini.searchText = "fig"
    mini.setAutocompleteSuggestion("figma.com")
    XCTAssertEqual(top(mini), ["go"], "no private Figma page offered to ⌥⌘N's bar")
  }

  /// A folder on the Mac or a site's path: Go to it, nothing to ask Dew about (no Ask Dew for a
  /// web page). Words typed after it make it a search again, and Dew Agent is asked second.
  func testNoAskDewForAnAddressOrAPathButForWords() {
    let model = makeModel()
    model.searchText = "/Users/me/"
    XCTAssertEqual(top(model), ["go"])
    model.searchText = "example.com/docs/"
    XCTAssertEqual(top(model), ["go"])
    model.searchText = "example.com docs"
    XCTAssertEqual(top(model), ["search", "dewAgent"])
  }

  /// A full address goes alone: no Search for it, no Dew Agent about it; the page open at it is still offered to jump to.
  func testAFullAddressGoesAloneWithItsOpenPage() {
    let model = makeModel()
    model.searchText = "https://linear.app/team/issues"
    XCTAssertEqual(top(model), ["go", "jump"])
    XCTAssertFalse(model.flatOptions.contains { isSearch($0) })
    XCTAssertFalse(model.flatOptions.contains { $0.action == .askDew })
  }

  /// A workspace typed by name comes before an open page whose title starts the same way.
  func testAWorkspaceNamedBeatsAnOpenPageNamedAlike() {
    let research = context.workspaces[2]
    context.tabs.append(TabSummary(workspaceID: context.workspaces[1].id, title: "Research notes", url: URL(string: "https://notes.example/r"),
                                   lastAccessed: Date()))
    let model = makeModel()
    model.searchText = "research"
    XCTAssertEqual(top(model), ["search", "dewAgent"])
    let groups = titles(model).filter { !$0.isEmpty }
    XCTAssertEqual(groups.first, "Workspaces")
    XCTAssertEqual(rows(model, "Workspaces").first?.action, .workspace(research.id))
  }

  /// Modes are found by typing their name and entered with Tab or Enter: Site Search, Agents, Ask Dew, "/" commands.
  func testModeRowsAndTab() {
    let model = makeModel()
    model.searchText = "wikipedia"
    let row = model.flatOptions.first { $0.title == "Search Wikipedia" }
    XCTAssertNotNil(row, "typing a site's name offers its Site Search")
    model.searchText = "youtube"
    XCTAssertTrue(model.flatOptions.contains { $0.action == .enterMode(.filter(.app(id: "youtube", name: "YouTube"))) },
                  "a web app's own row (its places, search and actions) covers its name")
    model.searchText = "yt"
    XCTAssertTrue(model.handleTab())
    XCTAssertEqual(model.siteSearch?.name, "YouTube")
    model.stepBack()
    XCTAssertNil(model.siteSearch)

    model.searchText = "agents"
    XCTAssertTrue(isSearch(model.flatOptions.first), "a keyword typed in full: Search still first")
    XCTAssertTrue(model.handleTab(), "and Tab opens its mode")
    XCTAssertEqual(model.filter, .agents)
    model.stepBack()
    model.searchText = "ask"
    model.choose(at: try! XCTUnwrap(model.flatOptions.firstIndex { $0.action == .enterMode(.filter(.askDew)) }))
    XCTAssertEqual(model.filter, .askDew, "Enter on the mode row opens it too")
    model.stepBack()
    model.searchText = "/"
    XCTAssertTrue(model.handleTab())
    XCTAssertEqual(model.filter, .command)
  }

  /// "air" matches Airtable: Dew's own modes are named from 4 letters, an app from 3; one row alone shows the tab
  /// key and Tab opens it, so Tab never stands for both Dew Agent and a site.
  func testOneTabTargetAndAirFindsAirtable() {
    context.tabs.append(TabSummary(workspaceID: context.workspaces[0].id, title: "Roadmap - Airtable",
                                   url: URL(string: "https://airtable.com/appX/tblY"), lastAccessed: Date()))
    let model = makeModel()
    model.searchText = "air"
    XCTAssertFalse(model.flatOptions.contains { $0.action == .enterMode(.filter(.askDew)) }, "not Ask Dew yet")
    let airtable = try! XCTUnwrap(model.flatOptions.firstIndex { $0.action == .enterMode(.filter(.app(id: "airtable", name: "Airtable"))) })
    // Search is first: the Airtable row, highlighted, takes Tab.
    model.highlightedIndex = airtable
    XCTAssertEqual(model.tabTargetIndex, airtable)
    XCTAssertTrue(model.handleTab())
    XCTAssertEqual(model.filter, .app(id: "airtable", name: "Airtable"))
    model.stepBack()
    model.searchText = "dew a"
    XCTAssertTrue(model.flatOptions.contains { $0.action == .enterMode(.filter(.askDew)) }, "4 letters of its name name Dew Agent")
    // On the empty bar Tab is Commands, whatever row is highlighted.
    model.searchText = ""
    XCTAssertEqual(model.tabTargetIndex.map { model.flatOptions[$0].title }, "Commands")
  }

  /// A site searched on (in history) has a Site Search from its row; a site with no search of its own has none: your
  /// engine limited to the site isn't its search.
  func testOnlySitesWithTheirOwnSearchHaveASiteSearch() {
    context.history.append(HistoryEntry(url: URL(string: "https://forum.example.com/search?query=pricing&tab=posts")!,
                                        lastVisitTitle: "Search | Founders Forum", visitScore: 300))
    context.history.append(HistoryEntry(url: URL(string: "https://forum.example.com/posts/123")!,
                                        lastVisitTitle: "Demo Day RSVP | Founders Forum", visitScore: 500))
    context.history.append(HistoryEntry(url: URL(string: "https://blog.example.org/a-post")!, lastVisitTitle: "A post", visitScore: 400))
    // Another site calling itself Founders Forum: still one "Search Founders Forum" row.
    context.history.append(HistoryEntry(url: URL(string: "https://investors.example.com/search?q=a")!, lastVisitTitle: "Search | Founders Forum", visitScore: 50))
    context.history.append(HistoryEntry(url: URL(string: "https://investors.example.com/x")!, lastVisitTitle: "X | Founders Forum", visitScore: 50))
    let model = makeModel()
    model.searchText = "foundersforum"
    XCTAssertEqual(model.flatOptions.filter { $0.title == "Search Founders Forum" }.count, 1, "a site searched on is offered by name, once")
    // ("foundersforum" is that site's keyword: its own row takes the tab key. A page of it, found by its title:)
    XCTAssertEqual(model.tabTarget.map { model.flatOptions[$0.index].title }, "Search Founders Forum")
    model.searchText = "demo day"
    let page = try! XCTUnwrap(model.flatOptions.first { $0.url?.host() == "forum.example.com" && $0.style != .command })
    XCTAssertEqual(model.siteSearch(forPage: page)?.engine.searchURLTemplate,
                   "https://forum.example.com/search?query=[searchTerms]&tab=posts", "its own search, learned from history")
    model.highlightedIndex = model.flatOptions.firstIndex(of: page)!
    XCTAssertEqual(model.tabTargetIndex, model.highlightedIndex)
    XCTAssertTrue(model.handleTab())
    XCTAssertEqual(model.siteSearch?.name, "Founders Forum")
    model.stepBack()
    model.searchText = "a post"
    let other = try! XCTUnwrap(model.flatOptions.first { $0.url?.host() == "blog.example.org" })
    XCTAssertNil(model.siteSearch(forPage: other), "no search of its own: no Site Search (not Google on that site)")
    model.highlightedIndex = model.flatOptions.firstIndex(of: other)!
    XCTAssertNil(model.tabTargetIndex, "no tab key on it")
    XCTAssertFalse(model.handleTab(), "Tab completes or moves on instead")
    XCTAssertNil(model.siteSearch)
    XCTAssertEqual(SiteSearch.learned(from: context.history).map(\.keyword), ["foundersforum", "investorsexample"])
    XCTAssertNil(SiteSearch.searchTemplate(in: URL(string: "https://www.google.com/search?q=x")!), "a search engine isn't a site")
    XCTAssertNil(SiteSearch.searchTemplate(in: URL(string: "https://example.com/item?s=5")!), "a weak key off a search page")
    XCTAssertEqual(SiteSearch.searchTemplate(in: URL(string: "https://example.org:8443/find?s=old%20news&action=search&page=3&utm_source=x")!),
                   "https://example.org:8443/find?s=[searchTerms]&action=search", "port and settings kept, the visit's own left out")
    // Two sites of one name: one keyword each.
    let docs = SiteSearch.learned(from: [
      HistoryEntry(url: URL(string: "https://docs.alpha.com/search?q=a")!, lastVisitTitle: "A", visitScore: 500),
      HistoryEntry(url: URL(string: "https://docs.beta.com/search?q=b")!, lastVisitTitle: "B", visitScore: 100),
    ])
    XCTAssertEqual(docs.map(\.keyword), ["docs", "docsbeta"])
    // The second Founders Forum has no row of its own: its keyword's tab key shows on the highlighted row, and says so.
    let second = makeModel()
    second.searchText = "investorsexample"
    let target = try! XCTUnwrap(second.tabTarget)
    XCTAssertEqual(target.index, second.highlightedIndex)
    guard case .site(let site) = target.mode else { return XCTFail("a keyword's Site Search: \(target.mode)") }
    XCTAssertEqual(site.keyword, "investorsexample")
    XCTAssertTrue(second.handleTab())
    XCTAssertEqual(second.siteSearch?.keyword, "investorsexample")
    // Whatever is highlighted, the key shows on a row that draws it (not a passage of a page you read).
    let probe = makeModel()
    probe.searchText = "investorsexample"
    for index in probe.flatOptions.indices {
      let model = makeModel()
      model.searchText = "investorsexample"
      model.highlightedIndex = index
      let row = try! XCTUnwrap(model.tabTarget.flatMap { model.flatOptions[safe: $0.index] })
      XCTAssertTrue(row.style != .passage && row.style != .history, "highlighted \(index): the key on \(row.title)")
    }
  }

  /// "sop" with sophie.com highlighted: Tab fills in sophie.com (the gray completion), as it always did; a row further
  /// down with a Site Search never takes Tab, so Tab still completes everywhere.
  func testTabCompletesAWebsiteWithNoSearchOfItsOwn() {
    context.history.append(HistoryEntry(url: URL(string: "https://sophie.com/")!, lastVisitTitle: "Sophie", visitScore: 900, lastVisit: Date()))
    context.history.append(HistoryEntry(url: URL(string: "https://soprano-shop.com/search?q=arias")!, lastVisitTitle: "arias | Soprano Shop",
                                        visitScore: 200))
    context.history.append(HistoryEntry(url: URL(string: "https://soprano-shop.com/sheet/12")!, lastVisitTitle: "Sheet music | Soprano Shop",
                                        visitScore: 200))
    let model = makeModel()
    model.searchText = "sop"
    let sophie = try! XCTUnwrap(model.flatOptions.firstIndex { $0.url?.host() == "sophie.com" })
    let shop = try! XCTUnwrap(model.flatOptions.firstIndex { $0.url?.host() == "soprano-shop.com" && $0.style != .command })
    XCTAssertNotNil(model.siteSearch(forPage: model.flatOptions[shop]), "the other site has a search of its own")
    model.highlightedIndex = sophie
    XCTAssertNil(model.tabTargetIndex, "no tab key anywhere: the highlighted row has no search, and Tab acts on it alone")
    XCTAssertFalse(model.handleTab(), "the field takes Tab: it accepts the gray completion")
    XCTAssertNil(model.siteSearch)
    XCTAssertEqual(model.ghostText.completion, "hie.com/")
    model.acceptGhostCompletion()
    XCTAssertEqual(model.searchText, "sophie.com/")
    // The shop's row highlighted: Tab searches that shop.
    model.searchText = "sop"
    model.highlightedIndex = try! XCTUnwrap(model.flatOptions.firstIndex { $0.url?.host() == "soprano-shop.com" && $0.style != .command })
    XCTAssertEqual(model.tabTargetIndex, model.highlightedIndex)
    XCTAssertTrue(model.handleTab())
    XCTAssertEqual(model.siteSearch?.name, "Soprano Shop")
  }

  /// Past the host, Tab completes the page's own address: its capitals kept (a path or query in another case is another
  /// page), a folder at a time, and no "/" after a file name or inside a query.
  func testTabCompletesAPathInItsOwnCaseWithNoSlashAfterAFileOrQuery() throws {
    for (address, title) in [("https://notes.quietsite.net/Guide/Intro.html", "Intro"), ("https://files.quietsite.net/Intro.html", "File"),
                             ("https://plain.quietsite.net?x=1", "Plain"), ("https://hash.quietsite.net#Top", "Hash"),
                             ("https://maps.quietsite.net/view?id=AbC", "Map view")] {
      context.history.append(HistoryEntry(url: URL(string: address)!, lastVisitTitle: title, visitScore: 900, lastVisit: Date()))
    }
    let model = makeModel()
    func tab(_ host: String) throws {
      model.highlightedIndex = try XCTUnwrap(model.flatOptions.firstIndex {
        if case .historyItem(let url, _, _) = $0.action { return url.host() == host }
        return false
      }, "the page's row is listed for \(model.searchText)")
      XCTAssertNil(model.tabTargetIndex, "no Site Search here: Tab completes")
      XCTAssertFalse(model.handleTab())
      model.acceptGhostCompletion()
    }
    model.searchText = "notes.quietsite.net/"
    model.highlightedIndex = try XCTUnwrap(model.flatOptions.firstIndex { $0.title == "Intro" })
    XCTAssertEqual(model.ghostText.completion, "Guide/Intro.html", "the gray path in the address's own case")
    try tab("notes.quietsite.net")
    XCTAssertEqual(model.searchText, "notes.quietsite.net/Guide/", "a folder at a time, its case kept")
    model.searchText = "files.quietsite.net/"
    try tab("files.quietsite.net")
    XCTAssertEqual(model.searchText, "files.quietsite.net/Intro.html", "a file: no / after it")
    // A query or fragment with no path: no "/" inside it either.
    model.searchText = "plain.quiet"
    try tab("plain.quietsite.net")
    XCTAssertEqual(model.searchText, "plain.quietsite.net?x=1")
    model.searchText = "hash.quiet"
    try tab("hash.quietsite.net")
    XCTAssertEqual(model.searchText, "hash.quietsite.net#Top")
    model.searchText = "Maps.Quiet"
    try tab("maps.quietsite.net")
    XCTAssertEqual(model.searchText, "Maps.Quietsite.net/", "what was typed keeps its case; a host gets its /")
    try tab("maps.quietsite.net")
    XCTAssertEqual(model.searchText, "Maps.Quietsite.net/view?id=AbC", "the query as it is, no / inside it")
  }

  /// A site's path typed, or filled in by Tab a folder at a time ("…/Guide/"), keeps that site's pages whose address
  /// starts with it, ignoring case: path words aren't in a page's title or site, so the page's own row dropped out.
  /// They come under Go to and Search and under every page matched by its title or site, however much they're used.
  func testATypedPathKeepsTheSitesPagesUnderSearchAndTitleMatches() throws {
    for (address, title, score) in [("https://notes.quietsite.net/Guide/Intro.html", "Intro", 900.0),
                                    ("https://notes.quietsite.net/Blog/Hello", "Hello", 900),
                                    ("https://elsewhere.example.org/", "Guide to notes quietsite net", 1),
                                    ("http://localhost:3000/admin/users", "Users", 100)] {
      context.history.append(HistoryEntry(url: URL(string: address)!, lastVisitTitle: title, visitScore: score, lastVisit: Date()))
    }
    // An open page in another workspace: it leads in the top rows at its site, and moves into Pages once the path is in.
    context.tabs.append(TabSummary(workspaceID: context.workspaces[1].id, title: "Getting started",
                                   url: URL(string: "https://field.quietsite.net/Guide/Intro.html"), lastAccessed: Date()))
    let model = makeModel()
    for typed in ["notes.quietsite.net/Guide/", "notes.quietsite.net/guide/", "www.notes.quietsite.net/Guide"] {
      model.searchText = typed
      let titles = model.flatOptions.map(\.title)
      let intro = try XCTUnwrap(titles.firstIndex(of: "Intro"), "the page's row stays for \(typed): \(titles)")
      XCTAssertFalse(titles.contains("Hello"), "a page of the site elsewhere on it isn't listed: \(typed)")
      XCTAssertTrue(isGoTo(model.flatOptions.first), "Go to still leads: \(typed)")
      XCTAssertLessThan(try XCTUnwrap(model.flatOptions.firstIndex { isSearch($0) }), intro, "Search above it: \(typed)")
      XCTAssertLessThan(try XCTUnwrap(titles.firstIndex(of: "Guide to notes quietsite net")), intro,
                        "a title match above it, though used far less: \(typed)")
    }
    // A local server: its port is part of the address, not of the host's words.
    model.searchText = "localhost:3000/admin/"
    XCTAssertTrue(model.flatOptions.contains { $0.title == "Users" }, "listed with its port typed")
    model.searchText = "localhost:4000/admin/"
    XCTAssertFalse(model.flatOptions.contains { $0.title == "Users" }, "not under another port")
    // The page highlighted once: Tab a folder at a time, then the file (no "/" after it). The page stays listed and
    // highlighted after each Tab, its next gray piece showing, with no arrow keys in between.
    model.searchText = "notes.quietsite.net/"
    model.highlightedIndex = try XCTUnwrap(model.flatOptions.firstIndex { $0.title == "Intro" })
    for (filled, gray) in [("notes.quietsite.net/Guide/", "Intro.html"), ("notes.quietsite.net/Guide/Intro.html", "")] {
      XCTAssertFalse(model.handleTab())
      model.acceptGhostCompletion()
      XCTAssertEqual(model.searchText, filled)
      XCTAssertEqual(model.selectedOption?.title, "Intro", "the page stays highlighted after Tab fills in \(filled)")
      XCTAssertEqual(model.ghostText.completion, gray)
    }
    // Typing (or deleting) puts the highlight back on the first row, Go to.
    model.searchText = "notes.quietsite.net/Guide/Intro.htm"
    XCTAssertEqual(model.highlightedIndex, 0)
    XCTAssertTrue(isGoTo(model.selectedOption))
    // The open page leading at its site keeps the highlight too, though it's listed under another group after the Tab.
    model.searchText = "field.quietsite.net/"
    model.highlightedIndex = try XCTUnwrap(model.flatOptions.firstIndex { $0.title == "Getting started" })
    XCTAssertFalse(try XCTUnwrap(model.selectedOption).id.hasPrefix("Pages|"), "it leads at the site")
    XCTAssertFalse(model.handleTab())
    model.acceptGhostCompletion()
    XCTAssertEqual(model.searchText, "field.quietsite.net/Guide/")
    XCTAssertEqual(model.selectedOption?.title, "Getting started", "still highlighted after the Tab")
  }

  /// Highlighting a search suggestion row shows its gray suffix, and Tab fills it into the field to keep typing
  /// (without appending a trailing "/" even when the query looks like a domain).
  func testTabFillsInASearchSuggestion() async throws {
    context.history.append(HistoryEntry(url: URL(string: "https://bestpizza.example.com/menu")!, lastVisitTitle: "best pizza menu",
                                        visitScore: 50, lastVisit: Date()))
    context.history.append(HistoryEntry(url: URL(string: "https://bestpizza.example.com/search?q=margherita")!,
                                        lastVisitTitle: "margherita | Best Pizza", visitScore: 50))
    let client = FixedSuggestions([
      "best pizz": ["best pizza near me", "best pizza nyc"],
      "nod": ["node.js", "nodejs"],
    ])
    let model = makeModel(suggestions: client)
    model.suggestionsDebounce = 0
    model.searchText = "best pizz"
    await model.suggestionsArrived()
    XCTAssertEqual(searchRow(model)?.title, "best pizz")
    model.highlightedIndex = try XCTUnwrap(model.flatOptions.firstIndex { $0.isSearchSuggestion && $0.title == "best pizza near me" })
    XCTAssertNil(model.tabTargetIndex)
    XCTAssertFalse(model.handleTab(), "the field takes Tab")
    XCTAssertNil(model.siteSearch)
    XCTAssertEqual(model.ghostText.completion, "a near me")
    model.acceptGhostCompletion()
    XCTAssertEqual(model.searchText, "best pizza near me")

    model.searchText = "nod"
    await model.suggestionsArrived()
    model.highlightedIndex = try XCTUnwrap(model.flatOptions.firstIndex { $0.isSearchSuggestion && $0.title == "node.js" })
    XCTAssertEqual(model.ghostText.completion, "e.js")
    model.acceptGhostCompletion()
    XCTAssertEqual(model.searchText, "node.js", "search suggestion does not append a trailing slash")
  }

  /// A keyword typed in full opens its mode whatever row is highlighted ("yt" → Search YouTube).
  func testAKeywordOpensItsModeFromAnyRow() {
    let probe = makeModel()
    probe.searchText = "yt"
    for index in probe.flatOptions.indices {
      let model = makeModel()
      model.searchText = "yt"
      model.highlightedIndex = index
      XCTAssertTrue(model.handleTab())
      XCTAssertEqual(model.siteSearch?.name, "YouTube", "highlighted: \(model.flatOptions[safe: index]?.title ?? "")")
    }
  }

  /// The highlighted page's ✕: an open page closes; Duplicate ⌘⏎ clicked duplicates.
  func testRowCloseAndDuplicateByClick() {
    let model = makeModel()
    model.searchText = "verge"
    let verge = try! XCTUnwrap(model.flatOptions.first { $0.title == "The Verge" })
    let id = context.tabs[4].id
    XCTAssertTrue(verge.isClosablePage)
    model.chooseSecondary(verge)
    XCTAssertEqual(lastAction, "duplicateTabHere(\(id),side:false)")
    XCTAssertTrue(model.closePage(verge))
    XCTAssertTrue(context.log.contains("closeTab(\(id))"))
    XCTAssertEqual(context.stackFlags, [false], "the first page closed from the list starts its own Undo step")
  }

  /// Pages closed from the list one after the other are one Undo; something undoable done in between starts a new one.
  func testPagesClosedFromTheListStackOnlyOntoEachOther() throws {
    let model = makeModel()
    func row(_ text: String, _ title: String) throws -> LazySearchOption {
      model.searchText = text
      return try XCTUnwrap(model.flatOptions.first { $0.title == title && $0.isClosablePage }, title)
    }
    XCTAssertTrue(model.closePage(try row("verge", "The Verge")))
    XCTAssertTrue(model.closePage(try row("figma", "Figma")))
    XCTAssertEqual(context.stackFlags, [false, true])
    // Something else undoable in between (a move, here to where it is).
    context.moveTab(context.tabs[0].id, toWorkspace: try XCTUnwrap(context.tabs[0].workspaceID), stackUndo: false)
    XCTAssertTrue(model.closePage(try row("linear", "Linear – Issues")))
    XCTAssertEqual(context.stackFlags, [false, true, false, false], "after the move, a new step")
    // The close taken back (the toast's Undo): the next one doesn't stack onto what's under it.
    context.undo()
    XCTAssertTrue(model.closePage(try row("arxiv", "arXiv – Attention Is All You Need")))
    XCTAssertEqual(context.stackFlags.last, false, "after an Undo, a new step")
  }

  /// Ask Dew mode: Enter asks about the page; empty, what Dew Agent does with it.
  func testAskDewMode() {
    let model = makeModel()
    model.enterMode(.filter(.askDew))
    XCTAssertEqual(model.placeholder, "Ask about this page")
    XCTAssertTrue(model.flatOptions.contains { $0.title == "Reword or translate this page" })
    model.searchText = "is it any good"
    XCTAssertEqual(model.flatOptions.map(\.action), [.ask(query: "is it any good")])
    model.choose(at: 0)
    XCTAssertTrue(context.log.contains { $0.hasPrefix("askDewFromSearch(is it any good,") }, "main's hand-off: \(context.log.suffix(3))")
  }

  /// Agents mode lists every agent seen lately, idle and stopped too; ⌘⏎ stops one. A row's logo is the one its agent
  /// has by who it is, never one its name suggests.
  func testAgentsMode() {
    final class Box { var calls: [(String, Bool)] = [] }
    let stopped = Box()
    env.lazySearchAgents = {
      [LazySearchAgent(id: "a", name: "Claude Code", status: "working on GitHub", tabID: self.context.tabs[0].id, isAsking: false,
                       logo: "agent-claude"),
       LazySearchAgent(id: "b", name: "Hermes Agent", status: "active 5 minutes ago", tabID: nil, isAsking: false, isWorking: false,
                       logo: "agent-hermes"),
       LazySearchAgent(id: "c", name: "fix cursor drift · Gemini CLI", status: "active 6 minutes ago", tabID: nil, isAsking: false,
                       isWorking: false)]
    }
    env.lazySearchStopAgent = { id, stop in stopped.calls.append((id, stop)) }
    let empty = makeModel()
    XCTAssertEqual(rows(empty, "Agents").map(\.title), ["Claude Code"], "the empty bar lists only agents at work or asking")
    XCTAssertEqual(rows(empty, "Agents").first?.icon, .asset("agent-claude"), "an agent shows its own logo")
    let model = makeModel()
    model.enterMode(.filter(.agents))
    XCTAssertEqual(model.flatOptions.map(\.title), ["Claude Code", "Hermes Agent", "fix cursor drift · Gemini CLI"])
    XCTAssertEqual(model.flatOptions[1].icon, .asset("agent-hermes"))
    XCTAssertEqual(model.flatOptions[2].icon, .symbol("cursorarrow.rays"), "a name that says cursor borrows nothing")
    XCTAssertEqual(model.verb(for: model.flatOptions[1]), "Access")
    XCTAssertEqual(model.flatOptions[0].secondaryAction, .stopAgent)
    model.perform(model.flatOptions[0], secondaryAction: .stopAgent)
    XCTAssertEqual(stopped.calls.map(\.0), ["a"])
    XCTAssertEqual(stopped.calls.map(\.1), [true])
  }

  /// Both Ask Dew names find the mode. An agent on a private page keeps the page and its question private.
  func testModeNameWithASpaceAndPrivateAgentPages() {
    let model = makeModel()
    for query in ["ask dew", "ask dew"] {
      model.searchText = query
      XCTAssertTrue(model.flatOptions.contains { $0.action == .enterMode(.filter(.askDew)) }, query)
    }
    let hiddenPage = UUID()
    env.lazySearchAgents = { [LazySearchAgent(id: "p", name: "Codex", status: "asks: the card ending 4242?", tabID: hiddenPage, isAsking: true)] }
    let bar = makeModel()
    let row = rows(bar, "Agents").first
    XCTAssertEqual(row?.subtitle, "– asks you something on a private page")
    XCTAssertNotEqual(row?.action, .tab(id: hiddenPage, pendingDeletion: false))
  }

  /// An agent's row: Tab opens its scope, where what's typed answers its question.
  func testAgentScopeRepliesToItsQuestion() {
    final class Box { var calls: [(String, Bool, String?)] = [] }
    let answered = Box()
    var asking = LazySearchAgent(id: "a", name: "Claude Code", status: "asks: Which card?", tabID: context.tabs[0].id, isAsking: true)
    asking.allowsReply = true
    env.lazySearchAgents = { [asking] }
    env.lazySearchAnswerAgent = { id, done, reply in answered.calls.append((id, done, reply)) }
    let model = makeModel()
    // Highlighted elsewhere, Tab on the empty bar is Commands even with the agent listed above it.
    model.highlightedIndex = model.flatOptions.count - 1  // Customer support
    XCTAssertEqual(model.tabTargetIndex.map { model.flatOptions[$0].title }, "Commands")
    model.highlightedIndex = model.flatOptions.firstIndex { $0.agentID == "a" }!
    XCTAssertEqual(model.tabTargetIndex, model.highlightedIndex, "the highlighted agent takes the tab key")
    XCTAssertTrue(model.handleTab())
    XCTAssertEqual(model.filter, .agent(id: "a", name: "Claude Code"))
    XCTAssertEqual(model.placeholder, "Reply to Claude Code")
    model.searchText = "the blue one"
    model.choose(at: 0)
    XCTAssertEqual(answered.calls.first?.0, "a")
    XCTAssertEqual(answered.calls.first?.1, true)
    XCTAssertEqual(answered.calls.first?.2, "the blue one")
  }

  /// An open page heads the pages from its first letters, as a search box's autofill does, under the top rows.
  func testAnOpenPageHeadsThePagesFromItsFirstLetters() {
    let model = makeModel()
    model.searchText = "lin"
    let linear = context.tabs[1].id
    XCTAssertEqual(top(model), ["search", "dewAgent"])
    XCTAssertEqual(titles(model).first { !$0.isEmpty }, "Pages")
    switch rows(model, "Pages").first?.action {
    case .tab(let id, _): XCTAssertEqual(id, linear)
    case .historyItem(_, let id, _): XCTAssertEqual(id, linear)
    default: XCTFail("the open Linear page heads the pages after 3 letters")
    }
  }

  /// Paste and Go: a fresh copy puts its row first on the empty bar (without reading the clipboard); picked, a link
  /// opens, and the row doesn't come back for that copy.
  func testPasteAndGo() {
    context.pasteboard = "example.com/a"
    let model = makeModel()
    XCTAssertEqual(model.flatOptions.first?.action, .pasteAndGo)
    model.choose(at: 0)
    XCTAssertEqual(lastAction, "createTab(http://example.com/a,side:false,last:false)")
    let again = makeModel()
    XCTAssertNotEqual(again.flatOptions.first?.action, .pasteAndGo, "used once, not offered again for the same copy")
    context.pasteboardChangeCount += 1
    context.pasteboard = "pasta recipes"
    let text = makeModel()
    text.choose(at: 0)
    XCTAssertTrue(lastAction?.contains("google.com/search") == true, "copied words are searched: \(lastAction ?? "")")

    // A copy marked concealed (a password manager's: Dew's own, 1Password's) isn't offered: ⏎ on the empty bar would
    // search it.
    context.copySecretToPasteboard("hunter2")
    XCTAssertNotEqual(makeModel().flatOptions.first?.action, .pasteAndGo, "a copied secret isn't offered to Paste and go")
    XCTAssertFalse(context.log.contains { $0.contains("hunter2") }, "the secret isn't recorded")
  }

  /// The real clipboard's side of it, on a private pasteboard: a secret Dew copies is marked concealed, transient and this
  /// Mac's only, and Paste and go's count skips any concealed text, whoever copied it.
  func testConcealedClipboardTextIsntOffered() throws {
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("dew-tests-\(UUID().uuidString)"))
    defer { pasteboard.releaseGlobally() }
    pasteboard.clearContents()
    pasteboard.setString("pasta recipes", forType: .string)
    XCTAssertEqual(SecretClipboard.offerableTextChangeCount(pasteboard), pasteboard.changeCount, "plain text is offered")
    SecretClipboard.copy("hunter2", to: pasteboard)
    XCTAssertNil(SecretClipboard.offerableTextChangeCount(pasteboard), "Dew's own secret")
    XCTAssertEqual(pasteboard.string(forType: .string), "hunter2", "still pastes")
    XCTAssertNotNil(pasteboard.availableType(from: [NSPasteboard.PasteboardType("org.nspasteboard.TransientType")]))
    pasteboard.clearContents()
    pasteboard.setString("correct-horse", forType: .string)
    pasteboard.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
    XCTAssertNil(SecretClipboard.offerableTextChangeCount(pasteboard), "another app's concealed copy")
  }

  /// A secret Dew copied leaves the clipboard 90 seconds later, or at quit, only if nothing was copied since; a second
  /// secret copy replaces the first's clear. A private pasteboard and a controlled timer: no real waits.
  func testCopiedSecretIsClearedOnlyIfStillThere() {
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("dew-tests-\(UUID().uuidString)"))
    defer { pasteboard.releaseGlobally() }
    var timers: [(after: TimeInterval, fire: @MainActor () -> Void, id: Int)] = []
    var next = 0
    let clear = SecretClipboardClear(schedule: { after, fire in
      next += 1
      let id = next
      timers.append((after, fire, id))
      return { timers.removeAll { $0.id == id } }
    })
    func copy(_ secret: String) {
      SecretClipboard.copy(secret, to: pasteboard)
      clear.wrote(pasteboard)
    }
    func fire() {
      let due = timers
      timers.removeAll()
      due.forEach { $0.fire() }
    }

    copy("hunter2")
    XCTAssertEqual(timers.map(\.after), [90])
    fire()
    XCTAssertNil(pasteboard.string(forType: .string), "cleared after 90 seconds")

    copy("hunter2")
    pasteboard.clearContents()
    pasteboard.setString("a recipe", forType: .string)  // the person copies something else
    fire()
    XCTAssertEqual(pasteboard.string(forType: .string), "a recipe", "a later copy stays")

    copy("first")
    copy("second")
    XCTAssertEqual(timers.count, 1, "the second copy replaced the first's clear")
    fire()
    XCTAssertNil(pasteboard.string(forType: .string), "one clear, for the second")
    XCTAssertTrue(timers.isEmpty)

    copy("at quit")
    clear.clearIfUnchanged()
    XCTAssertNil(pasteboard.string(forType: .string), "quitting clears it")
    XCTAssertTrue(timers.isEmpty, "and its timer")
    pasteboard.setString("after quit", forType: .string)
    clear.clearIfUnchanged()
    XCTAssertEqual(pasteboard.string(forType: .string), "after quit", "nothing pending: nothing cleared")
  }

  /// ⌘⌥V / "Paste link as new page" opens the copied address; plain words aren't a link.
  func testPasteLinkAsNewPage() {
    context.pasteboard = "example.com/a"
    env.run(.pasteLinkAsNewPage)
    XCTAssertEqual(lastAction, "createTab(http://example.com/a,side:false,last:false)")
    context.pasteboard = "just some words"
    let before = context.log.count
    env.run(.pasteLinkAsNewPage)
    XCTAssertFalse(context.log.dropFirst(before).contains { $0.hasPrefix("createTab") }, "no page for words")
  }

  /// "yt" then Tab searches YouTube directly; a space after "yt" stays typing.
  func testSiteSearch() {
    let model = makeModel()
    model.searchText = "yt "
    XCTAssertNil(model.siteSearch, "a space doesn't switch (\"yt music\" is a search)")
    model.searchText = "yt"
    XCTAssertTrue(model.handleTab())
    XCTAssertEqual(model.siteSearch?.name, "YouTube")
    XCTAssertEqual(model.searchText, "")
    XCTAssertEqual(model.placeholder, "Search YouTube")
    model.searchText = "lofi"
    XCTAssertEqual(model.flatOptions.map(\.subtitle), ["– on YouTube"])
    model.choose(at: 0)
    XCTAssertEqual(lastAction, "createTab(https://www.youtube.com/results?search_query=lofi,side:false,last:false)")

    env.settings.settings.siteSearchShortcuts = ["hn": "https://hn.algolia.com/?q=%s"]
    let custom = makeModel()
    custom.searchText = "hn"
    XCTAssertTrue(custom.handleTab())
    custom.searchText = "swift"
    custom.choose(at: 0)
    XCTAssertEqual(lastAction, "createTab(https://hn.algolia.com/?q=swift,side:false,last:false)")
  }

  /// Site Search works in an incognito workspace too (nothing typed in it leaves the Mac before Enter): a keyword and
  /// Tab, a site by name, and Tab on a web app's page, which searches the site there rather than opening the app's
  /// scope. Agents and Ask Dew stay off.
  func testSiteSearchInIncognito() throws {
    let youtube = try XCTUnwrap(SiteSearch.builtIn.first { $0.keyword == "yt" })
    context.workspaces[0].isPrivate = true
    defer { context.workspaces[0].isPrivate = false }
    let model = makeModel()
    XCTAssertTrue(model.isPrivate)
    model.searchText = "yt"
    XCTAssertEqual(model.tabTarget?.mode, .site(youtube), "yt: Tab searches YouTube")
    XCTAssertTrue(model.handleTab())
    XCTAssertEqual(model.siteSearch?.name, "YouTube")
    model.searchText = "lofi"
    model.choose(at: 0)
    XCTAssertEqual(lastAction, "createTab(https://www.youtube.com/results?search_query=lofi,side:false,last:false)")

    let named = makeModel()
    named.searchText = "youtube"
    let row = named.flatOptions.first { $0.action == .enterMode(.site(youtube)) }
    XCTAssertNotNil(row, "Search YouTube by name")
    XCTAssertEqual(row?.icon, .symbol("magnifyingglass"), "no favicon asked for in private browsing")

    let page = LazySearchOption(id: "p", action: .goTo("youtube.com/watch?v=1"), title: "A video", icon: .symbol("globe"),
                                url: URL(string: "https://www.youtube.com/watch?v=1"))
    XCTAssertEqual(named.tabMode(for: page), .site(youtube), "a web app's page: its Site Search, not its scope")

    for keyword in ["agents", "ask"] {
      XCTAssertNil(named.mode(forKeyword: keyword), "\(keyword): off in private browsing")
    }
    // A visited web app's scope lists your places in it: never from a private bar, by name or by row.
    let youtubeApp = LazySearchMode.filter(.app(id: "youtube", name: "YouTube"))
    XCTAssertNotEqual(named.mode(forKeyword: "youtube"), youtubeApp, "no app scope by name in private browsing")
    for typed in ["youtube", "yout"] {
      named.searchText = typed
      XCTAssertFalse(named.flatOptions.contains { $0.id.hasPrefix("Mode|app:") }, "\(typed): no app row in private browsing")
    }
    context.workspaces[0].isPrivate = false
    let normal = makeModel()
    XCTAssertEqual(normal.mode(forKeyword: "youtube"), youtubeApp, "outside private browsing it's the app's scope")
    normal.searchText = "yout"
    XCTAssertTrue(normal.flatOptions.contains { $0.id == "Mode|app:youtube" }, "and its row")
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
    XCTAssertTrue(isGoTo(model.flatOptions.first))
    model.choose(at: 0)
    XCTAssertEqual(lastAction, "createTab(http://127.0.0.1:8765/find/many.html,side:false,last:false)")

    let invalid = makeModel()
    invalid.searchText = "tab127.0.0.1:8765/find/many.html"
    XCTAssertFalse(invalid.flatOptions.contains { isGoTo($0) }, "not an address (Chromium refuses the host): no Go to")
    for text in ["tab127.0.0.1:8765/", "10:30", "16:9", "1.5:1"] {
      invalid.searchText = text
      XCTAssertFalse(invalid.flatOptions.contains { isGoTo($0) }, "\(text): no Go to")
    }
  }

  /// An address typed or pasted with a space after it is still Go to (it searched Google for "example.com"); a word and a
  /// colon nothing opens is a search (Go to "site:reddit.com" led, and Enter opened a blank page).
  func testAddressWithASpaceGoesToAndAWordWithAColonSearches() {
    let model = makeModel()
    model.searchText = "example.com "
    XCTAssertTrue(isGoTo(model.flatOptions.first), "\(model.flatOptions.map(\.title))")
    XCTAssertEqual(model.flatOptions.first?.title, "example.com")
    model.choose(at: 0)
    XCTAssertEqual(lastAction, "createTab(http://example.com,side:false,last:false)")

    let search = makeModel()
    search.searchText = "site:reddit.com"
    XCTAssertFalse(search.flatOptions.contains { isGoTo($0) }, "\(search.flatOptions.map(\.title))")
    XCTAssertTrue(isSearch(search.flatOptions.first))
    search.choose(at: 0)
    XCTAssertEqual(lastAction, "createTab(https://www.google.com/search?q=site:reddit.com,side:false,last:false)")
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

  /// What the bar opens over a fresh New Page loads in that New Page, wherever it sits (`shownNewPage`): an address, a
  /// search, a History row (a visit, or a page no longer open), from its own bar or the floating one, in Main or in the
  /// Side Page for a Side bar. A copy, a pick sent into the other pane, the mini-window bar and a bar over a page with an
  /// address still make a new page.
  func testWhatTheBarOpensOverAFreshNewPageLoadsInIt() throws {
    let visit = LazySearchOption(id: "visit", action: .historyVisit(url: URL(string: "https://visited.com")!), title: "v", icon: .symbol("clock"))
    let item = LazySearchOption(id: "item", action: .historyItem(url: URL(string: "https://item.com")!, openTabID: nil, pendingDeletion: false),
                                title: "i", icon: .symbol("clock"))
    // Each pick on a fresh New Page of its own (one that loaded an address isn't one any more).
    for createLastTab in [true, false] {
      var page = try XCTUnwrap(context.newPage(inSide: false))
      var model = makeModel(LazySearchRequest(createLastTab: createLastTab))
      model.searchText = "example.com"
      model.choose(at: 0)
      XCTAssertEqual(lastAction, "navigate(\(page),http://example.com)", "own bar: \(createLastTab)")
      page = try XCTUnwrap(context.newPage(inSide: false))
      model = makeModel(LazySearchRequest(createLastTab: createLastTab))
      model.searchText = "swift actors"
      model.perform(try XCTUnwrap(searchRow(model)))
      XCTAssertEqual(lastAction, "navigate(\(page),https://www.google.com/search?q=swift%20actors)")
      page = try XCTUnwrap(context.newPage(inSide: false))
      model = makeModel(LazySearchRequest(createLastTab: createLastTab))
      model.perform(visit)
      XCTAssertEqual(lastAction, "navigate(\(page),https://visited.com)")
      page = try XCTUnwrap(context.newPage(inSide: false))
      model = makeModel(LazySearchRequest(createLastTab: createLastTab))
      model.perform(item)
      XCTAssertEqual(lastAction, "navigate(\(page),https://item.com)")
    }
    // A copy (⌘⏎ on the row), and a pick sent into Side (⇧): new pages, as before.
    _ = try XCTUnwrap(context.newPage(inSide: false))
    var model = makeModel(LazySearchRequest(createLastTab: true))
    model.perform(visit, secondaryAction: .duplicate)
    XCTAssertEqual(lastAction, "createTab(https://visited.com,side:false,last:false)")
    let page = try XCTUnwrap(context.newPage(inSide: false))
    model = makeModel(LazySearchRequest(createLastTab: true))
    model.searchText = "example.com"
    env.keyboard.currentModifiers = [.shift]
    model.choose(at: 0)
    env.keyboard.currentModifiers = []
    XCTAssertTrue(context.log.contains("createTab(http://example.com,side:true,last:true)"), "\(context.log.suffix(3))")
    // The mini-window's bar opens there.
    model = makeModel(LazySearchRequest(opensInMiniWindow: true))
    model.searchText = "example.com"
    model.choose(at: 0)
    XCTAssertEqual(lastAction, "openInMiniWindow(http://example.com)")
    // A Side bar over a Side New Page: in it.
    let side = try XCTUnwrap(context.newPage(inSide: true))
    model = makeModel(LazySearchRequest(modifiers: .side, createLastTab: true))
    model.searchText = "example.com"
    model.choose(at: 0)
    // (The Main New Page under it stays: Side's page is the same one, `BrowserActions.dropNewPageAfterSidePick`.)
    XCTAssertTrue(context.log.contains("navigate(\(side),http://example.com)"), "\(context.log.suffix(3))")
    // Over a page with an address: a new page.
    context.primaryTabID = page
    context.navigate(tabID: page, to: URL(string: "https://used.com")!)
    model = makeModel(LazySearchRequest(createLastTab: true))
    model.searchText = "example.com"
    model.choose(at: 0)
    XCTAssertEqual(lastAction, "createTab(http://example.com,side:false,last:true)")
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

  /// ⌥⌘N's bar offers the current workspace's favorites by name or site; picked, the favorite itself shows in a mini-window,
  /// as an open page does (not a copy of its site). The main window's bar doesn't list them: their tiles are right there.
  func testQuickSearchOffersFavorites() {
    let mail = TabSummary(title: "Inbox – Gmail", url: URL(string: "https://mail.google.com/mail/u/0/"))
    let calendar = TabSummary(title: "Calendar", url: URL(string: "https://calendar.google.com/"))
    context.favorites = [mail, calendar]
    context.favoriteIDs = [mail.id, calendar.id]

    var model = makeModel(LazySearchRequest(opensInMiniWindow: true))
    XCTAssertFalse(titles(model).contains("Favorites"), "nothing typed: no favorites")
    model.searchText = "gmail"
    XCTAssertEqual(rows(model, "Favorites").map(\.title), ["Inbox – Gmail"])
    XCTAssertEqual(rows(model, "Favorites").first?.subtitle, "– Favorite")
    model.searchText = "google"
    XCTAssertEqual(rows(model, "Favorites").map(\.title), ["Inbox – Gmail", "Calendar"], "by site too")
    model.searchText = "calendar"
    model.choose(at: model.flatOptions.firstIndex { $0.action == .favorite(calendar.id) }!)
    XCTAssertEqual(lastAction, "openInMiniWindow(tab: \(calendar.id))")
    XCTAssertFalse(context.log.contains { $0.hasPrefix("createTab") || $0.hasPrefix("openInMiniWindow(http") }, "\(context.log)")

    model = makeModel()
    model.searchText = "gmail"
    XCTAssertFalse(titles(model).contains("Favorites"), "the main window's bar: \(titles(model))")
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

  func testModifiersHeldFromTheOpeningShortcutDontCount() {
    // ⌘⇧K: ⇧ is still down as Command line opens. It stays the plain bar while ⇧ is held and when it's let go.
    env.keyboard.currentModifiers = [.command]
    env.keyboard.currentModifiers = [.command, .shift]
    let model = makeModel(LazySearchRequest(filter: .command))
    XCTAssertTrue(model.pressedModifiers.isEmpty)
    XCTAssertFalse(model.openInSide)
    env.keyboard.currentModifiers = [.shift]
    XCTAssertFalse(model.openInSide, "⌘ let go first, ⇧ still held")
    model.applyLockGesture([.shift])
    XCTAssertTrue(model.lockedModifiers.isEmpty, "⇧ held on past the long-press doesn't lock Side Page")
    env.keyboard.currentModifiers = []
    XCTAssertFalse(model.openInSide)
    // ⇧ pressed again: Side Page, as any ⇧ pressed in the bar.
    env.keyboard.currentModifiers = [.shift]
    XCTAssertTrue(model.openInSide)
    model.applyLockGesture([.shift])
    XCTAssertEqual(model.lockedModifiers, .side)
    env.keyboard.currentModifiers = []

    // ⌥ the same: one held from the opening keys isn't Here, one pressed while it's up is, beside the held ⇧.
    env.keyboard.currentModifiers = [.option, .shift]
    let held = makeModel()
    XCTAssertTrue(held.activeModifiers.isEmpty)
    env.keyboard.currentModifiers = [.shift]
    env.keyboard.currentModifiers = [.option, .shift]
    XCTAssertEqual(held.pressedModifiers, .here)
    env.keyboard.currentModifiers = []

    // A bar opened for a Side Page keeps it: it's locked by the request, not held.
    env.keyboard.currentModifiers = [.shift]
    XCTAssertTrue(makeModel(LazySearchRequest(modifiers: .side)).openInSide)
    env.keyboard.currentModifiers = []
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
    XCTAssertFalse(context.log.contains { $0.hasPrefix("dropNewPageAfterSidePick") }, "into Main: nothing more")

    // ⌘⇧⏎ over a New Page in Main (Q's, ⌘T's): the copy goes into Side, then that New Page is handed over to go
    // (not left in Main).
    let newPage = try! XCTUnwrap(context.primaryTabID)
    context.tabs[context.tabs.firstIndex { $0.id == newPage }!].isFreshNewPage = true
    let side = makeModel()
    side.searchText = "verge"
    env.keyboard.currentModifiers = [.command, .shift]
    side.choose(at: side.flatOptions.firstIndex { $0.title == "The Verge" }!)
    XCTAssertEqual(Array(context.log.filter { $0.hasPrefix("duplicateTabHere") || $0.hasPrefix("dropNewPageAfterSidePick") }.suffix(2)), ["duplicateTabHere(\(context.tabs[4].id),side:true)",
                                                  "dropNewPageAfterSidePick(\(newPage))"])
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
    // The person adding to its end, or taking from it, doesn't make it theirs; typing over it does.
    model = makeModel()
    await AgentInput.during { model.searchText = "summarize this" }
    model.searchText = "summarize this page"
    model.searchText = "summarize this pag"
    model.askDew()
    XCTAssertEqual(lastAction, "askDewFromSearch(summarize this pag,tab:\(context.primaryTabID!),byAgent)", "still the agent's words")
    model = makeModel()
    await AgentInput.during { model.searchText = "summarize this" }
    model.searchText = "c"
    model.searchText = "compare"
    model.askDew()
    XCTAssertEqual(lastAction, "askDewFromSearch(compare,tab:\(context.primaryTabID!))", "typed over: the person's")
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
    XCTAssertTrue(edit.textNotTypedByPerson, "adding to it doesn't make it the person's")
    edit.askDew()
    XCTAssertEqual(lastAction, "askDewFromSearch(github stars this week,tab:\(edited),notTyped)", "the person's question, not all typed")
    edit.searchText = ""
    edit.searchText = "my own question"
    XCTAssertFalse(edit.textNotTypedByPerson, "cleared and typed: the person's")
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
    XCTAssertEqual(top(model), ["search", "dewAgent"], "a setting comes under the top rows")
    let row = rows(model, "Settings").first
    XCTAssertEqual(row?.title, "Theme")
    XCTAssertEqual(row?.subtitle, "– Magic", "its value now")
    let index = try! XCTUnwrap(model.flatOptions.firstIndex { $0.id == row?.id })
    XCTAssertEqual(model.verb(for: model.flatOptions[index]), "Switch to Dark")
    model.choose(at: index)
    XCTAssertEqual(lastAction, "changeSettingFromSearch(theme,dark)")
    XCTAssertNil(env.modals.modal, "the bar closes")
    // In an incognito workspace the theme doesn't change: Settings opens there, and says why.
    context.workspaces[0].isPrivate = true
    let incognito = makeModel()
    incognito.searchText = "dark mode"
    XCTAssertEqual(rows(incognito, "Settings").first?.action, .setting(key: "theme", value: nil, verb: "Open"), "in incognito")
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
    // High refresh rate was a switch; as three choices "turn off" still says Off, and the row says the menu's words.
    model = makeModel()
    model.searchText = "turn off high refresh rate"
    let refresh = rows(model, "Settings").first
    XCTAssertEqual(refresh?.subtitle, "– When plugged in")
    XCTAssertEqual(refresh?.action, .setting(key: "high-refresh-rate", value: "off", verb: "Switch to Off"))
    model = makeModel()
    model.searchText = "high refresh rate always"
    XCTAssertEqual(rows(model, "Settings").first?.action, .setting(key: "high-refresh-rate", value: "always", verb: "Switch to Always"))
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
    XCTAssertEqual(rows(model, "Settings").first?.action, .setting(key: "theme", value: nil, verb: "Open"), "adding to it keeps it the agent's")
    model.searchText = ""
    model.searchText = "dark mode"
    XCTAssertEqual(rows(model, "Settings").first?.action, .setting(key: "theme", value: "dark", verb: "Switch to Dark"), "typed by the person")
  }

  func testTidysInstructionsShowCutShortOnOneLine() {
    let defaults = UserDefaults(suiteName: TestDefaults.name("LazySearchTidyText-"))!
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

  /// No guess decides where Ask Dew goes or what it does: "how do i pin a tab" is asked of Dew Agent
  /// like anything else, second; Dew Agent's Help is the Help row's, offered with the settings a text names.
  func testHowToDoSomethingIsAskedOfDewAgentSecond() {
    let model = makeModel()
    model.searchText = "how do i pin a tab"
    XCTAssertEqual(top(model), ["search", "dewAgent"])
    XCTAssertEqual(model.flatOptions[1].action, .askDew)
    model.choose(at: 1)
    XCTAssertEqual(lastAction, "askDewFromSearch(how do i pin a tab,tab:\(context.primaryTabID!))")
  }

  // MARK: Ask Dew

  /// Ask Dew says the page it goes with (the page in front, the split page with ⇧) and asks the text as typed.
  func testAskDewGoesWithThePageInFront() {
    let model = makeModel()
    model.searchText = "summarize this page"
    let row = model.flatOptions[1]
    XCTAssertEqual(row.title, "Ask Dew")
    XCTAssertEqual(row.subtitle, "– about GitHub", "the page it goes with")
    XCTAssertNil(row.keycaps, "⏎ asks; no key of its own")
    XCTAssertEqual(model.verb(for: row), "Ask")
    model.choose(at: 1)
    XCTAssertEqual(lastAction, "askDewFromSearch(summarize this page,tab:\(context.primaryTabID!))")
  }

  /// No page in front to go with: Ask Dew says nothing more.
  func testAskDewWithoutAWebPageSaysNoPage() {
    context.primaryTabID = nil
    let model = makeModel()
    model.searchText = "when did the berlin wall fall"
    XCTAssertEqual(top(model), ["search", "dewAgent"])
    XCTAssertNil(model.flatOptions[1].subtitle)
  }

  /// One letter is asked too, second: a fixed place, so ⏎ and ↓ always do the same.
  func testOneLetterHasTheSameTopRows() {
    let model = makeModel()
    model.searchText = "z"
    XCTAssertEqual(top(model), ["search", "dewAgent"])
  }

  /// Where Ask Dew isn't offered (incognito, Dew Agent off, ⌥⌘N's bar), the top rows are the web's alone.
  func testNoAskDewRowWhereDewAgentIsOff() {
    context.workspaces[0].isPrivate = true
    let model = makeModel()
    model.searchText = "summarize this page"
    XCTAssertEqual(top(model), ["search"], "no Dew Agent in incognito")
    context.workspaces[0].isPrivate = false
    var snapshot = LazySearchSnapshot.capture(env)
    snapshot.askDewOn = false
    env.modals.present(.lazySearch(LazySearchRequest()))
    let off = LazySearchModel(env: env, snapshot: snapshot)
    off.searchText = "summarize this page"
    XCTAssertEqual(top(off), ["search"], "Ask Dew off")
    let mini = makeModel(LazySearchRequest(opensInMiniWindow: true))
    mini.searchText = "summarize this page"
    XCTAssertEqual(top(mini), ["search"], "⌥⌘N's bar")
  }

  /// "/", "*" and "#" are a mode's key: that mode first ("/" ⏎ lists every command), then the web's row ("/" is also
  /// the Mac's top folder), no Dew Agent.
  func testASymbolKeyGoesToItsModeFirst() {
    let model = makeModel()
    model.searchText = "/"
    XCTAssertEqual(top(model), ["mode", "go"])
    XCTAssertEqual(model.flatOptions.first?.action, .enterMode(.filter(.command)))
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

  /// A sum is answered in a row over the bar, not in its list: ⏎
  /// and the arrows stay with the top rows (Search, Ask Dew); a click on it or ⌘C copies it and the bar closes.
  func testASumIsAnsweredOverTheBarAndCopied() {
    let model = makeModel()
    model.searchText = "15% of 240"
    XCTAssertEqual(top(model), ["search", "dewAgent"])
    XCTAssertFalse(model.flatOptions.contains { $0.style == .answer }, "no row of the list: ⏎ and ↓ never reach it")
    let row = model.answerAboveBar
    XCTAssertEqual(row?.title, "36")
    XCTAssertEqual(row?.subtitle, "15% of 240", "what it answers, small on the left")
    XCTAssertEqual(row?.icon, .symbol("percent"))
    XCTAssertEqual(row?.style, .answer)
    XCTAssertTrue(model.copyAnswerAboveBar())
    XCTAssertTrue(context.log.contains("toast:Copied 36"))
    XCTAssertNil(env.modals.modal, "the bar closes")
    XCTAssertFalse(model.copyAnswerAboveBar(), "once: the bar is done")
  }

  /// An answer only for text typed in the default mode of the main window's bars: not in ⌥⌘N's (it only opens pages), a
  /// mode (History) or a site's search; ⌘C stays the field's own there.
  func testNoAnswerOverTheFloatingBarOrInAMode() {
    var model = makeModel(LazySearchRequest(opensInMiniWindow: true))
    model.searchText = "what is 18 times 23"
    XCTAssertNil(model.answerAboveBar)
    XCTAssertFalse(model.copyAnswerAboveBar(), "⌘C stays the field's own")
    XCTAssertFalse(model.flatOptions.contains { $0.style == .answer })
    XCTAssertTrue(isSearch(model.flatOptions.first))
    model = makeModel(LazySearchRequest(filter: .history))
    model.searchText = "2+2"
    XCTAssertNil(model.answerAboveBar)
    model = makeModel()
    model.searchText = "2+2"
    XCTAssertEqual(model.answerAboveBar?.title, "4")
    model.searchText = ""
    XCTAssertNil(model.answerAboveBar, "gone with the text")
    // A site's search, and an extension's: what's typed goes to them, the answer doesn't follow it in (nor stay out after).
    model = makeModel()
    model.enterMode(.site(SiteSearch.builtIn[0]))
    model.searchText = "2+2"
    XCTAssertNil(model.answerAboveBar, "a site's search")
    context.activeExtensions = [ExtensionSummary(id: "ext", name: "Bookface", omniboxKeyword: "bf")]
    model = makeModel()
    model.searchText = "2+2"
    XCTAssertEqual(model.answerAboveBar?.title, "4")
    model.setOmniboxExtension(context.activeExtensions[0])
    XCTAssertNil(model.answerAboveBar, "an extension's search keeps the text, not the answer")
    XCTAssertFalse(model.copyAnswerAboveBar())
    model.setOmniboxExtension(nil)
    XCTAssertEqual(model.answerAboveBar?.title, "4", "back with the bar's own search")
  }

  func testLocalAnswersShowInPrivateBrowsing() {
    context.workspaces[0].isPrivate = true
    defer { context.workspaces[0].isPrivate = false }
    let model = makeModel()
    model.searchText = "5 km in miles"
    XCTAssertNotNil(model.answerAboveBar, "nothing leaves the Mac")
    XCTAssertEqual(top(model), ["search"], "no Dew Agent in incognito")
  }

  func testNoAnswerForNamesAndUnderFilters() {
    var model = makeModel()
    model.searchText = "github"
    XCTAssertNil(model.localAnswer)
    XCTAssertNil(model.answerAboveBar)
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
    let row = rows(model, "Recent pages").first { $0.title == "The Verge" }!
    XCTAssertTrue(row.subtitle!.hasPrefix("– done "))
    model.perform(row)
    XCTAssertEqual(lastAction, "reopenClosedTab(\(verge))", "it comes back where it was, not as a new page here")
    XCTAssertTrue(context.tabs.contains { $0.id == verge })
    XCTAssertFalse(context.log.contains { $0.hasPrefix("createTab(") })
  }

  /// A closed page that can't come back where it was (closed without an Undo) opens its address, as before.
  func testAClosedTabThatCannotComeBackOpensItsAddress() {
    let verge = context.tabs[4].id
    context.closeTab(verge, source: .app, stackUndo: true, userInitiated: true, canUndo: true)
    context.unrestorableTabIDs = [verge]
    let model = makeModel()
    let row = rows(model, "Recent pages").first { $0.title == "The Verge" }!
    model.perform(row)
    XCTAssertEqual(lastAction, "createTab(https://theverge.com,side:false,last:false)")
  }

  // MARK: Filters

  func testCommandPaletteCategoriesAndShowMore() {
    let model = makeModel(LazySearchRequest(filter: .command))
    XCTAssertEqual(Array(titles(model).prefix(3)), ["Suggested", "New Features", "Workspaces"], "no commands of yours: no Your commands section")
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
    model.filter = .command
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
    XCTAssertEqual(model.placeholder, "Start typing")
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
    XCTAssertTrue(model.flatOptions.contains { $0.subtitle == "– on Bookface" })
    model.searchText = "bf "
    XCTAssertEqual(model.omniboxExtension?.id, "ext")
    XCTAssertEqual(model.searchText, "")
    model.searchText = "hel"
    for _ in 0..<20 where model.omniboxResult.suggestions.isEmpty { await Task.yield() }
    XCTAssertEqual(rows(model, "Bookface").map(\.title), ["Search Bookface", "Hello world"])
    XCTAssertEqual(rows(model, "Bookface")[1].subtitle, "– Post")
    model.choose(at: 0)
    XCTAssertEqual(lastAction, "omnibox(ext,hel,current:false,side:false)")

    // ⌫ on the empty field leaves it, as every mode (it only left by the chip's click).
    let leaving = makeModel()
    leaving.searchText = "bf "
    XCTAssertEqual(leaving.omniboxExtension?.id, "ext")
    leaving.stepBack()
    XCTAssertNil(leaving.omniboxExtension)
  }

  // MARK: Locks & suggestions

  func testLockGesturesToggle() {
    let model = makeModel()
    model.applyLockGesture([.option])
    XCTAssertEqual(model.lockedModifiers, .here)
    model.applyLockGesture([.option, .shift])
    XCTAssertEqual(model.lockedModifiers, .side)
    model.togglePin(.side)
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
    await model.suggestionsArrived()
    XCTAssertEqual(client.queries.value, ["swi"], "the first request was canceled by the next keystroke")
    XCTAssertEqual(model.searchSuggestions, ["swi suggestion"])
    XCTAssertFalse(model.autoCompleteSuggestions.contains("swi suggestion"), "inline autocomplete is domains only")
    XCTAssertEqual(searchRow(model)?.title, "swi")
    XCTAssertEqual(model.flatOptions.filter(\.isSearchSuggestion).map(\.title), ["swi suggestion"])
  }

  /// The bar asks for the engine searches go to (a DuckDuckGo user's typing went to Google).
  func testSuggestionsAreAskedOfTheSearchEngine() async throws {
    env.settings.settings.preferredSearchEngine = .duckDuckGo
    let client = FakeEngineSuggestions()
    let model = makeModel(suggestions: client)
    model.suggestionsDebounce = 0
    model.searchText = "swi"
    for _ in 0..<200 where client.asked.value.isEmpty { await Task.yield() }
    XCTAssertEqual(client.asked.value.map(\.engine), [.duckDuckGo])
    XCTAssertEqual(client.asked.value.map(\.query), ["swi"])
  }

  func testNoSuggestionsInPrivateWorkspacesOrFilters() async throws {
    context.workspaces[0].isPrivate = true
    let client = FakeSuggestions()
    let model = makeModel(suggestions: client)
    model.suggestionsDebounce = 0
    model.searchText = "abc"
    await model.suggestionsArrived()
    XCTAssertEqual(client.queries.value, [])

    context.workspaces[0].isPrivate = false
    let palette = makeModel(LazySearchRequest(filter: .command), suggestions: client)
    palette.suggestionsDebounce = 0
    palette.searchText = "abc"
    await palette.suggestionsArrived()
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

  /// ⌘⌫ edits the field while there's text before the caret or a selection; only an empty field, or the caret at the
  /// very start with nothing selected, gives it to the row. ⌥⌘⌫ is always the row's; ⇧⌘⌫ never is.
  func testCommandDeleteGoesToTheRowOnlyWithNothingBeforeTheCaret() {
    let rows: [(String, option: Bool, shift: Bool, caret: Int, length: Int, remainder: Bool, LazySearchDeleteKey)] = [
      ("⌘⌫, an empty field or the caret at the start of typed text", false, false, 0, 0, false, .row),
      ("⌘⌫, the caret after typed text", false, false, 5, 0, false, .field),
      ("⌘⌫, all of it selected", false, false, 0, 5, false, .field),
      ("⌘⌫, a word selected mid-line", false, false, 2, 3, false, .field),
      ("⌘⌫, typed text and the gray completion's rest selected", false, false, 3, 7, true, .field),
      ("⌥⌘⌫, an empty field", true, false, 0, 0, false, .row),
      ("⌥⌘⌫, the caret after typed text", true, false, 5, 0, false, .row),
      ("⌥⌘⌫, all of it selected", true, false, 0, 5, false, .row),
      ("⇧⌘⌫, an empty field", false, true, 0, 0, false, .field),
      ("⇧⌘⌫, the caret after typed text", false, true, 5, 0, false, .field),
    ]
    for (label, option, shift, caret, length, remainder, expected) in rows {
      XCTAssertEqual(LazySearchDeleteKey.target(option: option, shift: shift, caret: caret, selectionLength: length,
                                                completionRemainderSelected: remainder), expected, label)
    }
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

  /// The history rows' slide and gap steps, 0.05 s each, run when the test moves the scheduler.
  private func historySteps(_ model: LazySearchModel) -> ManualScheduler {
    let steps = ManualScheduler()
    model.historyLeaveDelay = 0.05
    model.historyScheduler = steps
    return steps
  }

  func testARemovedRowSlidesOutThenItsGapClosesThenItLeaves() async throws {
    let model = historyModel()
    let steps = historySteps(model)
    model.highlightedIndex = 1
    model.removeHighlightedHistory()
    XCTAssertEqual(lastAction, "removeHistory(1)", "history changes at once")
    let row = model.flatOptions[1]
    XCTAssertTrue(isSlidOut(model, row), "it slides out first")
    XCTAssertFalse(model.isHistoryGapClosed(row), "its gap is still open")
    XCTAssertEqual(model.highlightPastClosingRows, 2, "the next row has the highlight already")
    steps.advance(by: .milliseconds(50))
    XCTAssertTrue(model.isHistoryGapClosed(model.flatOptions[1]), "then the rows under it close the gap")
    XCTAssertEqual(model.flatOptions.count, 4, "still listed")
    steps.advance(by: .milliseconds(50))
    XCTAssertEqual(model.flatOptions.map(\.title), ["Page A", "Page C", "Page D"], "then it leaves the list")
    XCTAssertEqual(model.selectedOption?.title, "Page C")
    XCTAssertTrue(model.slidOutHistoryURLs.isEmpty && model.gapClosedHistoryURLs.isEmpty)
  }

  func testUndoneRowsOpenTheirGapThenSlideIn() async throws {
    let model = historyModel()
    let steps = historySteps(model)
    model.highlightedIndex = 1
    model.removeHighlightedHistory()
    steps.advance(by: .milliseconds(100))
    XCTAssertFalse(model.flatOptions.contains { $0.title == "Page B" }, "it left")
    context.undoRemoveHistory()
    let back = try XCTUnwrap(model.flatOptions.first { $0.title == "Page B" }, "listed at once")
    XCTAssertTrue(model.isHistoryGapClosed(back) && isSlidOut(model, back), "starts with no gap, slid out")
    steps.advance(by: .milliseconds(20))
    XCTAssertFalse(model.isHistoryGapClosed(back), "its gap opens first")
    XCTAssertTrue(isSlidOut(model, back))
    steps.advance(by: .milliseconds(50))
    XCTAssertFalse(isSlidOut(model, back), "then it slides in")
  }

  func testUndoMidSlideKeepsTheRow() async throws {
    let model = historyModel()
    let steps = historySteps(model)
    model.highlightedIndex = 1
    model.removeHighlightedHistory()
    steps.advance(by: .milliseconds(20))
    context.undoRemoveHistory()
    steps.advance(by: .milliseconds(250))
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
    let steps = historySteps(model)
    model.highlightedIndex = 1
    model.removeHighlightedHistory()
    steps.advance(by: .milliseconds(150))
    context.undoRemoveHistory()
    model.highlightedIndex = 1
    model.historyLeaveDelay = 1
    model.removeHighlightedHistory()
    // Undo's own steps (0.05 s each) would have slid it back in by now.
    steps.advance(by: .milliseconds(200))
    XCTAssertTrue(isSlidOut(model, model.flatOptions[1]), "the new removal keeps it slid out")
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

  /// With an open page highlighted (its row offers ⌘ Duplicate), ⌘⌫ deletes the typed line: "removing" it from history
  /// would change nothing you could see, since an open page stays listed, and the line could never go in one go.
  func testCommandDeleteOnAnOpenPageDeletesTheTypedLine() {
    let model = makeModel()
    model.searchText = "git"
    // The result that leads to the open page (a page's own .tab row was never removable).
    let index = try! XCTUnwrap(model.flatOptions.firstIndex { option in
      guard case .historyItem(_, _?, _) = option.action else { return false }
      return option.title == "GitHub" && option.secondaryAction == .duplicate
    })
    model.highlightedIndex = index
    XCTAssertFalse(model.selectedOption!.isRemovablePage)
    let before = context.log.count
    XCTAssertFalse(model.removeHighlightedHistory(), "the field deletes the line")
    XCTAssertFalse(context.log.dropFirst(before).contains { $0.hasPrefix("removeHistory") }, "and the page's history stays")
    XCTAssertFalse(model.removePage(model.selectedOption!), "its ✕ closes it instead; removing would leave it listed")
    XCTAssertEqual(model.flatOptions[index].title, "GitHub")
  }

  /// Pressing Enter when nothing changed since the last rebuild skips a redundant `recompute()`, including when moving
  /// onto Search under an active Go-to autocomplete (Search keeps the exact typed text), while changing `openInSide`
  /// via `togglePin(.side)` still rebuilds before performing.
  func testChooseSkipsRedundantRecomputeWhenUnchanged() {
    let model = makeModel()
    model.searchText = "https://example.com"
    let beforeChoose = model.computeCount
    model.choose(at: 0)
    XCTAssertEqual(model.computeCount, beforeChoose, "choose(at:) should reuse up-to-date options")

    let searchModel = makeModel()
    searchModel.searchText = "git"
    searchModel.setAutocompleteSuggestion("github.com")
    let searchIdx = try! XCTUnwrap(searchModel.flatOptions.firstIndex {
      if case .search = $0.action { return true }
      return false
    })
    XCTAssertNotEqual(searchIdx, searchModel.highlightedIndex, "Go to github.com should lead above the Search row")
    searchModel.highlightedIndex = searchIdx
    let beforeAutocompleteChoose = searchModel.computeCount
    searchModel.choose(at: searchIdx)
    XCTAssertEqual(searchModel.computeCount, beforeAutocompleteChoose,
                   "moving onto Search under a Go-to autocomplete keeps the exact typed query without recomputing")
    XCTAssertEqual(lastAction, "createTab(https://www.google.com/search?q=git,side:false,last:false)")

    let sideModel = makeModel()
    sideModel.searchText = "https://example.com"
    sideModel.togglePin(.side)
    let beforeSideChoose = sideModel.computeCount
    sideModel.choose(at: 0)
    XCTAssertEqual(sideModel.computeCount, beforeSideChoose + 1,
                   "changing openInSide via toggleLock(.side) must rebuild before performing")
  }

  /// Updating both search text and autocomplete suggestion in one call (`NavigableField` typing) runs a single `recompute()`.
  func testSetSearchTextWithAutocompleteBatchesIntoSingleRecompute() {
    let model = makeModel()
    let c0 = model.computeCount

    model.setSearchText("git", autocompleteSuggestion: "github.com")
    XCTAssertEqual(model.computeCount, c0 + 1, "text + autocomplete transition should run one recompute")
    XCTAssertEqual(model.searchText, "git")
    XCTAssertEqual(model.currentAutocompleteSuggestion, "github.com")
    XCTAssertEqual(model.flatOptions.first?.title, "github.com")

    model.setSearchText("git", autocompleteSuggestion: "github.com")
    XCTAssertEqual(model.computeCount, c0 + 1, "identical text + autocomplete should not recompute")

    model.setSearchText("git", autocompleteSuggestion: nil)
    XCTAssertEqual(model.computeCount, c0 + 2, "autocomplete-only change should run one recompute")
    XCTAssertNil(model.currentAutocompleteSuggestion)

    model.setSearchText("gitx", autocompleteSuggestion: "gitx.dev")
    XCTAssertEqual(model.computeCount, c0 + 3, "simultaneous text + suggestion change should run one recompute")
    XCTAssertEqual(model.searchText, "gitx")
    XCTAssertEqual(model.currentAutocompleteSuggestion, "gitx.dev")

    model.setSearchText("/ ", autocompleteSuggestion: "something.com")
    XCTAssertEqual(model.computeCount, c0 + 4, "command-mode rewrite should run one recompute")
    XCTAssertEqual(model.filter, .command)
    XCTAssertEqual(model.searchText, "")
    XCTAssertNil(model.currentAutocompleteSuggestion)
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

  func testHistoryResultCountCountsPastPageLimitAndResetsOnEmptyOrModeChange() {
    // Anchor at local noon so subtracting up to 40 minutes stays inside the same calendar day in every timezone
    // (1_800_000_000 is exact midnight in PST).
    let base = Calendar.current.date(byAdding: .hour, value: 12,
                                     to: Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000)))!
    // 115 unique matching pages across 3 days plus 5 look-alike duplicates on day 0 and 10 non-matching pages.
    var visits: [HistoryVisitEntry] = []
    for i in 0..<115 {
      let dayOffset = Double(i / 40) * 86400
      visits.append(HistoryVisitEntry(url: URL(string: "https://match-\(i).example/")!, title: "Report \(i)",
                                      visitDate: base.addingTimeInterval(-dayOffset - Double(i % 40) * 60)))
    }
    for i in 0..<5 {
      visits.append(HistoryVisitEntry(url: URL(string: "https://match-\(i).example/dup")!, title: "Report \(i)",
                                      visitDate: base.addingTimeInterval(-Double(i) * 60 - 10)))
    }
    for i in 0..<10 {
      visits.append(HistoryVisitEntry(url: URL(string: "https://other-\(i).example/")!, title: "Other \(i)",
                                      visitDate: base.addingTimeInterval(-Double(i) * 30)))
    }
    context.visits = visits
    let model = makeModel(LazySearchRequest(filter: .history))
    XCTAssertEqual(model.historyResultCount, 0, "empty query reports 0")
    XCTAssertFalse(model.allMatchingHistoryFound)

    model.searchText = "report"
    XCTAssertEqual(model.flatOptions.count, LazySearchModel.historyPageSize)
    XCTAssertFalse(model.allMatchingHistoryFound)
    XCTAssertEqual(model.historyResultCount, 115, "counts all deduplicated matching rows past page limit")

    model.searchText = "   "
    XCTAssertEqual(model.historyResultCount, 0, "whitespace query resets count to 0")

    model.searchText = "report"
    XCTAssertEqual(model.historyResultCount, 115)
    model.filter = nil
    XCTAssertEqual(model.historyResultCount, 0, "leaving History resets count to 0")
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

private final class FakeEngineSuggestions: EngineSuggestionsFetching, @unchecked Sendable {
  let asked = LockedBox<[(query: String, engine: SearchEngine)]>([])
  func suggestions(for query: String, engine: SearchEngine) async throws -> [String] {
    asked.value.append((query, engine))
    return []
  }
  func suggestions(for query: String) async throws -> [String] {
    XCTFail("the bar names its engine")
    return []
  }
}

private final class FakeSuggestions: SearchSuggestionsFetching {
  let queries = LockedBox<[String]>([])
  func suggestions(for query: String) async throws -> [String] {
    queries.value.append(query)
    return ["\(query) suggestion"]
  }
}

@MainActor
private final class ControlledSuggestions: SearchSuggestionsFetching {
  private var pending: [String: CheckedContinuation<[String], Never>] = [:]
  private var waiting: [String: CheckedContinuation<Void, Never>] = [:]
  private(set) var queries: [String] = []

  func suggestions(for query: String) async throws -> [String] {
    queries.append(query)
    return await withTaskCancellationHandler {
      await withCheckedContinuation { cont in
        if Task.isCancelled {
          cont.resume(returning: [])
          waiting.removeValue(forKey: query)?.resume()
        } else {
          pending[query]?.resume(returning: [])
          pending[query] = cont
          waiting.removeValue(forKey: query)?.resume()
        }
      }
    } onCancel: {
      Task { @MainActor [weak self] in
        self?.pending.removeValue(forKey: query)?.resume(returning: [])
      }
    }
  }

  func waitForRequest(_ query: String) async {
    if pending[query] != nil { return }
    await withCheckedContinuation { waiting[query] = $0 }
  }

  func deliver(_ query: String, _ results: [String]) {
    pending.removeValue(forKey: query)?.resume(returning: results)
  }
}
