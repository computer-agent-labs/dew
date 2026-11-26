import XCTest
@testable import DewCore

@MainActor
final class PageWidthFitTests: XCTestCase {
  @MainActor private final class Page {
    let clock = ManualScheduler()
    var dragging = false
    var writes: [Double] = []
    var replies: [@MainActor (PageWidthFit.Reading) -> Void] = []
    var observing = false
    var scale: Double? = 2
    var expectedScales: [Double?] = []
    lazy var fit = PageWidthFit(scheduler: clock, dragging: { [unowned self] in dragging },
                                screenScale: { [unowned self] in scale },
                                measure: { [unowned self] expected, _, reply in
                                  expectedScales.append(expected)
                                  replies.append(reply)
                                },
                                observeLayout: { [unowned self] in observing = $0 },
                                apply: { [unowned self] in writes.append($0); return true }, changed: {})

    init(automatic: Bool = true) {
      fit.setAutomatic(automatic)
      fit.viewportChanged(width: 1000, height: 700)
      fit.setAvailability(.ready)
    }

    func settle() { clock.advance(by: .milliseconds(160)) }
    func read(_ viewport: Int, _ content: Int) {
      replies.removeFirst()(.measured(.init(viewport: viewport, content: content, deviceScale: 2)))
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

    page.clock.runAll()
    XCTAssertTrue(page.replies.isEmpty)
    XCTAssertEqual(page.writes.count, 3)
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
    page.fit.viewportChanged(width: 1020, height: 700)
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

  func testAnUnavailableFirstReadingAndAnOverCapReadingRecoverOnLayoutChange() {
    let page = Page()
    page.settle()
    page.replies.removeFirst()(.unavailable)
    page.clock.advance(by: .seconds(10))
    XCTAssertTrue(page.observing)
    XCTAssertTrue(page.replies.isEmpty, "there is no polling while the document is unmeasurable")

    page.fit.layoutChanged()
    page.settle()
    page.read(1000, 1070)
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
