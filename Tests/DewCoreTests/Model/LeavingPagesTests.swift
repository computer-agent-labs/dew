import XCTest
@testable import DewCore

/// Pages asked before the person's action leaves them (`TabRuntime.askBeforeLeaving`): one question for the pages that
/// ask, and its answer is every page's.
@MainActor
final class LeavingPagesTests: XCTestCase {
  private final class Host: TabRuntimeHost {
    var questions: [LeaveQuestion] = []
    func ask(leaving question: LeaveQuestion) { questions.append(question) }
    var jobPages: Set<UUID> = []
    var isEnding = false
    func leavesWithoutAsking(_ tab: BrowserTab) -> Bool { jobPages.contains(tab.id) }
    var dialogs: [any JSDialogRequest] = []
    func present(jsDialog: any JSDialogRequest, for tab: BrowserTab?, asking browser: (any BrowserHandle)?) -> Bool {
      dialogs.append(jsDialog)
      return true
    }
  }

  private var engine: MockBrowserEngine!
  private var library: BrowserLibrary!
  private var ws: Workspace!
  private var actions: BrowserActions!
  private var runtime: TabRuntime!
  private var host: Host!
  /// What waits for the end of the turn (`LeavingPages.endOfTurn`): run by `endTurn()`.
  private var turnEnd: [@MainActor () -> Void] = []

  /// What `LeavingPages.shortlyAfter` waits to run: run by `later()`.
  private var shortly: [@MainActor () -> Void] = []

  private func later() {
    let work = shortly
    shortly = []
    for item in work { item() }
  }

  /// What waits for a page to answer (`LeavingPages.afterAnswerWait`): run by `waitOver()`.
  private var waits: [@MainActor () -> Void] = []

  private func waitOver() {
    let work = waits
    waits = []
    for item in work { item() }
  }

  private func endTurn() {
    let work = turnEnd
    turnEnd = []
    for item in work { item() }
  }

  override func setUp() async throws {
    engine = MockBrowserEngine(loadDuration: .zero)
    library = BrowserLibrary()
    ws = Workspace(title: "W")
    library.addToWorkspaces(ws)
    library.currentWorkspace = ws
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("leave-"))!),
                             effects: RecordingEffects())
    runtime = TabRuntime(engine: engine, library: library, actions: actions, preferences: actions.preferences, history: nil)
    host = Host()
    runtime.host = host
    runtime.pagesAsked.endOfTurn = { [unowned self] work in self.turnEnd.append(work) }
    runtime.pagesAsked.shortlyAfter = { [unowned self] work in self.shortly.append(work) }
    runtime.pagesAsked.afterAnswerWait = { [unowned self] work in self.waits.append(work) }
  }

  private func page(_ url: String, _ beforeUnload: MockBrowserHandle.BeforeUnload?) -> (tab: BrowserTab, handle: MockBrowserHandle) {
    let tab = actions.createTab(in: ws, url: URL(string: url)!, switchToTab: true)!
    runtime.ensureBrowser(for: tab)
    let handle = runtime.browser(for: tab) as! MockBrowserHandle
    handle.beforeUnload = beforeUnload
    return (tab, handle)
  }

  func testPagesThatDoNotAskLeaveAtOnceWithoutAQuestion() {
    let plain = page("https://plain.example/", nil)
    let lets = page("https://lets.example/", .leaves)
    let job = page("https://job.example/", .asks)
    host.jobPages = [job.tab.id]
    let unloaded = actions.createTab(in: ws, url: URL(string: "https://later.example/")!, switchToTab: false)!
    var went = 0
    runtime.askBeforeLeaving([plain.tab, job.tab, unloaded], .close) { went += 1 }
    XCTAssertEqual(went, 1, "no page could ask: the action goes ahead at once")
    runtime.askBeforeLeaving([plain.tab, lets.tab], .close) { went += 1 }
    endTurn()
    XCTAssertEqual(went, 2, "its page let go without asking")
    XCTAssertTrue(host.questions.isEmpty)
    XCTAssertEqual(plain.handle.beforeUnloadAsks, 0, "a page without a handler isn't asked")
    XCTAssertEqual(lets.handle.beforeUnloadAsks, 1)
    XCTAssertEqual(job.handle.beforeUnloadAsks, 0, "a job's page never asks")
  }

  func testPagesThatAskMakeOneQuestionAndItsAnswerIsEveryPages() {
    for leave in [false, true] {
      let docs = page("https://docs.example/", .asks)
      let mail = page("https://mail.example/", .asks)
      let lets = page("https://lets.example/", .leaves)
      host.questions = []
      var went = 0
      // A selection's pages moved one by one: one action each, in one turn.
      runtime.askBeforeLeaving([docs.tab, lets.tab], .move(toProfile: "Work")) { went += 1 }
      runtime.askBeforeLeaving([mail.tab], .move(toProfile: "Work")) { went += 1 }
      endTurn()
      XCTAssertEqual(went, 0, "waits for the person")
      XCTAssertEqual(host.questions.count, 1, "one question for the action")
      XCTAssertEqual(host.questions.first?.pages.map(\.id), [docs.tab.id, mail.tab.id], "the pages that asked, in order")
      XCTAssertEqual(host.questions.first?.action, .move(toProfile: "Work"))
      XCTAssertTrue(host.dialogs.isEmpty, "their dialogs are held for the question, not shown over the pages")

      host.questions.first?.answer(leave: leave)
      XCTAssertEqual(went, leave ? 2 : 0, leave ? "Leave: every action goes ahead" : "Stay: nothing happens")
      for asked in [docs, mail] { XCTAssertEqual(asked.handle.beforeUnloadDialogs.last?.response?.accept, leave) }
    }
  }

  func testAnActionRightAfterStayAsksAgainRatherThanLeaving() {
    let docs = page("https://docs.example/", .asks)
    let mail = page("https://mail.example/", .asks)
    // As the engine: each answer comes back a moment after the person's, and until then the page reports no handler.
    for asked in [docs, mail] { asked.handle.beforeUnloadAnswersLate = true }
    var went = 0
    runtime.askBeforeLeaving([docs.tab, mail.tab], .close) { went += 1 }
    endTurn()
    host.questions.first?.answer(leave: false)
    XCTAssertFalse(docs.handle.mayAskBeforeLeaving, "its answer is still on its way back")

    // Done again at once, before the answers came back.
    runtime.askBeforeLeaving([docs.tab, mail.tab], .close) { went += 10 }
    endTurn()
    XCTAssertEqual(went, 0, "the pages aren't left without a question")
    for asked in [docs, mail] { asked.handle.finishBeforeUnload() }
    later()
    XCTAssertEqual(host.questions.count, 2, "asked again once they could be")
    XCTAssertEqual(host.questions.last?.pages.map(\.id), [docs.tab.id, mail.tab.id], "in the action's order")
    host.questions.last?.answer(leave: true)
    XCTAssertEqual(went, 10)
  }

  func testAPageThatNeverAnswersCountsAsLeavingOnceTheWaitIsOver() {
    let hung = page("https://hung.example/", .hangs)
    let docs = page("https://docs.example/", .asks)
    var went = 0
    runtime.askBeforeLeaving([hung.tab, docs.tab], .close) { went += 1 }
    endTurn()
    XCTAssertTrue(host.questions.isEmpty, "waits for the page that hasn't answered")
    waitOver()
    XCTAssertEqual(host.questions.first?.pages.map(\.id), [docs.tab.id], "the page that asked, without the hung one")
    host.questions.first?.answer(leave: true)
    XCTAssertEqual(went, 1)

    // Alone, it holds nothing up past the wait: the action goes ahead without a question.
    runtime.askBeforeLeaving([hung.tab], .close) { went += 10 }
    endTurn()
    XCTAssertEqual(went, 1)
    waitOver()
    XCTAssertEqual(went, 11)
    XCTAssertEqual(host.questions.count, 1)
  }

  func testAQuestionTakenDownWhileDewQuitsDropsItsAction() {
    let docs = page("https://docs.example/", .asks)
    var went = 0, withdrawn = 0
    runtime.askBeforeLeaving([docs.tab], .move(toProfile: "Work")) { went += 1 }
    endTurn()
    host.questions.first?.onWithdrawn = { withdrawn += 1 }
    host.isEnding = true
    docs.handle.beforeUnloadDialogs.last?.simulateEngineCancel()
    XCTAssertEqual(withdrawn, 1, "the question goes with its page")
    XCTAssertEqual(went, 0, "quitting leaves the page where it was")
  }

  func testAnAgentsNavigationLeavesItsPageWithoutAskingAndNoOtherPage() async {
    let docs = page("https://docs.example/", .asks)
    let mail = page("https://mail.example/", .asks)
    var clock = Date()
    AgentNavigations.now = { clock }
    defer { AgentNavigations.now = Date.init }

    // An agent's `dew navigate` of docs: its page's question is answered Leave, nothing shows.
    AgentNavigations.mark(docs.handle)
    let agents = docs.handle.simulateJSDialog(.beforeUnload, message: "")
    XCTAssertEqual(agents.response?.accept, true)
    XCTAssertTrue(host.dialogs.isEmpty)

    // While an agent's command runs, the person's own reload of a page the agent didn't navigate still asks.
    await AgentInput.during {
      let persons = mail.handle.simulateJSDialog(.beforeUnload, message: "")
      XCTAssertTrue(host.dialogs.contains { $0 === persons }, "the person's page asks")
    }
    // The mark is used once: the person's next reload of docs asks too.
    let again = docs.handle.simulateJSDialog(.beforeUnload, message: "")
    XCTAssertTrue(host.dialogs.contains { $0 === again })
    // Nor does it outlast its moment.
    AgentNavigations.mark(docs.handle)
    clock = clock.addingTimeInterval(3)
    let late = docs.handle.simulateJSDialog(.beforeUnload, message: "")
    XCTAssertTrue(host.dialogs.contains { $0 === late })

    // An agent's own action (Done, a move) goes ahead without asking.
    var went = 0
    await AgentInput.during { runtime.askBeforeLeaving([mail.tab], .close) { went += 1 } }
    XCTAssertEqual(went, 1)
    XCTAssertEqual(mail.handle.beforeUnloadAsks, 0)
  }

  func testAPageOwnLeaveSiteStillShowsOverThePage() {
    let docs = page("https://docs.example/", .asks)
    let reload = docs.handle.simulateJSDialog(.beforeUnload, message: "")
    XCTAssertTrue(host.dialogs.contains { $0 === reload }, "a reload's or a link's question: its card over the page")
    XCTAssertTrue(host.questions.isEmpty)
  }

  func testAnotherActionOnAPageBeingAskedWaitsForTheQuestion() {
    let docs = page("https://docs.example/", .asks)
    var went = 0
    runtime.askBeforeLeaving([docs.tab], .close) { went += 1 }
    endTurn()
    runtime.askBeforeLeaving([docs.tab], .close) { went += 10 }
    endTurn()
    XCTAssertEqual(host.questions.count, 1)
    XCTAssertEqual(docs.handle.beforeUnloadAsks, 1)
    host.questions.first?.answer(leave: true)
    XCTAssertEqual(went, 1, "only the first action, once")
  }

  func testAQuestionWhosePagesStoppedAskingGoesAndTheActionGoesAhead() {
    let docs = page("https://docs.example/", .asks)
    var went = 0, withdrawn = 0
    runtime.askBeforeLeaving([docs.tab], .close) { went += 1 }
    endTurn()
    host.questions.first?.onWithdrawn = { withdrawn += 1 }
    docs.handle.beforeUnloadDialogs.last?.simulateEngineCancel()
    XCTAssertEqual(withdrawn, 1, "the page went to another site by itself: the question goes")
    XCTAssertEqual(went, 1)
  }
}
