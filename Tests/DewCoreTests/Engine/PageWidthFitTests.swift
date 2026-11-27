import XCTest
@testable import DewCore

@MainActor
final class PageWidthFitTests: XCTestCase {
  @MainActor private final class CountingScheduler: ShellScheduler {
    let clock = ManualScheduler()
    private(set) var scheduled = 0

    func schedule(after delay: Duration, _ action: @escaping @MainActor () -> Void) -> ScheduledWork {
      scheduled += 1
      return clock.schedule(after: delay, action)
    }
  }

  @MainActor private final class Page {
    let scheduler = CountingScheduler()
    var clock: ManualScheduler { scheduler.clock }
    var dragging = false
    var writes: [Double] = []
    var replies: [@MainActor (PageWidthFit.Reading) -> Void] = []
    var observing = false
    var scale: Double? = 2
    var expectedScales: [Double?] = []
    var checkedWidths: [PageWidthFit.WidthQueryCheck?] = []
    var baselineScales: [Double?] = []
    lazy var fit = PageWidthFit(scheduler: scheduler, dragging: { [unowned self] in dragging },
                                now: { [unowned self] in clock.now },
                                screenScale: { [unowned self] in scale },
                                measure: { [unowned self] expected, _, widthQueries, fitted, reply in
                                  guard let reply else { baselineScales.append(expected); return }
                                  expectedScales.append(expected)
                                  checkedWidths.append(widthQueries)
                                  replies.append { [unowned self] reading in
                                    switch reading {
                                    case .measured(let measurement): observing = fitted || measurement.overflows
                                    case .locked: observing = true
                                    case .unavailable, .timedOut: break
                                    }
                                    reply(reading)
                                  }
                                },
                                stopObservingLayout: { [unowned self] in observing = false },
                                apply: { [unowned self] in writes.append($0); return true }, changed: {})

    init(automatic: Bool = true) {
      fit.setAutomatic(automatic)
      fit.viewportChanged(width: 1000, height: 700)
      fit.setAvailability(.ready)
    }

    func settle() { clock.advance(by: .milliseconds(160)) }
    func read(_ viewport: Int, _ content: Int, cssViewport: Int? = nil, widthQueryChanges: Bool = false) {
      replies.removeFirst()(.measured(.init(viewport: viewport, content: content, deviceScale: 2,
                                           cssViewport: cssViewport, actualSizeChangesWidthQuery: widthQueryChanges)))
    }
  }

  func testOnlySmallRootOverflowCanFit() {
    let cases: [(Int, Int, Double?)] = [
      (1000, 1000, nil), (1000, 1001, 1000.0 / 1001), (1000, 1048, 1000.0 / 1048),
      (1000, 1049, nil), (600, 630, 600.0 / 630), (600, 631, nil)
    ]
    for (viewport, content, expected) in cases {
      let measurement = PageWidthFit.Measurement(viewport: viewport, content: content, deviceScale: 2)
      XCTAssertEqual(measurement.fitFactor, expected, "\(content) in \(viewport)")
    }
  }

  func testTriesRatioThenFloorAndRollsBackWithoutRepeating() {
    let page = Page()
    page.settle()
    page.read(1000, 1040)
    page.read(1040, 1050)
    page.read(1052, 1054)
    XCTAssertEqual(page.writes, [1000.0 / 1040, 0.95, 1])
    XCTAssertNil(page.fit.fittedFactor)
    XCTAssertEqual(page.baselineScales, [2], "the observer returns to Actual Size after failed trials")

    page.clock.runAll()
    XCTAssertTrue(page.replies.isEmpty)
    XCTAssertEqual(page.writes.count, 3)

    page.fit.layoutChanged()
    page.settle()
    page.read(1000, 1020)
    page.read(1020, 1020)
    XCTAssertEqual(page.fit.fittedFactor, 1000.0 / 1020)
  }

  func testHoldsFitWhileDraggingAndMovesDirectlyToTheSettledFit() {
    let page = Page()
    page.settle()
    page.read(1000, 1040)
    page.read(1040, 1040)
    let factor = 1000.0 / 1040
    XCTAssertEqual(page.fit.fittedFactor, factor)

    page.fit.setAvailability(.hidden)
    page.fit.setAvailability(.ready)
    page.settle()
    page.read(1040, 1040)
    XCTAssertEqual(page.writes, [factor])

    page.dragging = true
    for width in 1001...1020 { page.fit.viewportChanged(width: width, height: 700) }
    XCTAssertEqual(page.clock.pendingCount, 0, "there is no timer during live resize")
    page.clock.advance(by: .seconds(1))
    XCTAssertTrue(page.replies.isEmpty)
    XCTAssertEqual(page.writes, [factor])
    page.dragging = false
    page.fit.resizeInputEnded()
    page.clock.advance(by: .milliseconds(159))
    XCTAssertTrue(page.replies.isEmpty)
    page.clock.advance(by: .milliseconds(1))
    XCTAssertEqual(page.writes, [factor], "resize must first measure the currently fitted page")
    page.read(1061, 1061)
    let resizedFactor = 1020.0 / 1040
    page.read(1040, 1040)
    XCTAssertEqual(page.fit.fittedFactor, resizedFactor)
    XCTAssertEqual(page.writes, [factor, resizedFactor], "both overflowing widths use fit without a write to Actual Size")

    page.fit.viewportChanged(width: 1100, height: 700)
    page.settle()
    page.read(1122, 1122)
    page.read(1100, 1100)
    XCTAssertEqual(page.writes, [factor, resizedFactor, 1])
    XCTAssertNil(page.fit.fittedFactor)
  }

  func testKeyboardPanelResizeKeepsOnePendingSettleAndReadsAfterTheLastFrame() {
    let page = Page()
    page.settle()
    page.read(1000, 1040)
    page.read(1040, 1040)
    let before = page.scheduler.scheduled

    for width in 1001...1040 {
      page.fit.viewportChanged(width: width, height: 700)
      page.clock.advance(by: .milliseconds(8))
      if width == 1016 { XCTAssertEqual(page.scheduler.scheduled - before, 1) }
      XCTAssertTrue(page.replies.isEmpty)
    }
    page.clock.advance(by: .milliseconds(151))
    XCTAssertTrue(page.replies.isEmpty)
    page.clock.advance(by: .milliseconds(1))
    XCTAssertEqual(page.replies.count, 1)
    XCTAssertLessThan(page.scheduler.scheduled - before, 5)
  }

  func testAReadingSkippedWhileLockedRetriesWhenThePageUnlocks() {
    let page = Page()
    page.settle()
    page.replies.removeFirst()(.locked)
    page.clock.advance(by: .seconds(10))
    XCTAssertTrue(page.replies.isEmpty)
    XCTAssertTrue(page.writes.isEmpty)

    page.fit.viewportChanged(width: 1010, height: 700)
    page.settle()
    page.replies.removeFirst()(.locked)
    XCTAssertTrue(page.observing)
    page.fit.layoutChanged()
    page.settle()
    page.read(1010, 1040)
    page.read(1040, 1040)
    XCTAssertEqual(page.writes, [1010.0 / 1040])
    XCTAssertEqual(page.fit.fittedFactor, 1010.0 / 1040)
  }

  func testShrinkingAcrossAnActualSizeBreakpointDropsTheFit() {
    for (pane, fittedViewport, fittedContent) in [(980, 1000, 1020), (960, 979, 979)] {
      let page = Page()
      page.settle()
      page.read(1000, 1020)
      page.read(1020, 1020, cssViewport: 1021)
      let factor = 1000.0 / 1020
      XCTAssertEqual(page.fit.fittedFactor, factor)

      // A 990 px query changes either from the previous fit to the new fit (960 px pane)
      // or from the current fit to Actual Size (980 px pane).
      page.fit.viewportChanged(width: pane, height: 700)
      page.settle()
      XCTAssertEqual(page.checkedWidths.last.flatMap { $0 }?.actualSize, pane)
      XCTAssertEqual(page.checkedWidths.last.flatMap { $0 }?.previousFitted, 1021)
      page.read(fittedViewport, fittedContent, widthQueryChanges: true)
      XCTAssertEqual(page.writes, [factor, 1])
      if pane == 960 {
        page.clock.advance(by: .seconds(1))
        page.replies.first?(.timedOut)
        XCTAssertTrue(page.baselineScales.isEmpty)
        XCTAssertEqual(page.writes, [factor, 1], "keep Actual Size while its reply is still eligible")
        page.clock.advance(by: .milliseconds(300))
      }
      page.read(pane, pane)
      XCTAssertNil(page.fit.fittedFactor)
      page.clock.runAll()
      XCTAssertTrue(page.replies.isEmpty)
    }
  }

  func testAnInconclusiveActualSizeTrialRestoresFitWithoutReprobingTheSamePane() {
    for result in [PageWidthFit.Reading.locked, .unavailable] {
      let page = Page()
      page.settle()
      page.read(1000, 1020)
      page.read(1020, 1020)
      let factor = 1000.0 / 1020
      page.fit.viewportChanged(width: 980, height: 700)
      page.settle()
      page.read(1000, 1020, widthQueryChanges: true)
      page.replies.removeFirst()(result)
      XCTAssertEqual(page.writes, [factor, 1, factor])
      XCTAssertEqual(page.baselineScales, [2 * factor])

      page.fit.layoutChanged()
      page.settle()
      XCTAssertNil(page.checkedWidths.last.flatMap { $0 })
      page.read(1000, 1000)
      XCTAssertEqual(page.writes, [factor, 1, factor])
    }
  }

  func testStaleRepliesAndActualSizeStopOnlyAutomaticFitUntilAnotherDocument() {
    let page = Page()
    page.settle()
    page.fit.viewportChanged(width: 1100, height: 700)
    page.read(1000, 1040)
    XCTAssertTrue(page.writes.isEmpty)

    page.settle()
    page.read(1100, 1140)
    XCTAssertTrue(page.fit.cancelForManualZoom())
    page.read(1140, 1140)
    page.fit.viewportChanged(width: 1000, height: 700)
    page.clock.runAll()
    XCTAssertEqual(page.writes, [1100.0 / 1140, 1])
    XCTAssertNil(page.fit.fittedFactor)
    XCTAssertTrue(page.replies.isEmpty)

    // Fit Page Width after Actual Size fits the same document again.
    XCTAssertTrue(page.fit.canRequest)
    page.fit.request()
    page.settle()
    page.read(1000, 1030)
    page.read(1030, 1030)
    XCTAssertEqual(page.fit.fittedFactor, 1000.0 / 1030)

    page.fit.documentChanged()
    page.settle()
    page.fit.documentChanged()
    page.read(1000, 1030)
    XCTAssertEqual(page.writes.count, 4)
    page.settle()
    page.read(1000, 1020)
    page.read(1020, 1020)
    XCTAssertEqual(page.fit.fittedFactor, 1000.0 / 1020)
  }

  func testAFittedWindowMovedToAnotherDisplayExpectsThatDisplaysScale() {
    let page = Page()
    page.settle()
    page.read(1000, 1030)
    page.read(1030, 1030)
    XCTAssertEqual(page.expectedScales, [2, 2 * (1000.0 / 1030)])

    page.scale = 1
    page.fit.viewportChanged(width: 990, height: 700)
    page.settle()
    XCTAssertEqual(page.expectedScales.last ?? nil, 1000.0 / 1030)
  }

  func testWideningBackToActualSizeAcrossAScrollLockClearsTheFit() {
    let page = Page()
    page.settle()
    page.read(1000, 1030)
    page.read(1030, 1030)
    XCTAssertEqual(page.fit.fittedFactor, 1000.0 / 1030)

    page.fit.viewportChanged(width: 1100, height: 700)
    page.settle()
    page.read(1133, 1133)
    XCTAssertEqual(page.writes.last, 1)
    page.replies.removeFirst()(.locked)
    XCTAssertEqual(page.fit.fittedFactor, 1000.0 / 1030)

    page.fit.layoutChanged()
    page.settle()
    page.read(1100, 1100)
    XCTAssertNil(page.fit.fittedFactor)
  }

  func testAutomaticSettingOffLeavesManualFitAvailableAndClearsInFlightWork() {
    let page = Page(automatic: false)
    page.clock.runAll()
    XCTAssertTrue(page.replies.isEmpty)
    page.fit.request()
    page.settle()
    page.read(1000, 1030)
    page.read(1030, 1030)
    XCTAssertNotNil(page.fit.fittedFactor)

    page.fit.setAutomatic(true)
    page.fit.setAutomatic(false)
    page.clock.runAll()
    XCTAssertEqual(page.writes, [1000.0 / 1030, 1])
    XCTAssertNil(page.fit.fittedFactor)
    XCTAssertTrue(page.replies.isEmpty)
  }

  func testResizeAcrossBreakpointUsesOnlyTheNewLayoutsOverflow() {
    let page = Page()
    page.fit.viewportChanged(width: 1520, height: 700)
    page.settle()
    page.read(1520, 1546)
    page.read(1546, 1547)
    page.read(1600, 1600)
    XCTAssertEqual(page.fit.fittedFactor, 0.95)

    // The previous 1546px content would fail the cap at 1280. At 95%, the new
    // 1322px contents are already inside the new CSS viewport, so keep the fit.
    page.fit.viewportChanged(width: 1280, height: 700)
    page.settle()
    page.read(1347, 1347)
    XCTAssertEqual(page.fit.fittedFactor, 0.95)
    XCTAssertEqual(page.writes, [1520.0 / 1546, 0.95])
  }

  func testAStallUsesOneLateReplyThenStopsUntilARealTrigger() {
    let page = Page()
    page.settle()
    page.clock.advance(by: .seconds(1))
    page.replies.first?(.timedOut)
    page.clock.advance(by: .milliseconds(300))
    page.read(1000, 1020)
    XCTAssertEqual(page.writes, [1000.0 / 1020])

    // The verification is slow too. Its late reply may update the observer but cannot refit.
    page.clock.advance(by: .seconds(1))
    page.replies.first?(.timedOut)
    XCTAssertEqual(page.writes, [1000.0 / 1020, 1])
    XCTAssertEqual(page.baselineScales, [2])
    page.clock.advance(by: .milliseconds(300))
    page.read(1020, 1020)
    page.clock.advance(by: .seconds(10))
    XCTAssertNil(page.fit.fittedFactor)
    XCTAssertTrue(page.replies.isEmpty)
    XCTAssertEqual(page.expectedScales.count, 2, "neither late reply starts another sampling cycle")

    page.fit.viewportChanged(width: 1001, height: 700)
    page.settle()
    page.read(1001, 1020)
    page.clock.advance(by: .seconds(1))
    page.replies.first?(.timedOut)
    page.clock.advance(by: .milliseconds(300))
    page.read(1020, 1020)
    XCTAssertEqual(page.fit.fittedFactor, 1001.0 / 1020, "a resize gives the new decision its own grace period")
  }

  func testAnUnavailableSampleWaitsForARealLayoutChange() {
    let page = Page()
    page.settle()
    page.replies.removeFirst()(.unavailable)
    page.clock.advance(by: .seconds(10))
    XCTAssertTrue(page.replies.isEmpty, "there is no polling while the document is unmeasurable")

    page.fit.layoutChanged()
    page.settle()
    page.read(1000, 1070)
    XCTAssertTrue(page.observing)
    page.clock.advance(by: .seconds(10))
    XCTAssertTrue(page.replies.isEmpty)
    XCTAssertTrue(page.writes.isEmpty, "overflow is still over the cap")

    page.fit.layoutChanged()
    page.settle()
    page.read(1000, 1040)
    page.read(1040, 1040)
    XCTAssertEqual(page.fit.fittedFactor, 1000.0 / 1040)
  }

  func testLateOverflowGetsOneFloorRetryAndFullscreenSuspendsFit() {
    let page = Page()
    page.settle()
    page.read(1000, 1000)
    page.fit.layoutChanged()
    page.settle()
    page.read(1000, 1020)
    page.read(1020, 1020)
    page.fit.layoutChanged()
    page.settle()
    page.read(1020, 1022)
    page.read(1022, 1023)
    page.read(1052, 1052)
    XCTAssertEqual(page.fit.fittedFactor, 0.95)
    page.fit.setAvailability(.suspended)
    XCTAssertFalse(page.observing)
    page.fit.layoutChanged()
    page.clock.runAll()
    XCTAssertEqual(page.writes, [1000.0 / 1020, 1000.0 / 1022, 0.95, 1])
    XCTAssertNil(page.fit.fittedFactor)
    XCTAssertTrue(page.replies.isEmpty)
  }
}
