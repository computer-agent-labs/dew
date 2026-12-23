import XCTest
@testable import DewCore

/// The Tips engine, driven by scripts of events with the time passed in.
final class HintEngineTests: XCTestCase {
  // MARK: - Harness

  /// An engine and a clock: `at(_:)` moves the clock on by seconds and sends an event.
  struct Rig {
    var engine: HintEngine
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    var context = HintContext(stats: [.pagesInWorkspace: 30, .clearablePagesInWorkspace: 30,
                                      .workspaces: 1, .windowWidth: 1400],
                              flags: [.dewAgentOn, .askDewOn, .regularWorkspace, .globalSearchReady, .splitClosed,
                                      .sidebarFooterFree, .previewsOn, .agentQuestionWaiting, .activePageClearable],
                              visibleAnchors: Set(HintAnchorID.allCases))
    var log: [HintEffect] = []

    /// `nets`: the crucial hints' safety nets (`HintDefinition.byUse`) are on. Off for the tests that aren't about
    /// them, so that using Dew for a while offers nothing by itself.
    init(ledger: HintLedger = HintLedger(), pacing: HintPacing = HintPacing(), nets: Bool = false) {
      var pacing = pacing
      if !nets { pacing.safetyNets = false }
      var utc = Calendar(identifier: .gregorian)
      utc.timeZone = TimeZone(secondsFromGMT: 0)!
      engine = HintEngine(ledger: ledger, pacing: pacing, calendar: utc)
    }

    /// A card the engine asked for that no test has looked at yet (it may come with any event, once things settle).
    var offer: HintPresentation?

    @discardableResult
    mutating func send(_ event: HintEvent, after seconds: TimeInterval = 0) -> [HintEffect] {
      now += seconds
      let effects = engine.handle(event, context: context, now: now)
      log += effects
      for effect in effects {
        if case .present(let presentation) = effect { offer = presentation }
        if case .withdraw = effect { offer = nil }
      }
      return effects
    }

    /// Uses Dew for `seconds` (something every minute), so active time passes.
    /// Back from another app, and a New Page right after: the moment for "Lazy Search from anywhere".
    mutating func comeBackAndOpenANewPage(after seconds: TimeInterval = 5) {
      send(.signal(.cameBackToDew), after: seconds)
      send(.signal(.newPageOpened), after: 2)
    }

    mutating func use(_ seconds: TimeInterval) {
      var left = seconds
      while left > 0 {
        let step = min(60, left)
        send(.activity, after: step)
        left -= step
      }
    }

    /// A profile past setup with no tour, used long enough that a hint may show.
    static func settled(pacing: HintPacing = HintPacing(), nets: Bool = false) -> Rig {
      var rig = Rig(pacing: pacing, nets: nets)
      rig.send(.launched(ordinary: true))
      rig.send(.setupFinished(cohort: .fresh, tour: false))
      rig.use(31 * 60)
      return rig
    }

    /// Sends the wake the engine asked for, and returns what it then wants shown.
    mutating func wake(after seconds: TimeInterval = 1.5) -> HintPresentation? {
      send(.wake, after: seconds)
      defer { offer = nil }
      return offer
    }

    /// Three ✓ clicks: the Done key's hint is due.
    mutating func threeDones() { for _ in 0..<3 { send(.signal(.doneByPointer), after: 2) } }

    /// The hint shows and is acknowledged as on screen.
    @discardableResult
    mutating func show() -> HintPresentation? {
      guard let presentation = wake() else { return nil }
      send(.presented(token: presentation.token))
      return presentation
    }
  }

  private func presents(_ effects: [HintEffect]) -> [HintID] {
    effects.compactMap { if case .present(let p) = $0 { return p.hint } else { return nil } }
  }

  // MARK: - Triggers

  func testThreePointerDonesOfferTheDoneKey() {
    var rig = Rig.settled()
    rig.send(.signal(.doneByPointer), after: 2)
    rig.send(.signal(.doneByPointer), after: 2)
    XCTAssertEqual(rig.engine.openChances, [])
    let effects = rig.send(.signal(.doneByPointer), after: 2)
    XCTAssertEqual(rig.engine.openChances, [.doneKey])
    XCTAssertTrue(effects.contains(.wake(after: 1.5)), "it waits for things to settle")
    XCTAssertEqual(rig.wake()?.hint, .doneKey)
  }

  func testNothingShowsBeforeTheSettleDelay() {
    var rig = Rig.settled()
    rig.threeDones()
    XCTAssertNil(rig.wake(after: 0.5))
    XCTAssertEqual(rig.wake(after: 1.0)?.hint, .doneKey)
  }

  func testDoingTheThingRetiresAHintThatNeverShowed() {
    var rig = Rig.settled()
    rig.send(.signal(.doneByKey), after: 1)
    rig.send(.signal(.doneByKey), after: 1)
    XCTAssertEqual(rig.engine.ledger.records["done-key"]?.retired, .mastered)
    rig.threeDones()
    XCTAssertNil(rig.wake())
    XCTAssertEqual(rig.engine.ledger.stats.outcomes["done-key"]?["masteredUnshown"], 1)
  }

  func testMasteryNeedsItsCount() {
    var rig = Rig.settled()
    rig.send(.signal(.doneByKey), after: 1)
    XCTAssertNil(rig.engine.ledger.records["done-key"]?.retired, "once could be an accident")
  }

  func testFlippingBetweenTwoPagesOffersSplitThenRecentPages() {
    var rig = Rig.settled()
    for i in 0..<5 { rig.send(.pageSwitched(page: i % 2, via: .key), after: 5) }
    XCTAssertEqual(rig.engine.ledger.totals["flipBetweenTwoPages"], 1)
    XCTAssertEqual(rig.engine.openChances, [.recentPages, .split])
    XCTAssertEqual(rig.wake()?.hint, .split, "Split (priority 4) beats Recent Pages (priority 3) when Split was not practiced")
    rig.send(.signal(.sideOpened), after: 5)
    XCTAssertEqual(rig.engine.ledger.records["split"]?.retired, .mastered)
    // Once Split is mastered, flipping between two pages offers Recent Pages.
    for i in 0..<5 { rig.send(.pageSwitched(page: i % 2, via: .key), after: 5) }
    XCTAssertEqual(rig.wake()?.hint, .recentPages)
    rig.send(.signal(.recentPagesOpened), after: 5)
    XCTAssertEqual(rig.engine.ledger.records["recent-pages"]?.retired, .mastered)
  }

  func testThreePagesInTurnAreNotAFlip() {
    var rig = Rig.settled()
    for i in 0..<9 { rig.send(.pageSwitched(page: i % 3, via: .key), after: 5) }
    XCTAssertNil(rig.engine.ledger.totals["flipBetweenTwoPages"])
  }

  func testAnUnknownStatNeverHolds() {
    var rig = Rig.settled()
    rig.context.stats = [:]
    for page in 0..<8 { rig.send(.pageSwitched(page: page, via: .pointer), after: 3) }
    rig.send(.signal(.pageOpened))
    XCTAssertEqual(rig.engine.openChances, [])
  }

  func testCheatSheetAfterSixDifferentKeys() {
    var rig = Rig.settled()
    for _ in 0..<5 { rig.send(.activity, after: 86_400) }
    rig.use(60)
    for (i, id) in ["a", "b", "c", "d", "e"].enumerated() {
      rig.send(.command(CommandID(id), via: .key), after: Double(i + 1))
    }
    XCTAssertEqual(rig.engine.openChances, [])
    rig.send(.command(CommandID("a"), via: .key), after: 1)
    XCTAssertEqual(rig.engine.openChances, [], "the same key twice is one key")
    rig.send(.command(CommandID("f"), via: .key), after: 1)
    XCTAssertEqual(rig.engine.openChances, [.cheatSheet])
    rig.send(.signal(.cheatSheetOpened), after: 1)
    XCTAssertEqual(rig.engine.ledger.records["cheat-sheet"]?.retired, .mastered)
  }

  // MARK: - Quiet moments

  func testEveryBusyReasonHoldsAHintBack() {
    let reasons: [HintBusy] = [.typing, .pointer, .modal, .focusMode, .miniWindow, .privatePage, .media, .inactive, .agent, .attention,
                               .resizing]
    for reason in reasons {
      var rig = Rig.settled()
      rig.context.busy = reason
      rig.threeDones()
      XCTAssertNil(rig.wake(), "\(reason) must hold the hint back")
      rig.context.busy = []
      XCTAssertEqual(rig.wake(after: 5)?.hint, .doneKey, "and it shows once \(reason) is over")
    }
  }

  func testAChanceIsGoneAfterTwoMinutes() {
    var rig = Rig.settled()
    rig.context.busy = .typing
    rig.threeDones()
    for _ in 0..<30 { XCTAssertNil(rig.wake(after: 5)) }
    rig.context.busy = []
    XCTAssertNil(rig.wake(after: 5), "never carried over to a later moment")
    XCTAssertEqual(rig.engine.openChances, [])
  }

  /// Hints never time out: its moment passing hides one, never retires it. Seen, it may come back at its next moment
  /// two hours on.
  func testTypingHidesACardWithoutRetiringItForTwoHours() {
    var pacing = HintPacing()
    pacing.gaps = [0, 0, 0, 0, 0]
    var rig = toured(pacing: pacing)
    rig.send(.signal(.pageOpened), after: 5)
    let shown = rig.show()!
    XCTAssertEqual(shown.hint, .sidebarCreate)
    rig.use(10)
    rig.context.busy = .typing
    let effects = rig.send(.contextChanged)
    XCTAssertTrue(effects.contains(.withdraw(token: shown.token, mastered: false)))
    let record = rig.engine.ledger.records["sidebar-create"]
    XCTAssertNil(record?.retired)
    XCTAssertEqual(record?.notBefore, rig.now.addingTimeInterval(2 * 3600), "back no sooner than two hours")
    XCTAssertNil(rig.engine.visibleHint)
    rig.context.busy = []
    rig.use(3600)
    rig.send(.signal(.pageOpened), after: 5)
    XCTAssertNil(rig.wake(), "an hour on: not yet")
    rig.use(3600)
    rig.send(.signal(.pageOpened), after: 5)
    XCTAssertEqual(rig.wake()?.hint, .sidebarCreate, "two hours on, at its next moment")
  }

  /// The strip covers nothing: it stays through typing, a video and Dew leaving the front, and gives way to the rest
  /// (a modal or Lazy Search, an agent, a mini-window with the keys, focus mode) as a card does.
  func testTheFooterStripStaysThroughTypingAVideoAndDewAwayOnly() {
    for other in [HintBusy.modal, .agent, .miniWindow, .focusMode, .privatePage, .attention] {
      var rig = Rig.settled()
      rig.threeDones()
      let shown = rig.show()!
      rig.use(10)
      rig.context.busy = [.typing, .media, .inactive]
      XCTAssertFalse(rig.send(.contextChanged).contains(.withdraw(token: shown.token, mastered: false)))
      XCTAssertEqual(rig.engine.visibleHint, .doneKey)
      rig.context.busy = [.typing, other]
      XCTAssertTrue(rig.send(.contextChanged).contains(.withdraw(token: shown.token, mastered: false)), "\(other)")
    }
  }

  func testAClickOrAResizeDoesNotTakeACardDown() {
    for reason in [HintBusy.pointer, .resizing] {
      var rig = Rig.settled()
      rig.threeDones()
      rig.show()
      rig.context.busy = reason
      XCTAssertEqual(rig.send(.contextChanged).filter { if case .withdraw = $0 { return true } else { return false } }, [])
      XCTAssertEqual(rig.engine.visibleHint, .doneKey)
    }
  }

  func testACardTakenDownAtOnceNeverCounted() {
    var rig = Rig.settled()
    rig.threeDones()
    rig.show()
    rig.context.busy = .focusMode
    rig.send(.contextChanged, after: 1)
    XCTAssertEqual(rig.engine.ledger.impressions, [])
    XCTAssertEqual(rig.engine.ledger.records["done-key"]?.shows, 0)
  }

  /// Knocked down before it could be seen: as if it never showed, back in half an hour, however often.
  func testAHintKnockedDownTooSoonNeverCounts() {
    var pacing = HintPacing()
    pacing.gaps = [0, 0, 0, 0, 0]
    var rig = Rig.settled(pacing: pacing)
    for round in 1...4 {
      rig.context.busy = []
      rig.threeDones()
      XCTAssertNotNil(rig.show(), "round \(round)")
      rig.context.busy = .focusMode
      rig.send(.contextChanged, after: 1)
      XCTAssertEqual(rig.engine.ledger.impressions, [], "round \(round)")
      // Not for half an hour.
      rig.context.busy = []
      rig.threeDones()
      XCTAssertNil(rig.wake(), "round \(round): it doesn't pop straight back")
      rig.send(.launched(ordinary: true), after: 31 * 60); rig.use(180)
    }
    XCTAssertNil(rig.engine.ledger.records["done-key"]?.retired)
  }

  func testAHintWaitsForItsControl() {
    var rig = Rig.settled()
    rig.send(.signal(.agentsHubOpened))
    rig.context.stats[.workspaces] = 3
    rig.context.visibleAnchors = []
    rig.send(.signal(.workspaceCreated), after: 3)
    XCTAssertEqual(rig.engine.openChances, [.overview])
    XCTAssertNil(rig.wake(after: 5), "the sidebar is hidden: it never opens it")
    rig.context.visibleAnchors = [.allWorkspacesButton]
    rig.send(.contextChanged, after: 1)
    XCTAssertEqual(rig.wake()?.hint, .overview)
  }

  // MARK: - Pacing

  func testNoHintInTheFirstMinutesAfterSetup() {
    var rig = Rig()
    rig.send(.launched(ordinary: true))
    rig.send(.setupFinished(cohort: .fresh, tour: false))
    rig.use(3 * 60)
    rig.threeDones()
    XCTAssertNil(rig.wake())
    rig.use(3 * 60)
    rig.threeDones()
    XCTAssertEqual(rig.wake()?.hint, .doneKey, "five minutes of use on")
  }

  func testNoHintBeforeSetupIsFinished() {
    var rig = Rig()
    rig.send(.launched(ordinary: true))
    rig.use(40 * 60)
    rig.threeDones()
    XCTAssertNil(rig.wake())
  }

  func testNoHintInTheFirstTwoMinutesAfterLaunch() {
    var rig = Rig.settled()
    rig.send(.launched(ordinary: true), after: 3600)
    rig.threeDones()
    XCTAssertNil(rig.wake())
    rig.use(120)
    rig.threeDones()
    XCTAssertEqual(rig.wake()?.hint, .doneKey)
  }

  func testTwoActiveHoursBetweenHints() {
    var rig = Rig.settled()
    rig.threeDones()
    let first = rig.show()!
    rig.send(.ended(token: first.token, .gotIt, visibleFor: 5), after: 5)
    rig.context.stats[.workspaces] = 3
    rig.send(.signal(.workspaceCreated), after: 3)
    XCTAssertNil(rig.wake(), "too soon after the last one")
    rig.use(2 * 3600)
    rig.send(.signal(.workspaceCreated), after: 3)
    XCTAssertEqual(rig.wake()?.hint, .overview)
  }

  func testTimeAwayIsNotActiveTime() {
    var rig = Rig.settled()
    rig.threeDones()
    let first = rig.show()!
    rig.send(.ended(token: first.token, .gotIt, visibleFor: 5), after: 5)
    // A night's sleep, then two minutes of use.
    rig.send(.activity, after: 10 * 3600)
    rig.use(3 * 60)
    rig.context.stats[.workspaces] = 3
    rig.send(.signal(.workspaceCreated), after: 3)
    XCTAssertNil(rig.wake(), "ten hours away aren't two hours of use")
  }

  func testAClockSetBackCountsNoTime() {
    var rig = Rig.settled()
    let before = rig.engine.ledger.activeSeconds
    rig.send(.activity, after: -5000)
    XCTAssertEqual(rig.engine.ledger.activeSeconds, before)
    rig.send(.activity, after: 30)
    XCTAssertEqual(rig.engine.ledger.activeSeconds, before + 30)
  }

  func testAtMostFourADay() {
    var pacing = HintPacing()
    pacing.gaps = [0, 0, 0, 0, 0]
    var rig = Rig.settled(pacing: pacing)
    // Per-command hints make an endless supply.
    func tryOne(_ rig: inout Rig, _ n: Int) -> Bool {
      for _ in 0..<3 { rig.send(.shortcutChance(CommandID("c\(n)"), classic: false), after: 2) }
      guard let card = rig.show() else { return false }
      rig.send(.ended(token: card.token, .gotIt, visibleFor: 5), after: 5)
      return true
    }
    for n in 1...4 { XCTAssertTrue(tryOne(&rig, n), "\(n)") }
    XCTAssertFalse(tryOne(&rig, 5), "a fifth one the same day")
    rig.send(.activity, after: 86_400)
    rig.use(180)
    XCTAssertTrue(tryOne(&rig, 6), "the day after")
  }

  func testThreeUnreadHintsDoubleTheGap() {
    var pacing = HintPacing()
    pacing.perDay = 10
    var rig = Rig.settled(pacing: pacing)
    for n in 0..<3 {
      for _ in 0..<3 { rig.send(.shortcutChance(CommandID("c\(n)"), classic: false), after: 2) }
      let card = rig.show()!
      rig.send(.ended(token: card.token, .withdrawn, visibleFor: 12), after: 12)
      rig.use(10 * 60)
    }
    XCTAssertEqual(rig.engine.ledger.backoff, 1, "three hidden after they were seen")
    for _ in 0..<3 { rig.send(.shortcutChance(CommandID("x"), classic: false), after: 2) }
    XCTAssertNil(rig.wake(), "ten minutes are no longer enough")
    rig.use(10 * 60)
    for _ in 0..<3 { rig.send(.shortcutChance(CommandID("x"), classic: false), after: 2) }
    XCTAssertEqual(rig.wake()?.hint, .shortcut)
  }

  func testAHintThatWorkedResetsTheGap() {
    var rig = Rig.settled()
    var ledger = rig.engine.ledger
    ledger.backoff = 3
    rig.engine = HintEngine(ledger: ledger, pacing: rig.engine.pacing)
    rig.threeDones()
    let card = rig.show()!
    rig.send(.ended(token: card.token, .withdrawn, visibleFor: 12), after: 12)
    rig.send(.signal(.doneByKey), after: 60)
    rig.send(.signal(.doneByKey), after: 5)
    XCTAssertEqual(rig.engine.ledger.backoff, 0)
    XCTAssertEqual(rig.engine.ledger.stats.outcomes["done-key"]?["masteredAfterShown"], 1)
  }

  // MARK: - Endings

  func testGotItRetires() {
    var rig = Rig.settled()
    rig.threeDones()
    let card = rig.show()!
    rig.send(.ended(token: card.token, .gotIt, visibleFor: 4), after: 4)
    XCTAssertEqual(rig.engine.ledger.records["done-key"]?.retired, .gotIt)
    XCTAssertNil(rig.engine.visibleHint)
  }

  func testLaterComesBackAfterADayThenThreeThenRetires() {
    var pacing = HintPacing()
    pacing.gaps = [0, 0, 0, 0, 0]; pacing.perDay = 50
    var rig = Rig.settled(pacing: pacing)
    func later(_ rig: inout Rig) -> Bool {
      rig.threeDones()
      guard let card = rig.show() else { return false }
      rig.send(.ended(token: card.token, .later, visibleFor: 4), after: 4)
      return true
    }
    XCTAssertTrue(later(&rig))
    rig.send(.launched(ordinary: true), after: 12 * 3600); rig.use(180)
    XCTAssertFalse(later(&rig), "half a day: too soon")
    rig.send(.launched(ordinary: true), after: 12 * 3600 + 60); rig.use(180)
    XCTAssertTrue(later(&rig), "a day: back")
    rig.send(.launched(ordinary: true), after: 2 * 86_400); rig.use(180)
    XCTAssertFalse(later(&rig))
    rig.send(.launched(ordinary: true), after: 86_400 + 60); rig.use(180)
    XCTAssertTrue(later(&rig))
    XCTAssertEqual(rig.engine.ledger.records["done-key"]?.retired, .later, "a third Later means no")
  }

  /// Its moment passing only hides a hint; only a dismissal retires one.
  func testAHintHiddenAnyNumberOfTimesNeverRetires() {
    var pacing = HintPacing()
    pacing.gaps = [0, 0, 0, 0, 0]; pacing.perDay = 50
    var rig = Rig.settled(pacing: pacing)
    for time in 1...5 {
      rig.threeDones()
      guard let card = rig.show() else { return XCTFail("\(time): it didn't come back") }
      rig.send(.ended(token: card.token, .withdrawn, visibleFor: 12), after: 12)
      XCTAssertNil(rig.engine.ledger.records["done-key"]?.retired, "\(time)")
      rig.threeDones()
      XCTAssertNil(rig.wake(), "\(time): not straight back")
      rig.send(.launched(ordinary: true), after: 2 * 3600 + 60); rig.use(180)
    }
  }

  /// The gap counts from when a hint leaves: one that stayed up a while doesn't let the next come at once.
  func testTheGapCountsFromWhenAHintLeaves() {
    var rig = Rig.settled()
    rig.threeDones()
    let card = rig.show()!
    rig.use(15 * 60)
    rig.send(.ended(token: card.token, .gotIt, visibleFor: 15 * 60), after: 1)
    for _ in 0..<3 { rig.send(.shortcutChance(CommandID("x"), classic: false), after: 2) }
    XCTAssertNil(rig.wake(), "fifteen minutes up isn't the gap")
    rig.use(10 * 60)
    for _ in 0..<3 { rig.send(.shortcutChance(CommandID("x"), classic: false), after: 2) }
    XCTAssertEqual(rig.wake()?.hint, .shortcut, "ten minutes after it left")
  }

  func testDoingItWhileTheCardIsUpSendsItHome() {
    var rig = Rig.settled()
    rig.threeDones()
    let card = rig.show()!
    rig.send(.signal(.doneByKey), after: 3)
    let effects = rig.send(.signal(.doneByKey), after: 3)
    XCTAssertTrue(effects.contains(.withdraw(token: card.token, mastered: true)))
    XCTAssertEqual(rig.engine.ledger.records["done-key"]?.retired, .mastered)
  }

  func testAStaleTokenIsIgnored() {
    var rig = Rig.settled()
    rig.threeDones()
    let card = rig.show()!
    rig.send(.ended(token: card.token + 7, .gotIt, visibleFor: 4))
    XCTAssertEqual(rig.engine.visibleHint, .doneKey)
    XCTAssertNil(rig.engine.ledger.records["done-key"]?.retired)
  }

  func testACardThatCouldNotShowCostsNothing() {
    var rig = Rig.settled()
    rig.threeDones()
    let card = rig.wake()!
    rig.send(.notPresented(token: card.token))
    XCTAssertNil(rig.engine.visibleHint)
    XCTAssertEqual(rig.engine.ledger.impressions, [])
    XCTAssertNil(rig.engine.ledger.records["done-key"]?.retired)
  }

  func testOneCardAtATimeAndTheHigherPriorityFirst() {
    var rig = Rig.settled()
    rig.send(.signal(.sidebarCreateOpened))
    rig.context.flags = [.regularWorkspace]
    rig.context.stats[.pageListOverflows] = 1
    rig.send(.signal(.pageOpened), after: 1)          // clear (priority 2)
    rig.threeDones()                                  // done-key (priority 3)
    XCTAssertEqual(Set(rig.engine.openChances), [.doneKey, .clear])
    // Clear was first to wait; the Done key outranks it only among chances not yet picked.
    let first = rig.show()!
    XCTAssertEqual(first.hint, .clear)
    XCTAssertEqual(presents(rig.send(.wake, after: 2)), [], "never two at once")
  }

  // MARK: - Settings

  func testTipsOffShowsNothingButStillLearns() {
    var rig = Rig.settled()
    rig.context.tipsOn = false
    rig.threeDones()
    XCTAssertNil(rig.wake())
    rig.send(.signal(.doneByKey)); rig.send(.signal(.doneByKey))
    XCTAssertEqual(rig.engine.ledger.records["done-key"]?.retired, .mastered, "turning Tips back on won't teach what's known")
  }

  func testTurningTipsOffTakesTheCardDown() {
    var rig = Rig.settled()
    rig.threeDones()
    let card = rig.show()!
    rig.context.tipsOn = false
    XCTAssertTrue(rig.send(.contextChanged, after: 5).contains(.withdraw(token: card.token, mastered: false)))
  }

  func testReduceHintsDropsShortcutNudgesAndHalvesTheDay() {
    var pacing = HintPacing()
    pacing.gaps = [0, 0, 0, 0, 0]
    var rig = Rig.settled(pacing: pacing)
    rig.context.reduceHints = true
    for _ in 0..<3 { rig.send(.shortcutChance(.lazySearch, classic: false), after: 2) }
    XCTAssertNil(rig.wake(after: 5), "no shortcut nudges under Reduce hints")
    rig.threeDones()
    let card = rig.show()!
    rig.send(.ended(token: card.token, .gotIt, visibleFor: 5), after: 5)
    for i in 0..<5 { rig.send(.pageSwitched(page: i % 2, via: .key), after: 5) }
    let second = rig.show()!
    XCTAssertEqual(second.hint, .split)
    rig.send(.ended(token: second.token, .gotIt, visibleFor: 5), after: 5)
    rig.send(.signal(.pageSavedToShelves), after: 3)
    XCTAssertNil(rig.wake(), "two a day")
  }

  func testResetStartsOverWithoutPoppingAnything() {
    var rig = Rig.settled()
    rig.threeDones()
    let card = rig.show()!
    rig.send(.ended(token: card.token, .gotIt, visibleFor: 5), after: 5)
    rig.send(.reset)
    XCTAssertEqual(rig.engine.ledger.records, [:])
    XCTAssertEqual(rig.engine.ledger.totals, [:])
    XCTAssertEqual(rig.engine.ledger.impressions.count, 1, "the pacing is kept")
    rig.threeDones()
    XCTAssertNil(rig.wake(), "still two active hours from the last hint")
    rig.use(2 * 3600)
    rig.threeDones()
    XCTAssertEqual(rig.wake()?.hint, .doneKey, "and then it's taught again")
  }

  // MARK: - Shortcut nudges

  func testShortcutNudgeAfterThreeChancesNamesItsCommand() {
    var rig = Rig.settled()
    rig.send(.shortcutChance(.lazySearch, classic: false), after: 2)
    rig.send(.shortcutChance(.lazySearch, classic: false), after: 2)
    XCTAssertEqual(rig.engine.openChances, [])
    rig.send(.shortcutChance(.lazySearch, classic: false), after: 2)
    let card = rig.wake()
    XCTAssertEqual(card?.hint, .shortcut)
    XCTAssertEqual(card?.command, .lazySearch)
  }

  func testUsingTheKeyTwiceRetiresThatCommandsNudgeOnly() {
    var rig = Rig.settled()
    for _ in 0..<3 { rig.send(.shortcutChance(.lazySearch, classic: false), after: 2) }
    rig.send(.command(.lazySearch, via: .key), after: 1)
    rig.send(.command(.lazySearch, via: .key), after: 1)
    XCTAssertEqual(rig.engine.ledger.shortcuts["shortcut:lazySearch"]?.retired, .mastered)
    XCTAssertNil(rig.wake())
    for _ in 0..<3 { rig.send(.shortcutChance(.focusMode, classic: false), after: 2) }
    XCTAssertEqual(rig.wake()?.command, .focusMode)
  }

  func testGotItOnAShortcutNudgeIsPerCommand() {
    var pacing = HintPacing()
    pacing.gaps = [0, 0, 0, 0, 0]
    var rig = Rig.settled(pacing: pacing)
    for _ in 0..<3 { rig.send(.shortcutChance(.lazySearch, classic: false), after: 2) }
    let card = rig.show()!
    rig.send(.ended(token: card.token, .gotIt, visibleFor: 5), after: 5)
    XCTAssertEqual(rig.engine.ledger.shortcuts["shortcut:lazySearch"]?.retired, .gotIt)
    XCTAssertNil(rig.engine.ledger.records["shortcut"], "the hint itself lives on for other commands")
    for _ in 0..<3 { rig.send(.shortcutChance(.focusMode, classic: true), after: 2) }
    XCTAssertEqual(rig.wake()?.hint, .dewWay)
  }

  /// Someone who already uses a command's key, before any chance to be told about it: the two uses count, and opening
  /// the panel by pointer later teaches them nothing they know.
  func testKeyUsesBeforeTheFirstChanceCount() {
    var rig = Rig.settled()
    rig.send(.command(.lazySearch, via: .key), after: 1)
    rig.send(.command(.lazySearch, via: .key), after: 1)
    XCTAssertEqual(rig.engine.ledger.shortcuts["shortcut:lazySearch"]?.retired, .mastered)
    XCTAssertEqual(rig.engine.ledger.shortcuts["dew-way:lazySearch"]?.retired, .mastered, "they know the Dew way too")
    for _ in 0..<3 { rig.send(.shortcutChance(.lazySearch, classic: false), after: 2) }
    for _ in 0..<3 { rig.send(.shortcutChance(.lazySearch, classic: true), after: 2) }
    XCTAssertEqual(rig.engine.openChances, [])
    XCTAssertNil(rig.wake())
    // One use isn't knowing it yet.
    rig.send(.command(.focusMode, via: .key), after: 1)
    for _ in 0..<3 { rig.send(.shortcutChance(.focusMode, classic: false), after: 2) }
    XCTAssertEqual(rig.wake()?.command, .focusMode)
  }

  /// Only so many per-command records are kept: a key use or two goes before a record that was given a chance or
  /// retired.
  func testPerCommandRecordsAreCappedAndTheLeastToldGoFirst() {
    var pacing = HintPacing()
    pacing.shortcutRecords = 4
    var rig = Rig.settled(pacing: pacing)
    rig.send(.shortcutChance(.lazySearch, classic: false), after: 2)
    for id in ["a", "b", "c", "d", "e"] { rig.send(.command(CommandID(id), via: .key), after: 1) }
    XCTAssertEqual(rig.engine.ledger.shortcuts.count, 4)
    XCTAssertEqual(rig.engine.ledger.shortcuts["shortcut:lazySearch"]?.chances.count, 1, "the command with a chance stays")
  }

  /// ⌘Z where Dew has Z: a key, so it counts towards knowing shortcuts, but using it again never retires the hint
  /// that teaches Z.
  func testAClassicKeyNeverRetiresTheDewWay() {
    var rig = Rig.settled()
    for _ in 0..<3 {
      rig.send(.command(.focusMode, via: .classicKey), after: 2)
      rig.send(.shortcutChance(.focusMode, classic: true))
    }
    XCTAssertNil(rig.engine.ledger.shortcuts["dew-way:focusMode"]?.retired)
    XCTAssertEqual(rig.engine.ledger.keyCommands, ["focusMode"])
    XCTAssertEqual(rig.wake()?.hint, .dewWay)
    rig.send(.command(.focusMode, via: .key), after: 1)
    rig.send(.command(.focusMode, via: .key), after: 1)
    XCTAssertEqual(rig.engine.ledger.shortcuts["dew-way:focusMode"]?.retired, .mastered, "the Dew key, twice")
  }

  /// Running a command isn't doing what it's for (the cheat sheet's toggle may close it, Tidy may fail): only the
  /// signal sent where it succeeded retires a hint.
  func testRunningACommandAloneRetiresNothing() {
    var rig = Rig.settled()
    rig.send(.command(.toggleCheatSheet, via: .key), after: 1)
    rig.send(.command(.tidyWorkspace, via: .pointer), after: 1)
    XCTAssertNil(rig.engine.ledger.records["cheat-sheet"]?.retired)
    XCTAssertNil(rig.engine.ledger.records["tidy"]?.retired)
    rig.send(.signal(.tidyUsed), after: 1)
    XCTAssertEqual(rig.engine.ledger.records["tidy"]?.retired, .mastered)
  }

  func testOldChancesFallOutOfTheWeek() {
    var rig = Rig.settled()
    rig.send(.shortcutChance(.lazySearch, classic: false), after: 2)
    rig.send(.shortcutChance(.lazySearch, classic: false), after: 2)
    rig.send(.shortcutChance(.lazySearch, classic: false), after: 8 * 86_400)
    XCTAssertEqual(rig.engine.openChances, [])
  }

  // MARK: - The tour

  func testSetupStartsTheTourAndStepsFollowWhatThePersonDoes() {
    var rig = Rig()
    rig.send(.launched(ordinary: true))
    var effects = rig.send(.setupFinished(cohort: .imported, tour: true))
    XCTAssertTrue(effects.contains(.tour(.show(.sidebar, cohort: .imported, resumed: false))), "sidebar sections come first")
    effects = rig.send(.tourStepDone(.done, performed: true), after: 5)
    XCTAssertFalse(effects.contains { if case .tour = $0 { return true } else { return false } }, "not this step's action")
    let order: [TourStep] = [.sidebar, .lazySearch, .done, .workspaceRow, .workspaces, .split, .askDew, .dewAgentSetup, .finale]
    XCTAssertEqual(TourStep.allCases, order)
    XCTAssertEqual(TourStep.first, .sidebar)
    let activeOrder = Array(order.drop(while: { $0 != TourStep.first }))
    for (step, next) in zip(activeOrder, activeOrder.dropFirst()) {
      effects = rig.send(.tourStepDone(step, performed: true), after: 5)
      XCTAssertTrue(effects.contains(.tour(.show(next, cohort: .imported, resumed: false))), "\(step) then \(next)")
    }
    XCTAssertEqual(rig.engine.ledger.totals, [:], "practice isn't mastery")
    XCTAssertNil(rig.wake())
  }

  func testSkippingEndsTheTourShowsReceiptImmediatelyAndRegularHintsWait() {
    var rig = Rig()
    rig.send(.launched(ordinary: true))
    rig.send(.setupFinished(cohort: .fresh, tour: true))
    rig.send(.tourStepDone(.sidebar, performed: true), after: 5)
    rig.send(.tourStepDone(.lazySearch, performed: true), after: 5)
    XCTAssertTrue(rig.send(.tourSkip, after: 5).contains(.tour(.end(completed: false))))
    XCTAssertEqual(rig.engine.ledger.tour.status, .skipped)
    XCTAssertEqual(rig.engine.ledger.stats.toursSkippedAt, ["done": 1])
    // The one-shot Skip receipt bypasses `quietAfterTour` and `quietAfterLaunch`.
    let receipt = rig.show()
    XCTAssertEqual(receipt?.hint, .tourSkipped)
    rig.send(.ended(token: receipt!.token, .gotIt, visibleFor: 5), after: 5)
    // Regular hints still wait for the post-impression gap + quiet window.
    rig.use(3 * 60)
    rig.threeDones()
    XCTAssertNil(rig.wake())
    rig.use(8 * 60)
    rig.threeDones()
    XCTAssertEqual(rig.wake()?.hint, .doneKey, "a skipped step's hint stays live")
  }

  func testTheTourComesBackOnceAfterAQuitThenGivesUpSilently() {
    var rig = Rig()
    rig.send(.launched(ordinary: true))
    rig.send(.setupFinished(cohort: .fresh, tour: true))
    rig.send(.tourStepDone(.sidebar, performed: true), after: 5)
    rig.send(.tourStepDone(.lazySearch, performed: true), after: 5)
    var effects = rig.send(.launched(ordinary: true), after: 600)
    XCTAssertTrue(effects.contains(.tour(.show(.done, cohort: .fresh, resumed: true))))
    effects = rig.send(.launched(ordinary: true), after: 600)
    XCTAssertTrue(effects.contains(.tour(.end(completed: false))))
    XCTAssertEqual(rig.engine.ledger.tour.status, .skipped)
    XCTAssertEqual(rig.engine.openChances, [], "2-launch abandon is silent (no receipt)")
  }

  /// Tips switched off mid-tour: the tour is silent (the app shows none of it), so opening Dew isn't a chance it was
  /// given. It keeps its step, and counts launches again once Tips are back on.
  func testATourKeepsItsStepWhileTipsAreOff() {
    var rig = Rig()
    rig.send(.launched(ordinary: true))
    rig.send(.setupFinished(cohort: .fresh, tour: true))
    rig.send(.tourStepDone(.sidebar, performed: true), after: 5)
    rig.send(.tourStepDone(.lazySearch, performed: true), after: 5)
    rig.context.tipsOn = false
    for _ in 0..<4 {
      let effects = rig.send(.launched(ordinary: true), after: 86_400)
      XCTAssertFalse(effects.contains(.tour(.end(completed: false))))
    }
    XCTAssertEqual(rig.engine.ledger.tour.status, .active)
    XCTAssertEqual(rig.engine.ledger.tour.step, .done)
    XCTAssertEqual(rig.engine.ledger.tour.launchesWithoutProgress, 0)
    rig.context.tipsOn = true
    XCTAssertTrue(rig.send(.launched(ordinary: true), after: 600).contains(.tour(.show(.done, cohort: .fresh, resumed: true))))
    XCTAssertTrue(rig.send(.launched(ordinary: true), after: 600).contains(.tour(.end(completed: false))), "then twice, as ever")
  }

  func testProgressAfterAResumeGivesTheTourAnotherLaunch() {
    var rig = Rig()
    rig.send(.launched(ordinary: true))
    rig.send(.setupFinished(cohort: .fresh, tour: true))
    rig.send(.launched(ordinary: true), after: 600)
    rig.send(.tourStepDone(.sidebar, performed: true), after: 5)
    rig.send(.tourStepDone(.lazySearch, performed: true), after: 5)
    let effects = rig.send(.launched(ordinary: true), after: 600)
    XCTAssertTrue(effects.contains(.tour(.show(.done, cohort: .fresh, resumed: true))))
  }

  func testAnUpdaterRestartOrACrashNeverCountsAgainstTheTour() {
    var rig = Rig()
    rig.send(.launched(ordinary: true))
    rig.send(.setupFinished(cohort: .fresh, tour: true))
    for _ in 0..<4 {
      let effects = rig.send(.launched(ordinary: false), after: 600)
      XCTAssertTrue(effects.contains(.tour(.show(.sidebar, cohort: .fresh, resumed: true))))
    }
    XCTAssertEqual(rig.engine.ledger.tour.status, .active)
  }

  func testRestartRunsTheTourAgainAndTakesAHintDown() {
    var rig = Rig.settled()
    rig.threeDones()
    let card = rig.show()!
    let effects = rig.send(.tourRestart(cohort: .fresh), after: 5)
    XCTAssertTrue(effects.contains(.withdraw(token: card.token, mastered: false)))
    XCTAssertTrue(effects.contains(.tour(.show(.sidebar, cohort: .fresh, resumed: false))))
    XCTAssertEqual(rig.engine.ledger.stats.toursStarted, 1)
  }

  func testAReturningAccountGetsNoTour() {
    var rig = Rig()
    rig.send(.launched(ordinary: true))
    let effects = rig.send(.setupFinished(cohort: .imported, tour: false))
    XCTAssertFalse(effects.contains { if case .tour = $0 { return true } else { return false } })
    XCTAssertEqual(rig.engine.ledger.tour.status, .notStarted)
    XCTAssertTrue(rig.engine.ledger.setupFinished)
  }

  // MARK: - Set off by what the person does

  /// Someone who performed all tour steps themselves (and already asked Dew when testing unrelated nets), a few minutes on.
  private func toured(nets: Bool = false, pacing: HintPacing = HintPacing(), askedDew: Bool = true) -> Rig {
    var rig = Rig(pacing: pacing, nets: nets)
    rig.context.stats[.pagesInWorkspace] = 8
    rig.context.stats[.clearablePagesInWorkspace] = 8
    rig.send(.launched(ordinary: true))
    rig.send(.setupFinished(cohort: .fresh, tour: true))
    for step in TourStep.allCases.drop(while: { $0 != TourStep.first }) where step != .finale {
      rig.send(.tourStepDone(step, performed: true), after: 5)
    }
    if askedDew { rig.send(.signal(.dewAgentAsked), after: 2) }
    rig.send(.tourFinish, after: 10)
    rig.use(6 * 60)
    return rig
  }

  func testComingBackToDewAndOpeningANewPageOffersLazySearchFromAnywhereRightThen() {
    var rig = toured()
    rig.send(.signal(.cameBackToDew), after: 5)
    XCTAssertEqual(rig.engine.openChances, [], "only back: nothing yet")
    rig.send(.signal(.newPageOpened), after: 90)
    XCTAssertEqual(rig.engine.openChances, [], "a New Page long after coming back isn't about the other app")
    rig.comeBackAndOpenANewPage()
    let card = rig.show()
    XCTAssertEqual(card?.hint, .lazyAnywhere, "a second and a half after coming back")
    rig.send(.signal(.searchedFromAnyApp), after: 30)
    XCTAssertEqual(rig.engine.ledger.records["lazy-anywhere"]?.retired, .mastered)
    XCTAssertTrue(rig.log.contains(.withdraw(token: card!.token, mastered: true)), "done once: the card goes")
  }

  /// The bird's-eye view comes with the third workspace: made, or (someone who imported theirs) gone to.
  func testAThirdWorkspaceOffersTheWorkspacesSheet() {
    var rig = toured()
    rig.send(.signal(.workspaceSwitched), after: 5)
    XCTAssertEqual(rig.engine.openChances, [], "one workspace: nothing to look over")
    rig.context.stats[.workspaces] = 2
    rig.send(.signal(.workspaceCreated), after: 5)
    XCTAssertEqual(rig.engine.openChances, [], "two: the row shows both")
    rig.context.stats[.workspaces] = 3
    rig.send(.signal(.workspaceCreated), after: 5)
    let card = rig.show()
    XCTAssertEqual(card?.hint, .overview)
    rig.send(.command(.showAllWorkspaces, via: .other), after: 20)
    XCTAssertEqual(rig.engine.ledger.records["overview"]?.retired, .mastered, "opened once, by its tile or its key")
    var imported = toured()
    imported.context.stats[.workspaces] = 4
    imported.send(.signal(.workspaceSwitched), after: 5)
    XCTAssertEqual(imported.wake()?.hint, .overview, "the first switch of someone who brought their workspaces over")
  }

  func testSomeoneWhoAlreadySearchesFromAnyAppIsNeverTold() {
    var rig = toured()
    rig.send(.signal(.searchedFromAnyApp), after: 5)
    rig.comeBackAndOpenANewPage()
    XCTAssertEqual(rig.engine.openChances, [])
  }

  func testTheToursStepsAreNotRepeatedToSomeoneWhoPerformedThemWhileDoneKeyStillTeachesShortcut() {
    var rig = toured()
    for page in 0..<6 { rig.send(.pageSwitched(page: page, via: .pointer), after: 5) }
    rig.send(.signal(.workspaceSwitched), after: 5)
    for i in 0..<5 { rig.send(.pageSwitched(page: i % 2, via: .key), after: 5) }
    XCTAssertEqual(rig.engine.openChances, [.recentPages], "performed tour steps (findPage, workspace, split) are not repeated")
    // Clicking ✓ repeatedly still teaches the Done shortcut key even if `.done` was performed in the tour.
    rig.threeDones()
    XCTAssertTrue(rig.engine.openChances.contains(.doneKey), "doneKey still teaches the keyboard shortcut after 3 pointer Dones")
  }

  func testTheThirdLinkOpenedAsAPageOffersPeek() {
    var rig = toured()
    rig.send(.signal(.linkOpenedPage), after: 5)
    rig.send(.signal(.linkOpenedPage), after: 5)
    XCTAssertEqual(rig.engine.openChances, [])
    rig.send(.signal(.linkOpenedPage), after: 5)
    XCTAssertEqual(rig.wake()?.hint, .peek)
    var other = toured()
    other.send(.signal(.peekOpened), after: 5)
    for _ in 0..<3 { other.send(.signal(.linkOpenedPage), after: 5) }
    XCTAssertEqual(other.engine.openChances, [], "someone who peeks already")
  }

  func testAVideoThatJustBeganOffersPopOutThoughItPlays() {
    var rig = toured()
    rig.context.busy = [.media]
    rig.send(.signal(.videoStarted), after: 5)
    let card = rig.show()
    XCTAssertEqual(card?.hint, .popOut, "the video doesn't hold back the hint about it")
    rig.send(.contextChanged, after: 2)
    XCTAssertEqual(rig.engine.visibleHint, .popOut, "nor takes it down")
    rig.context.busy = [.media, .focusMode]
    rig.send(.contextChanged, after: 1)
    XCTAssertNil(rig.engine.visibleHint, "focus mode does")
    // Any other hint waits for the video.
    var other = toured()
    other.context.busy = [.media]
    other.comeBackAndOpenANewPage()
    XCTAssertNil(other.wake())
  }

  func testPoppingAPageOutByAnyWayRetiresItsHint() {
    var rig = toured()
    rig.send(.command(.toggleMainPagePopOut, via: .other), after: 5)
    XCTAssertEqual(rig.engine.ledger.records["pop-out"]?.retired, .mastered)
    rig.send(.signal(.videoStarted), after: 5)
    XCTAssertEqual(rig.engine.openChances, [])
  }

  func testHidingTheSidebarOffersFocusModeAndUsingItRetiresIt() {
    var rig = toured()
    rig.context.flags.insert(.sidebarHiddenNow)
    rig.send(.signal(.sidebarHidden), after: 5)
    XCTAssertNil(rig.wake(), "once could be an accident")
    rig.send(.signal(.sidebarHidden), after: 5)
    XCTAssertEqual(rig.wake()?.hint, .focus)
    rig.send(.command(.focusMode, via: .key), after: 5)
    XCTAssertEqual(rig.engine.ledger.records["focus"]?.retired, .mastered)
  }

  func testReopeningTheSidebarBeforeSettleCancelsFocusHint() {
    var rig = toured()
    rig.context.flags.insert(.sidebarHiddenNow)
    rig.send(.signal(.sidebarHidden), after: 5)
    rig.send(.signal(.sidebarHidden), after: 5)
    rig.context.flags.remove(.sidebarHiddenNow)
    XCTAssertNil(rig.wake(), "sidebar back open: Focus tip must not fire")
  }

  func testSavingAPageOffersShelvesAndOpeningRetiresIt() {
    var rig = toured()
    rig.send(.signal(.pageSavedToShelves), after: 5)
    XCTAssertEqual(rig.wake()?.hint, .shelves)
    rig.send(.signal(.shelvesOpened), after: 5)
    XCTAssertEqual(rig.engine.ledger.records["shelves"]?.retired, .mastered)
  }

  func testReduceHintsWithdrawsVisibleShortcutNudge() {
    var rig = Rig.settled()
    for _ in 0..<3 { rig.send(.shortcutChance(.lazySearch, classic: false), after: 2) }
    let shown = rig.show()!
    XCTAssertEqual(shown.hint, .shortcut)
    rig.context.reduceHints = true
    let effects = rig.send(.contextChanged, after: 5)
    XCTAssertTrue(effects.contains(.withdraw(token: shown.token, mastered: false)))
  }

  /// "Too many pages" is the list no longer fitting the sidebar, whatever the number: a folder for a site's pages,
  /// then the broom, then Clear, one at a time.
  func testAPageListThatNoLongerFitsOffersAFolderThenTheBroomThenClear() {
    var pacing = HintPacing()
    pacing.gaps = [0, 0, 0, 0, 0]
    var rig = toured(pacing: pacing)
    rig.send(.signal(.sidebarCreateOpened))
    rig.context.stats[.pagesInWorkspace] = 40
    rig.send(.signal(.pageOpened), after: 5)
    XCTAssertEqual(rig.engine.openChances, [], "forty pages that fit are not too many")
    rig.context.stats[.pageListOverflows] = 1
    rig.context.stats[.pagesOfOneSite] = 2
    rig.send(.signal(.pageOpened), after: 5)
    XCTAssertEqual(rig.engine.openChances, [.clear, .tidy], "no site has three pages: no folder")
    rig = toured(pacing: pacing)
    rig.send(.signal(.sidebarCreateOpened))
    rig.context.stats[.pageListOverflows] = 1
    rig.context.stats[.pagesOfOneSite] = 3
    rig.send(.signal(.pageOpened), after: 5)
    var card = rig.show()!
    XCTAssertEqual(card.hint, .folder)
    rig.send(.ended(token: card.token, .gotIt, visibleFor: 5), after: 5)
    rig.send(.signal(.pageOpened), after: 5)
    card = rig.show()!
    XCTAssertEqual(card.hint, .tidy)
    rig.send(.signal(.workspaceCleared), after: 5)
    XCTAssertEqual(rig.engine.ledger.records["tidy"]?.retired, .mastered, "Clear is breathing room too")
    XCTAssertEqual(rig.engine.ledger.records["clear"]?.retired, .mastered)
  }

  func testWithoutDewAgentTheListThatNoLongerFitsOffersClear() {
    var rig = toured()
    rig.send(.signal(.sidebarCreateOpened))
    rig.context.flags = [.regularWorkspace]
    rig.context.stats[.pageListOverflows] = 1
    rig.send(.signal(.pageOpened), after: 5)
    XCTAssertEqual(rig.wake()?.hint, .clear)
  }

  func testCarryingExternalLinksToAnotherWorkspaceOffersWaypoints() {
    var rig = toured()
    rig.send(.signal(.externalPageMovedToWorkspace), after: 5)
    XCTAssertNil(rig.wake(), "one move is not a pattern")
    rig.send(.signal(.externalPageMovedToWorkspace), after: 5)
    XCTAssertEqual(rig.wake()?.hint, .sendHome)
    var other = toured()
    other.send(.signal(.linkRuleSaved), after: 5)
    other.send(.signal(.externalPageMovedToWorkspace), after: 5)
    other.send(.signal(.externalPageMovedToWorkspace), after: 5)
    XCTAssertEqual(other.engine.openChances, [])
  }

  func testNewRosterTipsAndContextualDirectRetirement() {
    // 1. Sidebar create menu (+).
    var rig = toured()
    rig.context.stats[.pagesInWorkspace] = 8
    rig.send(.signal(.pageOpened), after: 5)
    XCTAssertEqual(rig.wake()?.hint, .sidebarCreate)
    rig.send(.signal(.sidebarCreateOpened), after: 5)
    XCTAssertEqual(rig.engine.ledger.records["sidebar-create"]?.retired, .mastered)

    // 2. Background audio Now Playing card (ignores .media busy; triggers when the card actually appears).
    rig = toured()
    rig.context.flags.insert(.mediaCardVisible)
    rig.context.busy = [.media]
    rig.send(.signal(.mediaCardShown), after: 5)
    XCTAssertEqual(rig.wake()?.hint, .mediaPlayer)
    rig.send(.signal(.mediaPlayerUsed), after: 5)
    XCTAssertEqual(rig.engine.ledger.records["media-player"]?.retired, .mastered)

    // 3. Archive old workspaces (4+ workspaces).
    rig = toured()
    rig.send(.command(.showAllWorkspaces, via: .other))
    rig.context.stats[.workspaces] = 4
    rig.send(.signal(.workspaceCreated), after: 5)
    XCTAssertEqual(rig.wake()?.hint, .archiveWorkspace)
    rig.send(.signal(.workspaceArchived), after: 5)
    XCTAssertEqual(rig.engine.ledger.records["archive-workspace"]?.retired, .mastered)

    // 4. Link Previews (5 links opened + Ask Dew on).
    rig = toured()
    rig.send(.signal(.peekOpened))
    rig.context.flags.insert(.askDewOn)
    for _ in 0..<5 { rig.send(.signal(.linkOpenedPage), after: 5) }
    XCTAssertEqual(rig.wake()?.hint, .magicPreviews)
    rig.send(.signal(.magicPreviewUsed), after: 5)
    XCTAssertEqual(rig.engine.ledger.records["magic-previews"]?.retired, .mastered)

    // 5. Agents hub discovery + 4 inside-hub tips.
    rig = toured()
    rig.context.flags.insert(.hasConnectedAgent)
    rig.send(.signal(.dewAgentAsked), after: 5)
    XCTAssertEqual(rig.wake()?.hint, .agentsHub)
    rig.context.flags.remove(.regularWorkspace)
    rig.context.flags.insert(.inAgentsHub)
    rig.send(.signal(.agentsHubOpened), after: 5)
    XCTAssertEqual(rig.engine.ledger.records["agents-hub"]?.retired, .mastered)
    XCTAssertEqual(rig.wake()?.hint, .agentsNewChat)
    rig.send(.signal(.agentsChatStarted), after: 5)
    XCTAssertEqual(rig.engine.ledger.records["agents-new-chat"]?.retired, .mastered)

    rig = toured()
    rig.context.flags = [.inAgentsHub, .sidebarFooterFree]
    rig.send(.signal(.agentThreadOpenedPage), after: 5)
    XCTAssertEqual(rig.wake()?.hint, .agentsSendToAgent)
    rig.send(.signal(.agentPickedElement), after: 5)
    XCTAssertEqual(rig.engine.ledger.records["agents-send-to-agent"]?.retired, .mastered)

    rig = toured()
    rig.context.flags = [.inAgentsHub, .sidebarFooterFree]
    rig.send(.signal(.agentPickedElement))
    rig.send(.signal(.agentThreadOpenedPage), after: 5)
    rig.send(.signal(.agentThreadOpenedPage), after: 5)
    XCTAssertEqual(rig.wake()?.hint, .agentsSideBySide)
    rig.send(.signal(.sideOpened), after: 5)
    XCTAssertNil(rig.engine.ledger.records["agents-side-by-side"]?.retired, "ordinary split outside hub does not retire hub tip")
    rig.send(.signal(.agentThreadSideOpened), after: 5)
    XCTAssertEqual(rig.engine.ledger.records["agents-side-by-side"]?.retired, .mastered)

    rig = toured()
    rig.send(.signal(.agentWaiting), after: 5)
    XCTAssertEqual(rig.wake()?.hint, .agentsReplyAnywhere)
    rig.send(.signal(.agentRepliedFromSearch), after: 5)
    XCTAssertEqual(rig.engine.ledger.records["agents-reply-anywhere"]?.retired, .mastered)

    // 6. Contextual direct retirement (Site Search & Hindsight) shares persisted ledger.
    rig = toured()
    XCTAssertFalse(rig.engine.isRetired(.siteSearch))
    let effects = rig.engine.retireDirect(.siteSearch, why: .gotIt, now: rig.now)
    XCTAssertTrue(effects.contains(.save))
    XCTAssertTrue(rig.engine.isRetired(.siteSearch))
    XCTAssertEqual(rig.engine.ledger.records["site-search"]?.retired, .gotIt)
    XCTAssertFalse(rig.engine.isRetired(.hindsight))
    rig.send(.signal(.hindsightUsed), after: 5)
    XCTAssertTrue(rig.engine.isRetired(.hindsight))
  }

  func testAMomentThatCannotShowIsGoneUntilItComesAgain() {
    var rig = toured()
    rig.context.busy = [.typing]
    rig.comeBackAndOpenANewPage()
    XCTAssertNil(rig.wake())
    rig.context.busy = []
    rig.send(.contextChanged, after: 200)
    XCTAssertEqual(rig.engine.openChances, [], "over two minutes on: not about what they're doing any more")
    rig.comeBackAndOpenANewPage()
    XCTAssertEqual(rig.wake()?.hint, .lazyAnywhere, "the next time they come back")
  }

  func testAMoreImportantMomentGoesFirstWhileAnotherSettles() {
    var rig = toured()
    for i in 0..<5 { rig.send(.pageSwitched(page: i % 2, via: .key), after: 5) }
    XCTAssertEqual(rig.engine.waitingHint, .recentPages)
    rig.context.stats[.workspaces] = 3
    rig.send(.signal(.workspaceCreated), after: 1)
    XCTAssertEqual(rig.engine.waitingHint, .overview, "higher priority overview goes first while recent pages settles")
    XCTAssertEqual(rig.wake()?.hint, .overview)
  }

  func testTenMinutesOfUseBetweenTwoHints() {
    var rig = toured()
    rig.comeBackAndOpenANewPage()
    let card = rig.show()!
    rig.send(.ended(token: card.token, .gotIt, visibleFor: 5), after: 5)
    rig.send(.signal(.pageSavedToShelves), after: 5)
    XCTAssertNil(rig.wake(), "one at a time, and a breather after")
    rig.use(10 * 60)
    rig.send(.signal(.pageSavedToShelves), after: 5)
    XCTAssertEqual(rig.wake()?.hint, .shelves)
  }

  // MARK: - The crucial ones' safety net

  /// The crucial hints show within the first hours of use even when their moment never came: Lazy Search from anywhere
  /// by half an hour, Create menu by 45 min, Clear by two hours, Overview by three hours.
  func testTheCrucialHintsShowWithinTheFirstHoursOfUse() {
    var rig = toured(nets: true)
    rig.context.flags = [.regularWorkspace, .globalSearchReady, .sidebarFooterFree]
    rig.use(20 * 60)
    XCTAssertEqual(rig.engine.openChances, [], "26 minutes of use")
    rig.use(5 * 60)
    var card = rig.show()!
    XCTAssertEqual(card.hint, .lazyAnywhere)
    rig.send(.ended(token: card.token, .gotIt, visibleFor: 5), after: 5)
    rig.use(15 * 60)
    card = rig.show()!
    XCTAssertEqual(card.hint, .sidebarCreate)
    rig.send(.ended(token: card.token, .gotIt, visibleFor: 5), after: 5)
    rig.use(65 * 60)
    XCTAssertEqual(rig.engine.openChances, [], "under two hours")
    rig.use(15 * 60)
    card = rig.show()!
    XCTAssertEqual(card.hint, .clear)
    rig.send(.ended(token: card.token, .gotIt, visibleFor: 5), after: 5)
    rig.context.stats[.workspaces] = 3
    rig.use(50 * 60)
    XCTAssertEqual(rig.engine.openChances, [], "under three hours")
    rig.use(15 * 60)
    XCTAssertEqual(rig.wake()?.hint, .overview, "three workspaces and never looked over")
  }

  func testTheSafetyNetShowsAHintOnceAndNeverOneAlreadyLearned() {
    var rig = toured(nets: true)
    rig.send(.signal(.searchedFromAnyApp), after: 5)
    rig.send(.signal(.sidebarCreateOpened), after: 5)
    rig.send(.signal(.workspaceCleared), after: 5)
    rig.use(3 * 3600)
    XCTAssertEqual(rig.engine.openChances, [], "all learned before their time")
    var other = toured(nets: true)
    other.use(25 * 60)
    let card = other.show()!
    XCTAssertEqual(card.hint, .lazyAnywhere)
    other.send(.ended(token: card.token, .later, visibleFor: 5), after: 5)
    other.send(.launched(ordinary: true), after: 2 * 86_400); other.use(20 * 60)
    XCTAssertFalse(other.engine.openChances.contains(.lazyAnywhere), "shown once: from here on only its moment brings it back")
  }

  func testTheSafetyNetWaitsForAWorkspaceWorthIt() {
    var rig = toured(nets: true)
    rig.context.stats[.pagesInWorkspace] = 2
    rig.context.stats[.clearablePagesInWorkspace] = 2
    rig.send(.signal(.searchedFromAnyApp), after: 5)
    rig.send(.signal(.sidebarCreateOpened), after: 5)
    rig.use(3 * 3600)
    XCTAssertEqual(rig.engine.openChances, [], "two pages: nothing to clear")
  }

  // MARK: - What moved (`HintStyle.announcement`)

  /// A profile set up in an older Dew, opened again after the update, with `workspaces` workspaces. `knew`: one of them is
  /// from before the bottom bar had them.
  private func updated(workspaces: Int = 3, knew: Bool = true) -> Rig {
    var ledger = HintLedger()
    ledger.setupFinished = true
    ledger.tour.status = .completed
    ledger.tour.practiced = TourStep.allCases
    ledger.tourEndedActive = 0
    ledger.activeSeconds = 40 * 3600
    // Every other hint is behind them, so none takes a turn while the hours pass.
    for definition in HintCatalog.all where definition.style != .announcement {
      var learned = HintRecord()
      learned.retired = .mastered
      ledger.records[definition.id.rawValue] = learned
    }
    var rig = Rig(ledger: ledger, nets: true)
    rig.context.stats[.workspaces] = workspaces
    if knew { rig.context.flags.insert(.knewWorkspacesAtTheTop) }
    rig.send(.launched(ordinary: false))
    return rig
  }

  func testWhereTheWorkspacesWentIsToldAfterTheUpdateUntilAnswered() {
    var rig = updated()
    XCTAssertNil(rig.wake(after: 30), "not in the first minute after a launch")
    // Nobody touched Dew for longer than a chance lasts: it still comes with the next thing they do.
    rig.send(.activity, after: 4 * 60)
    let card = rig.show()
    XCTAssertEqual(card?.hint, .workspacesMoved, "though they finished the walkthrough of the older Dew")
    // Typing hides it unanswered: it comes back later, by itself.
    rig.context.busy = .typing
    rig.send(.contextChanged, after: 10)
    XCTAssertNil(rig.engine.visibleHint)
    rig.context.busy = []
    rig.use(3600)
    XCTAssertFalse(rig.engine.openChances.contains(.workspacesMoved), "not within two hours")
    rig.engine.pacing.gaps = [0]
    rig.use(3600)
    XCTAssertEqual(rig.engine.ledger.records["workspaces-moved"]?.shows ?? 0, 1)
    rig.send(.activity, after: 60)
    let again = rig.show()
    XCTAssertEqual(again?.hint, .workspacesMoved)
    rig.send(.ended(token: again!.token, .gotIt, visibleFor: 5), after: 5)
    rig.send(.launched(ordinary: true), after: 86_400)
    rig.use(3 * 60)
    XCTAssertFalse(rig.engine.openChances.contains(.workspacesMoved), "answered: never again")
  }

  func testWhereTheWorkspacesWentIsOnlyForWhoKnewTheOldPlace() {
    func offered(_ rig: Rig) -> Bool { rig.engine.openChances.contains(.workspacesMoved) || rig.engine.waitingHint == .workspacesMoved }
    for tour in [true, false] {
      var fresh = Rig(nets: true)
      fresh.context.stats[.workspaces] = 3
      // (Set up again over a library from before: old workspaces, but setup showed them where they are now.)
      fresh.context.flags.insert(.knewWorkspacesAtTheTop)
      fresh.send(.launched(ordinary: true))
      fresh.send(.setupFinished(cohort: .fresh, tour: tour))
      if tour { fresh.send(.tourSkip, after: 5) }
      fresh.use(7 * 60)
      XCTAssertFalse(offered(fresh), "set up in this Dew, tour \(tour)")
    }
    var old = Rig(nets: true)
    old.context.stats[.workspaces] = 3
    old.context.flags.insert(.knewWorkspacesAtTheTop)
    old.send(.launched(ordinary: true))
    old.send(.setupFinished(cohort: .fresh, tour: false, before: true))
    old.use(5 * 60)
    XCTAssertTrue(offered(old), "a profile older than Tips")
    var between = updated(knew: false)
    between.use(5 * 60)
    XCTAssertFalse(offered(between), "set up once the bottom bar had them, before this card")
    var one = updated(workspaces: 1)
    one.use(5 * 60)
    XCTAssertFalse(offered(one), "one workspace: nothing to find")
    var found = updated()
    found.send(.signal(.workspacePickerOpened), after: 20)
    found.use(5 * 60)
    XCTAssertFalse(offered(found), "opened the list from its new place already")
  }

  // MARK: - Sessions, days, saving

  func testSessionsAndActiveDays() {
    var rig = Rig()
    rig.send(.launched(ordinary: true))
    XCTAssertEqual(rig.engine.ledger.sessions, 1)
    rig.use(600)
    XCTAssertEqual(rig.engine.ledger.sessions, 1)
    rig.send(.activity, after: 31 * 60)
    XCTAssertEqual(rig.engine.ledger.sessions, 2, "half an hour away starts a new session")
    XCTAssertEqual(rig.engine.ledger.activeDays, 1)
    rig.send(.activity, after: 86_400)
    XCTAssertEqual(rig.engine.ledger.activeDays, 2)
  }

  func testSessionCountsStartOverEachSession() {
    var rig = Rig.settled()
    rig.send(.signal(.doneByPointer)); rig.send(.signal(.doneByPointer))
    rig.send(.launched(ordinary: true), after: 3600)
    rig.use(180)
    rig.send(.signal(.doneByPointer), after: 2)
    XCTAssertEqual(rig.engine.openChances, [], "two yesterday and one today aren't three in a row")
  }

  func testTimePassingAloneIsNotWorthSaving() {
    var rig = Rig.settled()
    XCTAssertEqual(rig.send(.activity, after: 30), [])
    XCTAssertEqual(rig.send(.contextChanged, after: 30), [])
    XCTAssertTrue(rig.send(.signal(.doneByPointer), after: 1).contains(.save))
  }

  func testTheLedgerRoundTripsThroughTheStore() throws {
    var rig = Rig.settled()
    rig.threeDones()
    let card = rig.show()!
    rig.send(.ended(token: card.token, .later, visibleFor: 4), after: 4)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hints-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = HintStore(userDataDirectory: directory)
    XCTAssertEqual(store.load(), HintLedger(), "no file: an empty ledger")
    XCTAssertTrue(store.save(rig.engine.ledger))
    XCTAssertEqual(store.load(), rig.engine.ledger)
  }

  func testALedgerFromANewerDewOrABrokenFileTurnsTipsOff() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hints-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let store = HintStore(userDataDirectory: directory)
    try Data(#"{"schema": 99}"#.utf8).write(to: store.url)
    XCTAssertNil(store.load())
    XCTAssertEqual(store.find(), .newer)
    try Data(#"{"schema": 99, "tour": "something this build can't read"}"#.utf8).write(to: store.url)
    XCTAssertEqual(store.find(), .newer, "a newer Dew's, whatever else it holds")
    try Data("not json".utf8).write(to: store.url)
    XCTAssertNil(store.load())
    XCTAssertEqual(store.find(), .unreadable)
    try Data(#"{"schema": 1}"#.utf8).write(to: store.url)
    XCTAssertEqual(store.load(), HintLedger(), "missing keys take their defaults")
    try FileManager.default.removeItem(at: store.url)
    XCTAssertEqual(store.find(), .ledger(HintLedger()), "no file yet: an empty ledger")
  }

  /// Reset tips on a ledger that can't be read puts a fresh one in its place, so Tips can run again; a newer Dew's
  /// file, and one that reads fine, are never replaced this way.
  func testResetReplacesALedgerThatCannotBeReadAndOnlyThat() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hints-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let store = HintStore(userDataDirectory: directory)
    try Data("{ cut short".utf8).write(to: store.url)
    XCTAssertEqual(store.replaceUnreadable(), HintLedger())
    XCTAssertEqual(store.find(), .ledger(HintLedger()), "readable from now on")
    XCTAssertNil(store.replaceUnreadable(), "nothing to replace any more")

    let newer = Data(#"{"schema": 99}"#.utf8)
    try newer.write(to: store.url)
    XCTAssertNil(store.replaceUnreadable())
    XCTAssertEqual(try Data(contentsOf: store.url), newer, "a newer Dew's ledger is left as it is")

    var learned = HintLedger()
    learned.sessions = 7
    XCTAssertTrue(store.save(learned))
    XCTAssertNil(store.replaceUnreadable())
    XCTAssertEqual(store.load()?.sessions, 7, "a readable ledger is Reset tips' own to clear, not replaced")
  }

  func testNoAddressOrTitleCanReachTheLedger() throws {
    // The ledger's whole vocabulary: signals, hint ids, command ids, numbers and times. Its encoding is checked for
    // anything that looks like a page.
    var rig = Rig.settled()
    for page in 0..<6 { rig.send(.pageSwitched(page: page * 7919, via: .pointer), after: 3) }
    rig.send(.command(.lazySearch, via: .key))
    let data = try JSONEncoder().encode(rig.engine.ledger)
    let text = String(decoding: data, as: UTF8.self)
    XCTAssertFalse(text.contains("http"))
    XCTAssertFalse(text.contains("7919"), "page numbers are never kept")
  }

  // MARK: - The catalog

  func testAHintWithoutAKeyPointsAtItsControlOrStaysAway() {
    let overview = HintCatalog.definition(.overview)!.copy
    XCTAssertTrue(overview.text(hasKey: true)!.contains("{keys}"))
    XCTAssertFalse(overview.text(hasKey: false)!.contains("{keys}"))
    XCTAssertNil(HintCatalog.definition(.doneKey)!.copy.text(hasKey: false), "a hint about a key has nothing to say without one")
    let tidy = HintCatalog.definition(.tidy)!.copy
    XCTAssertTrue(tidy.text(hasKey: true)!.contains("{keys}"))
    XCTAssertFalse(tidy.text(hasKey: false)!.contains("{keys}"))
    for step in TourStep.allCases {
      XCTAssertFalse(TourScript.copy(step, cohort: .fresh).text(hasKey: false).contains("{keys}"))
    }
  }

  func testEveryHintIsWellFormed() {
    let ids = HintCatalog.all.map(\.id)
    XCTAssertEqual(Set(ids).count, ids.count, "ids are unique")
    let bannedAIIcons = HintCatalog.bannedAIIcons
    for icon in bannedAIIcons {
      XCTAssertEqual(HintCatalog.sanitizedIcon(icon, fallback: "keyboard"), "keyboard", "banned dynamic icon \(icon) must be sanitized")
    }
    XCTAssertEqual(HintCatalog.sanitizedIcon("terminal"), "terminal")
    for definition in HintCatalog.all {
      XCTAssertFalse(definition.copy.icon.isEmpty, "\(definition.id): every tip must have an icon")
      XCTAssertFalse(bannedAIIcons.contains(definition.copy.icon), "\(definition.id): banned AI sparkle/star/wand icon \(definition.copy.icon)")
      XCTAssertFalse(definition.copy.title.isEmpty)
      XCTAssertFalse(definition.copy.title.contains("\u{2014}"), "\(definition.id): em dashes are banned in tip titles")
      // Short enough to stay a hint: a long card reads as a dialog.
      XCTAssertLessThanOrEqual(definition.copy.title.count, HintCatalog.titleLimit, "\(definition.id): \(definition.copy.title)")
      let large = definition.style == .announcement
      XCTAssertFalse(definition.copy.title.contains("\n"), "\(definition.id): a title is one line")
      for body in [definition.copy.body, definition.copy.bodyWithoutKey].compactMap({ $0 }) {
        let visible = HintCatalog.plainText(body)
        XCTAssertLessThanOrEqual(visible.count, large ? TourScript.bodyLimit : HintCatalog.bodyLimit, "\(definition.id): \(visible)")
        XCTAssertFalse(visible.contains("\u{2014}"), "\(definition.id): em dashes are banned in tip copy")
        XCTAssertLessThanOrEqual(sentenceCount(visible), large ? 3 : 2, "\(definition.id): two sentences at most, three on the large card: \(visible)")
      }
      if definition.copy.body.contains("{keys}") && definition.copy.staticKeys.isEmpty {
        XCTAssertNotNil(definition.command ?? (definition.on.isEmpty ? .lazySearch : nil), "\(definition.id) names keys")
      }
      if definition.style != .compact { XCTAssertNotNil(definition.anchor, "\(definition.id): a card points at something") }
      if !definition.on.isEmpty || !definition.onCommands.isEmpty {
        XCTAssertFalse(definition.mastery.isEmpty && definition.masteryCommands.isEmpty, "\(definition.id) can be learned")
      }
    }
    // Check every AskDewAvailability copy variant and column/row workspace body against strict title/body/2-sentence limits.
    for id in [HintID.askDew, .tourSkipped] {
      for avail in [AskDewAvailability.ready(panelOpen: false), .ready(panelOpen: true), .aiOff, .unavailable] {
        for hasKey in [true, false] {
          let resolved = HintCatalog.dewAgentTipCopy(for: id, availability: avail, hasKey: hasKey)!
          let visible = HintCatalog.plainText(resolved.body)
          XCTAssertLessThanOrEqual(resolved.title.count, HintCatalog.titleLimit, "\(id) \(avail): \(resolved.title)")
          XCTAssertLessThanOrEqual(visible.count, HintCatalog.bodyLimit, "\(id) \(avail): \(visible)")
          XCTAssertFalse(visible.contains("\u{2014}"), "\(id) \(avail)")
          XCTAssertLessThanOrEqual(sentenceCount(visible), 2, "\(id) \(avail): \(visible)")
          XCTAssertEqual(resolved.body.contains("{keys}"), resolved.usesKey, "\(id) \(avail)")
        }
      }
    }
    for row in [true, false] {
      for fromCorner in [true, false] {
        let body = HintCatalog.workspaceTipBody(row: row, fromCorner: fromCorner)
        XCTAssertLessThanOrEqual(body.count, HintCatalog.bodyLimit, body)
        XCTAssertLessThanOrEqual(sentenceCount(body), 2, body)
        XCTAssertFalse(body.contains("\u{2014}"))
        XCTAssertFalse(body.contains("+"), "+ is at the sidebar bottom and has its own tip")
        let moved = HintCatalog.workspacesMovedBody(fromCorner: fromCorner)
        XCTAssertLessThanOrEqual(moved.count, TourScript.bodyLimit, moved)
        XCTAssertLessThanOrEqual(sentenceCount(moved), 3, moved)
        XCTAssertFalse(moved.contains("\u{2014}"))
        let overview = HintCatalog.overviewTipBodyWithoutKey(row: row, fromCorner: fromCorner)
        XCTAssertLessThanOrEqual(overview.count, HintCatalog.bodyLimit, overview)
        XCTAssertLessThanOrEqual(sentenceCount(overview), 2, overview)
        XCTAssertFalse(overview.contains("\u{2014}"))
        let agents = HintCatalog.agentsHubTipBody(row: row, fromCorner: fromCorner)
        XCTAssertLessThanOrEqual(agents.count, HintCatalog.bodyLimit, agents)
        XCTAssertLessThanOrEqual(sentenceCount(agents), 2, agents)
        XCTAssertFalse(agents.contains("\u{2014}"))
        let list = TourScript.workspaceList(bar: row, fromCorner: fromCorner)
        XCTAssertEqual(list.anchor, row ? .workspaceBar : .workspaceRow)
        XCTAssertLessThanOrEqual(list.title.count, HintCatalog.titleLimit, list.title)
        XCTAssertLessThanOrEqual(list.body.count, TourScript.bodyLimit, list.body)
        XCTAssertFalse(list.body.contains("\u{2014}"))
      }
    }
    for step in TourStep.allCases {
      for cohort in [TourCohort.fresh, .imported] {
        let copy = TourScript.copy(step, cohort: cohort)
        XCTAssertFalse(copy.title.isEmpty)
        if copy.body.contains("{keys}") { XCTAssertNotNil(copy.command) }
        if (copy.body + (copy.bodyAway ?? "")).contains("{keys2}") { XCTAssertNotNil(copy.command2) }
        for away in [false, true] { XCTAssertFalse(copy.text(hasKey: false, away: away).contains("{keys"), "\(step)") }
      }
    }
    XCTAssertEqual(HintCatalog.titleLimit, 26)
    XCTAssertEqual(HintCatalog.bodyLimit, 110)
    XCTAssertEqual(TourScript.bodyLimit, 150)
    // Sort with Dew showing onboarding's setup at its longest (the most pages and capped bookmarks, the longest reason
    // a setup toast gives), and the last card with it waiting.
    let longestReason = "Too many pages to set up at once. Dew Agent can sort up to 10,000 pages at once. Archive or close some first."
    let shown: [TourCopy] = [TourSetupCard.working, .ready, .readyElsewhere, .editingElsewhere, .couldNot(longestReason)].map {
      TourScript.copy(.dewAgentSetup, cohort: .imported, setup: SetupCounts(pages: 10_000, bookmarks: 7_200), setupRun: $0)
    } + [TourScript.copy(.finale, cohort: .imported, setupWaits: true)]
    for copy in shown {
      XCTAssertLessThanOrEqual(copy.title.count, HintCatalog.titleLimit, copy.title)
      XCTAssertLessThanOrEqual(copy.body.count, TourScript.bodyLimit, copy.body)
    }
    for step in TourStep.allCases {
      for cohort in [TourCohort.fresh, .imported] {
        for avail in [AskDewAvailability.ready(panelOpen: false), .aiOff, .unavailable] {
          for row in [true, false] {
            for fromCorner in [true, false] {
              for hasPractice in [true, false] {
                for backButton in [true, false] {
                  for otherWorkspace in [false, true] {
                    let copy = TourScript.copy(step, cohort: cohort, dewAgent: avail == .ready(panelOpen: false), row: row,
                                               fromCorner: fromCorner, dewAgentAvailability: avail, hasPracticePages: hasPractice,
                                               backButton: backButton, otherLocalWorkspace: otherWorkspace)
                    XCTAssertLessThanOrEqual(copy.title.count, HintCatalog.titleLimit, copy.title)
                    for body in [copy.body, copy.bodyWithoutKey, copy.bodyWithoutControl ?? "", copy.bodyAway ?? "", copy.bodyAwayWithoutKey ?? "",
                                 copy.bodyWithoutKey2 ?? ""] {
                      XCTAssertLessThanOrEqual(body.replacingOccurrences(of: "{more}", with: "⋯").replacingOccurrences(of: "{done}", with: "✓").count, TourScript.bodyLimit, body)
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
    XCTAssertTrue(TourScript.copy(.finale, cohort: .fresh).body.hasSuffix("Ask Dew any time."))
    XCTAssertTrue(TourScript.copy(.lazySearch, cohort: .fresh).body.contains("Confused? Ask Dew."))
    XCTAssertTrue(TourScript.copy(.lazySearch, cohort: .fresh, dewAgent: false).body.contains("Confused? Open Dew Help."))
    // Lazy Search is taught from New Page (its button, its key), then its own key over any page; with no key of its own
    // (or New Page's again), that second sentence goes.
    let newPageStep = TourScript.copy(.lazySearch, cohort: .fresh)
    XCTAssertEqual(newPageStep.anchor, .newPageButton)
    XCTAssertEqual(newPageStep.command, .newPage)
    XCTAssertEqual(newPageStep.command2, .lazySearch)
    XCTAssertTrue(newPageStep.text(hasKey: true).contains("{keys}") && newPageStep.text(hasKey: true).contains("{keys2}"))
    let noKey2 = newPageStep.text(hasKey: true, hasKey2: false)
    XCTAssertTrue(noKey2.contains("{keys}") && !noKey2.contains("{keys2}"), noKey2)
    XCTAssertTrue(noKey2.hasSuffix("Confused? Ask Dew."), noKey2)
    XCTAssertFalse(newPageStep.text(hasKey: false, hasKey2: false).contains("{keys"), "no key at all: the button only")
    XCTAssertEqual(newPageStep.text(hasKey: true, hasControl: false), newPageStep.bodyWithoutControl,
                   "New Page's row hidden: no click on it, whatever the keys")
    let askDew = TourScript.copy(.askDew, cohort: .fresh)
    for body in [askDew.body, askDew.bodyWithoutKey] { XCTAssertTrue(body.contains("Close Chat"), "the card says how to close the chat: \(body)") }
    XCTAssertEqual(TourScript.copy(.workspaceRow, cohort: .fresh).anchor, .workspaceRow)
    XCTAssertEqual(TourScript.copy(.workspaces, cohort: .fresh, row: true).title, "Workspaces")
    XCTAssertEqual(TourScript.copy(.workspaces, cohort: .fresh, row: true).anchor, .workspaceRow)
    XCTAssertEqual(TourScript.copy(.workspaces, cohort: .fresh).title, "Workspaces")
    XCTAssertEqual(TourScript.copy(.sidebar, cohort: .fresh).anchor, .sidebarParts)
    XCTAssertFalse(TourScript.sidebarPart(0).body.contains("Playground"), "sidebar runs in the person's real workspace")
    XCTAssertFalse(TourScript.copy(.workspaceRow, cohort: .fresh, fromCorner: true).body.contains("{more}"),
                   "bottom-left picker box has no {more} button")
    XCTAssertTrue(TourScript.copy(.workspaceRow, cohort: .fresh, fromCorner: true).body.contains("{box}"))
    XCTAssertTrue(TourScript.copy(.workspaceRow, cohort: .fresh, fromCorner: false).body.contains("{more}"),
                  "hidden box falls back to workspace name and {more}")
    XCTAssertTrue(TourScript.copy(.workspaceRow, cohort: .fresh, fromCorner: false).body.contains("workspace name"))
    let parts = (0..<TourStep.sidebarParts(pinned: true)).map { TourScript.sidebarPart($0) }
    XCTAssertEqual(parts.map(\.anchor), [.sidebarPinned, .sidebarPages, .sidebarSide], "not the applets: setup teaches them")
    XCTAssertEqual((0..<TourStep.sidebarParts(pinned: false)).map { TourScript.sidebarPart($0, pinned: false).anchor }, [.sidebarPages, .sidebarSide])
    for part in parts {
      XCTAssertLessThanOrEqual(part.title.count, HintCatalog.titleLimit, part.title)
      XCTAssertLessThanOrEqual(part.body.count, TourScript.bodyLimit, part.body)
      XCTAssertNil(part.command, "nothing to press: Next")
    }
    // A step in the sidebar with the sidebar closed: its title stays, the card rings the top bar's sidebar button and asks
    // for it back by the person's key or the button, within the limits. Lazy Search's (its New Page button) asks too;
    // Dew Agent's steps never ask.
    for step: TourStep in [.sidebar, .lazySearch, .done, .workspaces] { XCTAssertTrue(TourScript.needsSidebar(step), "\(step) asks") }
    for step: TourStep in [.askDew, .dewAgentSetup, .finale] { XCTAssertFalse(TourScript.needsSidebar(step), "\(step)") }
    let doneCopy = TourScript.copy(.done, cohort: .fresh)
    let sidebarAsk = TourScript.openSidebar(doneCopy)
    XCTAssertEqual(sidebarAsk.title, doneCopy.title)
    XCTAssertEqual(sidebarAsk.anchor, .sidebarToggle)
    XCTAssertEqual(sidebarAsk.command, .toggleLeftPanel, "the person's own key for it")
    XCTAssertTrue(sidebarAsk.body.contains("{keys}"))
    XCTAssertFalse(sidebarAsk.text(hasKey: false).contains("{keys}"), "no key: only the button")
    XCTAssertLessThanOrEqual(sidebarAsk.body.count, TourScript.bodyLimit)
    XCTAssertFalse(TourScript.copy(.finale, cohort: .fresh, dewAgent: false).body.contains("Ask Dew"), "Ask Dew unavailable: not named")
    XCTAssertFalse(TourScript.copy(.finale, cohort: .fresh, hasPracticePages: false).body.contains("practice pages"), "no practice pages left: first clause omitted")
    XCTAssertEqual(TourStep.allCases, [.sidebar, .lazySearch, .done, .workspaceRow, .workspaces, .split, .askDew, .dewAgentSetup, .finale],
                   "ask last, then Set Up with Dew")
    XCTAssertEqual(TourScript.copy(.dewAgentSetup, cohort: .imported).anchor, .dewAgentSetupPrompt)
    let askOff = TourScript.copy(.askDew, cohort: .fresh, dewAgent: false)
    XCTAssertNil(askOff.anchor)
    XCTAssertTrue(askOff.body.hasSuffix("Turn on AI first."), askOff.body)
    XCTAssertLessThanOrEqual(askOff.body.count, TourScript.bodyLimit)
    let setupOff = TourScript.copy(.dewAgentSetup, cohort: .imported, dewAgent: false)
    XCTAssertNil(setupOff.anchor)
    XCTAssertTrue(setupOff.body.hasSuffix("Turn on AI first."), setupOff.body)
    let counted = TourScript.copy(.dewAgentSetup, cohort: .imported, setup: SetupCounts(pages: 214, bookmarks: 1_300))
    XCTAssertEqual(counted.body, "Dew Agent can sort your 214 pages and 1,300 bookmarks into workspaces. It reads them and your site visits. Pick “Set up my browser”.")
    let most = TourScript.copy(.dewAgentSetup, cohort: .imported, setup: SetupCounts(pages: 12_345, bookmarks: 7_200))
    XCTAssertLessThanOrEqual(most.body.count, TourScript.bodyLimit, most.body)
    XCTAssertLessThanOrEqual(counted.body.count, TourScript.bodyLimit)
    // Dew Agent on a chat with something in it, where its prompts aren't: the card rings New chat and says to start one,
    // within the limit at its longest too.
    let newChat = TourScript.copy(.dewAgentSetup, cohort: .imported, setup: SetupCounts(pages: 214, bookmarks: 1_300), newChat: true)
    XCTAssertEqual(newChat.anchor, .dewAgentNewChat)
    XCTAssertEqual(newChat.body, "Dew Agent can sort your 214 pages and 1,300 bookmarks into workspaces. It reads them and your site visits. Start a new chat first.")
    let mostNewChat = TourScript.copy(.dewAgentSetup, cohort: .imported, setup: SetupCounts(pages: 12_345, bookmarks: 7_200), newChat: true)
    XCTAssertLessThanOrEqual(mostNewChat.body.count, TourScript.bodyLimit, mostNewChat.body)
    XCTAssertEqual(SetupCounts(pages: 0, bookmarks: 7_200).text, "your 5,000 of 7,200 bookmarks", "more than a setup reads: says so")
    XCTAssertEqual(SetupCounts(pages: 1, bookmarks: 0).text, "your 1 page")
    for fromCorner in [true, false] {
      let freshBeat1 = TourScript.copy(.workspaces, cohort: .fresh, row: true, rowOpen: false, fromCorner: fromCorner)
      let importedBeat1 = TourScript.copy(.workspaces, cohort: .imported, row: true, rowOpen: false, fromCorner: fromCorner)
      XCTAssertNotEqual(freshBeat1.body, importedBeat1.body, "fresh and imported Beat 1 copy tailor the intro")
      for beat1 in [freshBeat1, importedBeat1] {
        XCTAssertNil(beat1.command)
        XCTAssertEqual(beat1.anchor, .workspaceRow)
        XCTAssertTrue(beat1.body.contains(fromCorner ? "{box}" : "workspace name"), beat1.body)
        XCTAssertEqual(beat1.body.contains("{more}"), !fromCorner, beat1.body)
        XCTAssertLessThanOrEqual(HintCatalog.plainText(beat1.body).count, TourScript.bodyLimit, beat1.body)
      }
      let firstRun = TourScript.workspaceList(bar: true, fromCorner: fromCorner)
      XCTAssertEqual(firstRun.anchor, .workspaceBar, "the whole bar, not only what opens the picker")
      XCTAssertTrue(firstRun.body.contains(fromCorner ? "{box}" : "workspace name"), firstRun.body)
    }
    XCTAssertTrue(TourScript.workspaceList(bar: false).body.contains("Pick a workspace here"))
    XCTAssertEqual(TourScript.workspaceList(bar: false).anchor, .workspaceRow)
    // A strip with its picker closed: the name opens it, and has no ⋯ beside it.
    XCTAssertTrue(TourScript.workspaceList(bar: false, open: false).body.contains("Click your workspace name"))
    let onStrip = TourScript.copy(.workspaces, cohort: .fresh, row: true, rowOpen: false, fromCorner: false, moreButton: false)
    XCTAssertTrue(onStrip.body.hasSuffix("Click your workspace name to see them all."), onStrip.body)
    XCTAssertEqual(HintCatalog.definition(.workspace)?.anchor, .workspaceRow, "follows corner box, workspace name, or column")
    for row in [true, false] {
      let hop = TourScript.copy(.workspaces, cohort: .fresh, row: row, rowOpen: true)
      XCTAssertNil(hop.command, "nothing to press: Next")
      XCTAssertEqual(hop.anchor, .workspaceRow)
      XCTAssertEqual(hop.body.contains("{more}"), !row, "only column mode names {more} on Beat 2")
      XCTAssertLessThanOrEqual(HintCatalog.plainText(hop.body).count, TourScript.bodyLimit, hop.body)
      XCTAssertLessThanOrEqual(HintCatalog.plainText(hop.bodyWithoutKey).count, TourScript.bodyLimit, hop.bodyWithoutKey)
      XCTAssertFalse(hop.body.contains("+"), "no + button in the top workspace row")
      let tipBody = HintCatalog.workspaceTipBody(row: row)
      XCTAssertTrue(tipBody.contains(row ? "{box}" : "tile"), tipBody)
      XCTAssertLessThanOrEqual(HintCatalog.plainText(tipBody).count, HintCatalog.bodyLimit, tipBody)
      XCTAssertTrue(HintCatalog.overviewTipBodyWithoutKey(row: row).contains(row ? "Show gallery view" : "All workspaces"))
      XCTAssertTrue(HintCatalog.agentsHubTipBody(row: row).contains(row ? "{box}" : "Agent hub"))
    }
    XCTAssertTrue(HintCatalog.workspaceTipBody(row: true, fromCorner: false).contains("workspace name"))
    XCTAssertTrue(HintCatalog.overviewTipBodyWithoutKey(row: true, fromCorner: false).contains("workspace name"))
    XCTAssertTrue(HintCatalog.agentsHubTipBody(row: true, fromCorner: false).contains("workspace name"))
    let listBeat2 = TourScript.copy(.workspaces, cohort: .fresh, row: true, rowOpen: true, list: true)
    XCTAssertTrue(listBeat2.body.contains("Here are your workspaces by name") && listBeat2.body.contains("Click one to switch, or click Next."))
    let gridBeat2 = TourScript.copy(.workspaces, cohort: .fresh, row: true, rowOpen: true, otherLocalWorkspace: true, list: false)
    XCTAssertEqual(gridBeat2.body, "Switch between your workspaces here, or click Next.")
    XCTAssertTrue(TourScript.copy(.split, cohort: .fresh).body.contains("drag this page to the right side"), "the words")
    XCTAssertTrue(TourScript.copy(.workspaceRow, cohort: .fresh).body.hasPrefix("Give each project its own workspace"))
    XCTAssertEqual(TourScript.copy(.askDew, cohort: .fresh).anchor, .dewAgentButton)
    XCTAssertEqual(TourScript.copy(.done, cohort: .fresh).anchor, .practiceDoneButton)
    // ✓ hidden from page rows: the Mark pages done tip names the row's menu, never a ✓, within its limit.
    let tipNoDone = HintCatalog.markDoneWithoutButton
    for text in [tipNoDone.text(hasKey: true), tipNoDone.text(hasKey: false)].compactMap({ $0 }) {
      XCTAssertFalse(text.contains("{done}"), text)
      XCTAssertTrue(text.contains("Mark as done"), text)
      XCTAssertLessThanOrEqual(HintCatalog.plainText(text).count, HintCatalog.bodyLimit, text)
    }
    XCTAssertNotNil(tipNoDone.text(hasKey: false), "it shows without a key too")
    // ✓ hidden from page rows: the card rings the practice row and asks for its menu's Mark as done, or the key.
    let noDone = TourScript.copy(.done, cohort: .fresh, doneButton: false)
    XCTAssertEqual(noDone.anchor, .playgroundPageRow)
    XCTAssertEqual(noDone.command, .doneMainPage)
    for text in [noDone.text(hasKey: true), noDone.text(hasKey: false)] {
      XCTAssertFalse(text.contains("{done}"), text)
      XCTAssertTrue(text.contains("Mark as done"), text)
      XCTAssertLessThanOrEqual(text.count, TourScript.bodyLimit, text)
    }
    let ask = TourScript.copy(.askDew, cohort: .fresh)
    XCTAssertFalse(ask.text(hasKey: false, hasControl: false).contains("up here"), "nothing to point at: no \"up here\"")
    XCTAssertLessThanOrEqual(ask.text(hasKey: false, hasControl: false).count, TourScript.bodyLimit)
  }

  private func sentenceCount(_ text: String) -> Int {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return 0 }
    return trimmed.replacingOccurrences(of: "? ", with: ". ")
      .replacingOccurrences(of: "! ", with: ". ")
      .components(separatedBy: ". ").count
  }

  // MARK: - Game-like walkthrough mastery, skip/rush backups, deferrals & abandon

  func testRushedTourWithShowMeLeavesBackupTipsAndNetsEligible() {
    var rig = Rig(nets: true)
    rig.context.visibleAnchors = []
    rig.context.flags.remove(.sidebarFooterFree)
    rig.send(.launched(ordinary: true))
    rig.send(.setupFinished(cohort: .fresh, tour: true))
    for step in TourStep.allCases.drop(while: { $0 != TourStep.first }) where step != .finale {
      rig.send(.tourStepDone(step, performed: false), after: 5)
    }
    rig.send(.tourFinish, after: 5)
    XCTAssertEqual(rig.engine.ledger.tour.status, .completed)
    XCTAssertEqual(rig.engine.ledger.tour.practiced, [], "Show me / left-out steps grant zero practiced credit")
    rig.use(6 * 60)
    for page in 0..<5 { rig.send(.pageSwitched(page: page, via: .pointer), after: 5) }
    XCTAssertTrue(rig.engine.openChances.contains(.findPage))
    rig.send(.signal(.workspaceSwitched), after: 5)
    XCTAssertTrue(rig.engine.openChances.contains(.workspace))
    // Verify each safety net opens on schedule after a Show-me-rushed tour (15m, 20m, 30m, 60m).
    rig.use(9 * 60)
    XCTAssertTrue(rig.engine.openChances.contains(.askDew))
    rig.use(5 * 60)
    XCTAssertTrue(rig.engine.openChances.contains(.findPage))
    rig.use(10 * 60)
    XCTAssertTrue(rig.engine.openChances.contains(.markDone))
    rig.use(30 * 60)
    XCTAssertTrue(rig.engine.openChances.contains(.workspace))
  }

  func testLegacyCompletedLedgerDefaultsAllStepsPracticedWhileSkippedDefaultsEmpty() throws {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .secondsSince1970
    let completedJSON = Data(#"{"schema":1,"setupFinished":true,"tour":{"status":"completed","launchesWithoutProgress":0}}"#.utf8)
    let completed = try decoder.decode(HintLedger.self, from: completedJSON)
    XCTAssertEqual(completed.tour.practiced, TourStep.allCases, "old completed ledger does not re-teach existing finishers")
    let skippedJSON = Data(#"{"schema":1,"setupFinished":true,"tour":{"status":"skipped","launchesWithoutProgress":0}}"#.utf8)
    let skipped = try decoder.decode(HintLedger.self, from: skippedJSON)
    XCTAssertEqual(skipped.tour.practiced, [])
  }

  func testMasteredBySavedTotalsRetiresBeforeChanceOrNetOpens() {
    var ledger = HintLedger()
    ledger.setupFinished = true
    ledger.tour.status = .skipped
    ledger.tourEndedActive = 0
    ledger.totals[HintSignal.foundPageInLazySearch.rawValue] = 1
    ledger.totals[HintSignal.doneByPointer.rawValue] = 1
    ledger.totals[HintSignal.dewAgentAsked.rawValue] = 1
    ledger.totals[HintSignal.agentsHubOpened.rawValue] = 1
    var rig = Rig(ledger: ledger, nets: true)
    rig.send(.launched(ordinary: true))
    rig.use(65 * 60)
    XCTAssertFalse(rig.engine.openChances.contains(.findPage))
    XCTAssertFalse(rig.engine.openChances.contains(.markDone))
    XCTAssertFalse(rig.engine.openChances.contains(.askDew))
    XCTAssertFalse(rig.engine.openChances.contains(.workspace))
    XCTAssertEqual(rig.engine.ledger.records["find-page"]?.retired, .mastered)
    XCTAssertEqual(rig.engine.ledger.records["mark-done"]?.retired, .mastered)
    XCTAssertEqual(rig.engine.ledger.records["ask-dew"]?.retired, .mastered)
    XCTAssertEqual(rig.engine.ledger.records["workspace"]?.retired, .mastered)
  }

  func testFindPageNotMasteredByLazySearchCommandAloneAndMarkDoneNeedsClearableActivePage() {
    var rig = Rig.settled()
    rig.send(.command(.lazySearch, via: .key), after: 5)
    XCTAssertNil(rig.engine.ledger.records["find-page"]?.retired, "opening Lazy Search for a URL does not master findPage")
    for page in 0..<5 { rig.send(.pageSwitched(page: page, via: .pointer), after: 5) }
    XCTAssertTrue(rig.engine.openChances.contains(.findPage))
    rig.send(.signal(.foundPageInLazySearch), after: 5)
    XCTAssertEqual(rig.engine.ledger.records["find-page"]?.retired, .mastered)

    var doneRig = Rig.settled()
    doneRig.context.flags.remove(.activePageClearable)
    doneRig.send(.signal(.pageOpened), after: 5)
    XCTAssertFalse(doneRig.engine.openChances.contains(.markDone), "locked/non-clearable active page must not trigger markDone")
    doneRig.context.flags.insert(.activePageClearable)
    doneRig.send(.signal(.pageOpened), after: 5)
    XCTAssertTrue(doneRig.engine.openChances.contains(.markDone))
  }

  func testLookedLostIsDeferredAcrossTourAndQuiet() {
    var rig = Rig()
    rig.send(.launched(ordinary: true))
    rig.send(.setupFinished(cohort: .fresh, tour: true))
    rig.send(.signal(.lookedLost), after: 5)
    rig.send(.tourFinish, after: 10)
    rig.use(3 * 60)
    XCTAssertEqual(rig.engine.openChances, [], "held during post-tour quiet")
    rig.use(3 * 60)
    XCTAssertTrue(rig.engine.openChances.contains(.askDew), "deferred lookedLost opens after quiet")

    var quietRig = Rig()
    quietRig.send(.launched(ordinary: true))
    quietRig.send(.setupFinished(cohort: .fresh, tour: true))
    quietRig.send(.tourFinish, after: 10)
    quietRig.use(60)
    quietRig.send(.signal(.lookedLost), after: 5)
    quietRig.use(5 * 60)
    XCTAssertTrue(quietRig.engine.openChances.contains(.askDew))
    quietRig.send(.signal(.helpOpened), after: 2)
    XCTAssertEqual(quietRig.engine.ledger.records["ask-dew"]?.retired, .mastered)
  }

  func testSkipReceiptDeduplicatesAskDewNetWhileUnseenReceiptLeavesNetIntact() {
    var rig = Rig(nets: true)
    rig.send(.launched(ordinary: true))
    rig.send(.setupFinished(cohort: .fresh, tour: true))
    rig.send(.tourSkip, after: 5)
    let receipt = rig.show()!
    XCTAssertEqual(receipt.hint, .tourSkipped)
    XCTAssertEqual(rig.engine.ledger.records["ask-dew"]?.shows, 1)
    XCTAssertNil(rig.engine.ledger.records["ask-dew"]?.lastShown, "lastShown stays nil so later mastery isn't miscounted")
    XCTAssertEqual(rig.engine.ledger.impressions.count, 1)
    rig.send(.ended(token: receipt.token, .gotIt, visibleFor: 5), after: 5)
    rig.use(16 * 60)
    XCTAssertFalse(rig.engine.openChances.contains(.askDew), "15m net suppressed after skip receipt was presented")
    rig.send(.signal(.lookedLost), after: 5)
    XCTAssertTrue(rig.engine.openChances.contains(.askDew))

    var unseen = Rig(nets: true)
    unseen.send(.launched(ordinary: true))
    unseen.send(.setupFinished(cohort: .fresh, tour: true))
    unseen.context.flags.remove(.sidebarFooterFree)
    unseen.send(.tourSkip, after: 5)
    unseen.send(.activity, after: 130)
    XCTAssertEqual(unseen.engine.ledger.impressions.count, 0)
    XCTAssertEqual(unseen.engine.ledger.records["ask-dew"]?.shows ?? 0, 0)
    unseen.context.flags.insert(.sidebarFooterFree)
    // 130s already elapsed (within idleLimit), so +13m crosses the 15m net without expiring the 120s chance window.
    unseen.use(13 * 60)
    XCTAssertTrue(unseen.engine.openChances.contains(.askDew), "15m net still covers someone whose receipt expired unseen")
    XCTAssertEqual(unseen.wake()?.hint, .askDew)
  }

  func testTheTourNeverEndsOnItsOwnTime() {
    var rig = Rig()
    rig.send(.launched(ordinary: true))
    rig.send(.setupFinished(cohort: .fresh, tour: true))
    // An hour of use on the first card with no step done (a slow read, the sidebar tried out), then a last read of
    // nearly the idle limit: the tour is still there, no Skip receipt queued.
    rig.use(60 * 60)
    rig.send(.activity, after: 290)
    XCTAssertTrue(rig.engine.ledger.tour.isActive)
    XCTAssertEqual(rig.engine.ledger.tour.step, .sidebar)
    XCTAssertFalse(rig.engine.openChances.contains(.tourSkipped))
    rig.send(.tourStepDone(.sidebar, performed: true), after: 5)
    XCTAssertEqual(rig.engine.ledger.tour.step, .lazySearch)
    // On a later step, and on Ask Dew with AI on, the same.
    rig.use(30 * 60)
    XCTAssertEqual(rig.engine.ledger.tour.step, .lazySearch)
    rig.send(.tourStepDone(.lazySearch, performed: true), after: 5)
    rig.send(.tourStepDone(.done, performed: true), after: 5)
    rig.send(.tourStepDone(.workspaceRow, performed: false), after: 5)
    rig.send(.tourStepDone(.workspaces, performed: true), after: 5)
    rig.send(.tourStepDone(.split, performed: false), after: 5)
    XCTAssertEqual(rig.engine.ledger.tour.step, .askDew)
    rig.use(30 * 60)
    XCTAssertTrue(rig.engine.ledger.tour.isActive)
    XCTAssertEqual(rig.engine.ledger.stats.toursSkippedAt, [:])
  }

  func testResetTipsClearsPracticedAndDeferredSignals() {
    var rig = toured(askedDew: false)
    XCTAssertFalse(rig.engine.ledger.tour.practiced.isEmpty)
    rig.send(.reset, after: 5)
    XCTAssertEqual(rig.engine.ledger.tour.practiced, [])
  }

  func testSafetyNetWaitsForVisibleAnchorWithoutIdlePolling() {
    var rig = Rig(nets: true)
    rig.context.stats[.workspaces] = 3
    rig.context.visibleAnchors = []
    rig.send(.setupFinished(cohort: .fresh, tour: false))
    rig.send(.signal(.searchedFromAnyApp))
    rig.send(.signal(.sidebarCreateOpened))
    rig.send(.signal(.dewAgentAsked))
    rig.log = []
    rig.use(3 * 3600 + 60)
    XCTAssertTrue(rig.engine.openChances.contains(.overview), "safety net opens when eligible even before anchors are polled")
    XCTAssertFalse(rig.log.contains { if case .wake = $0 { return true }; return false },
                   "hidden anchor must not schedule 5 s retry wakeups while idle")
    rig.context.visibleAnchors = [.allWorkspacesButton]
    rig.send(.contextChanged, after: 1)
    XCTAssertEqual(rig.wake()?.hint, .overview, "once the anchor comes into view, the safety net presents")
  }

  func testCompactTipWaitsWhenSidebarFooterUnavailable() {
    var rig = Rig()
    rig.send(.setupFinished(cohort: .fresh, tour: false))
    rig.use(31 * 60)
    rig.context.flags.remove(.sidebarFooterFree)
    rig.send(.signal(.pageSavedToShelves), after: 1)
    XCTAssertTrue(rig.engine.openChances.contains(.shelves), "chance stays open while sidebar footer is hidden")
    XCTAssertNil(rig.wake(after: 3), "does not present while footer is unavailable")
    XCTAssertTrue(rig.engine.openChances.contains(.shelves), "chance is not dropped")
    rig.context.flags.insert(.sidebarFooterFree)
    rig.send(.contextChanged, after: 1)
    XCTAssertEqual(rig.wake(after: 2)?.hint, .shelves, "presents once sidebar footer becomes free")
  }

  func testReplyFromAnywhereRechecksLiveAgentQuestion() {
    var rig = Rig()
    rig.send(.setupFinished(cohort: .fresh, tour: false))
    rig.use(31 * 60)
    rig.send(.signal(.agentWaiting), after: 1)
    XCTAssertTrue(rig.engine.openChances.contains(.agentsReplyAnywhere))
    // Question answered or timed out before settle delay fires: strip must not show.
    rig.context.flags.remove(.agentQuestionWaiting)
    XCTAssertNil(rig.wake(after: 3), "does not show after waiting question cleared")
    // When a question is still waiting, it presents normally.
    rig.context.flags.insert(.agentQuestionWaiting)
    rig.send(.contextChanged, after: 1)
    XCTAssertEqual(rig.wake(after: 2)?.hint, .agentsReplyAnywhere, "presents while question is still waiting")
  }

  func testPairPagesTipStaysGatedUntilEnabledThenTriggersAndMasters() {
    var rig = toured()
    rig.send(.signal(.sideOpened), after: 5)
    rig.send(.signal(.sideOpened), after: 5)
    XCTAssertEqual(rig.engine.openChances, [], "does not fire before attached pages feature is enabled")
    rig.context.flags.insert(.attachedPagesEnabled)
    rig.send(.signal(.sideOpened), after: 5)
    XCTAssertEqual(rig.wake()?.hint, .pairPages)
    rig.send(.signal(.pagesPaired), after: 5)
    XCTAssertEqual(rig.engine.ledger.records["pair-pages"]?.retired, .mastered)
  }

  @MainActor
  func testEveryTipAndTourShortcutFollowsActiveMappingStyle() throws {
    func makeStore(_ mode: ShortcutMappingMode, singleKeys: Bool = true) -> ShortcutStore {
      var settings = CommandSettings()
      settings.shortcutMappingMode = mode
      settings.enableSingleKeyShortcuts = singleKeys
      return ShortcutStore(settings: CommandSettingsStore(persistence: InMemorySettingsPersistence(settings)),
                           remappableOrder: CommandRegistry.standard.remappableOrder)
    }
    let modern = makeStore(.modern)
    let classic = makeStore(.classic)
    let classicNoSingle = makeStore(.classic, singleKeys: false)

    // Every catalog tip with a bound command resolves its live mapping-appropriate keycaps across Modern & Classic.
    let expected: [(HintID, [String], [String])] = [
      (.focus, ["f"], ["shift", "command", "f"]),
      (.overview, ["shift", "command", "a"], ["shift", "command", "a"]),
      (.tidy, ["z"], ["command", "z"]),
      (.recentPages, ["control", "tab"], ["control", "tab"]),
      (.lazyAnywhere, ["command", "option", "n"], ["command", "option", "n"]),
      (.shelves, ["option", "b"], ["shift", "command", "b"]),
      (.popOut, ["option", "o"], ["option", "o"]),
      (.cheatSheet, ["c"], ["command", "/"]),
      (.findPage, ["space"], ["command", "t"]),
      (.markDone, ["d"], ["command", "w"]),
      (.doneKey, ["d"], ["command", "w"]),
      (.split, ["shift", "arrow.right"], ["shift", "control", "arrow.right"]),
      (.askDew, ["a"], ["command", "option", "a"]),
      (.tourSkipped, ["a"], ["command", "option", "a"]),
    ]
    for (id, modernKeys, tradKeys) in expected {
      let def = try XCTUnwrap(HintCatalog.definition(id))
      let cmd = try XCTUnwrap(def.command, "\(id) must bind a live CommandID")
      XCTAssertTrue(def.copy.staticKeys.isEmpty, "\(id) must use live command keycaps, not hardcoded staticKeys")
      let shownTrad: CommandID = cmd == .lazySearch ? .newPage : cmd
      XCTAssertEqual(modern.keycaps(for: cmd), modernKeys, "\(id) Modern")
      XCTAssertEqual(classic.keycaps(for: shownTrad), tradKeys, "\(id) Classic")
      XCTAssertEqual(classicNoSingle.keycaps(for: shownTrad), tradKeys, "\(id) Classic without single keys")
    }
    // Remapping recentPages updates its displayed shortcut immediately.
    modern.setShortcuts([Shortcut("r", [.control, .option])], for: .recentPageNext)
    XCTAssertEqual(modern.keycaps(for: .recentPageNext), ["control", "option", "r"])
  }
}
