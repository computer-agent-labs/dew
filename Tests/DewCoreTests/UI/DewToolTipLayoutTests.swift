import XCTest
@testable import DewCore

/// Where a tooltip's bubble goes (`DewToolTipLayout`), and when it shows (`DewToolTipTiming`). Screen points, y up.
final class DewToolTipLayoutTests: XCTestCase {
  private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
  private let body = CGSize(width: 120, height: 35)
  private let gap = DewToolTipMetrics.gap, margin = DewToolTipMetrics.screenMargin, pad = DewToolTipMetrics.pad

  private func placed(_ anchor: CGRect, _ side: DewToolTipSide, lane: CGRect? = nil, body: CGSize? = nil, screen: CGRect? = nil)
    -> DewToolTipLayout? {
    DewToolTipLayout.place(body: body ?? self.body, anchor: anchor, lane: lane, screen: screen ?? self.screen, side: side)
  }

  /// A placement that must exist.
  private func place(_ anchor: CGRect, _ side: DewToolTipSide, lane: CGRect? = nil, body: CGSize? = nil, screen: CGRect? = nil,
                     file: StaticString = #filePath, line: UInt = #line) -> DewToolTipLayout {
    guard let layout = placed(anchor, side, lane: lane, body: body, screen: screen) else {
      XCTFail("no placement", file: file, line: line)
      return DewToolTipLayout(bubble: .zero, window: .zero, side: side)
    }
    return layout
  }

  // MARK: Each side, with room

  func testBelowIsUnderTheControlAndCentred() {
    let anchor = CGRect(x: 700, y: 850, width: 28, height: 28)
    let layout = place(anchor, .below)
    XCTAssertEqual(layout.side, .below)
    XCTAssertEqual(layout.bubble.maxY, anchor.minY - gap)
    XCTAssertEqual(layout.bubble.midX, anchor.midX, accuracy: 0.5)
    XCTAssertEqual(layout.bubble.size, body)
  }

  func testAboveIsOverTheControlAndCentred() {
    let anchor = CGRect(x: 100, y: 20, width: 80, height: 24)
    let layout = place(anchor, .above)
    XCTAssertEqual(layout.side, .above)
    XCTAssertEqual(layout.bubble.minY, anchor.maxY + gap)
    XCTAssertEqual(layout.bubble.midX, anchor.midX, accuracy: 0.5)
  }

  func testTrailingIsRightOfTheControlAndLevelWithIt() {
    let anchor = CGRect(x: 10, y: 400, width: 36, height: 36)
    let layout = place(anchor, .trailing)
    XCTAssertEqual(layout.side, .trailing)
    XCTAssertEqual(layout.bubble.minX, anchor.maxX + gap)
    XCTAssertEqual(layout.bubble.midY, anchor.midY, accuracy: 0.5)
  }

  func testLeadingIsLeftOfTheControlAndLevelWithIt() {
    let anchor = CGRect(x: 1000, y: 400, width: 36, height: 36)
    let layout = place(anchor, .leading)
    XCTAssertEqual(layout.side, .leading)
    XCTAssertEqual(layout.bubble.maxX, anchor.minX - gap)
    XCTAssertEqual(layout.bubble.midY, anchor.midY, accuracy: 0.5)
  }

  // MARK: No room: the opposite side, never the other axis

  func testBelowFlipsAboveAtTheScreensBottom() {
    let anchor = CGRect(x: 700, y: 10, width: 28, height: 28)
    let layout = place(anchor, .below)
    XCTAssertEqual(layout.side, .above)
    XCTAssertEqual(layout.bubble.minY, anchor.maxY + gap)
  }

  func testAboveFlipsBelowAtTheScreensTop() {
    let anchor = CGRect(x: 700, y: 870, width: 28, height: 28)
    XCTAssertEqual(place(anchor, .above).side, .below)
  }

  func testTrailingFlipsLeadingAtTheScreensRightEdge() {
    let anchor = CGRect(x: 1390, y: 400, width: 36, height: 36)
    let layout = place(anchor, .trailing)
    XCTAssertEqual(layout.side, .leading)
    XCTAssertEqual(layout.bubble.maxX, anchor.minX - gap)
  }

  func testLeadingFlipsTrailingAtTheScreensLeftEdge() {
    let anchor = CGRect(x: 20, y: 400, width: 36, height: 36)
    XCTAssertEqual(place(anchor, .leading).side, .trailing)
  }

  func testNoRoomOnEitherSideOfTheControlGivesNoTooltip() {
    // A bubble taller than the room above and below the control: none, rather than one over the control.
    let small = CGRect(x: 0, y: 0, width: 400, height: 80)
    XCTAssertNil(placed(CGRect(x: 180, y: 34, width: 28, height: 20), .below, screen: small))
    XCTAssertNil(placed(CGRect(x: 180, y: 34, width: 28, height: 20), .above, screen: small))
    // And one too big for the screen.
    XCTAssertNil(placed(CGRect(x: 40, y: 800, width: 20, height: 20), .below, screen: CGRect(x: 0, y: 0, width: 100, height: 900)))
    XCTAssertNil(placed(CGRect(x: 40, y: 20, width: 20, height: 20), .trailing, body: CGSize(width: 120, height: 60),
                        screen: CGRect(x: 0, y: 0, width: 900, height: 50)))
  }

  // MARK: Along the control's edge: slid to stay on screen

  func testBelowSlidesLeftAtTheScreensRightEdge() {
    let anchor = CGRect(x: 1410, y: 850, width: 28, height: 28)
    let layout = place(anchor, .below)
    XCTAssertEqual(layout.side, .below)
    XCTAssertEqual(layout.bubble.maxX, screen.maxX - margin)
    XCTAssertEqual(layout.bubble.maxY, anchor.minY - gap)
  }

  func testBelowSlidesRightAtTheScreensLeftEdge() {
    let anchor = CGRect(x: 2, y: 850, width: 28, height: 28)
    XCTAssertEqual(place(anchor, .below).bubble.minX, screen.minX + margin)
  }

  func testTrailingSlidesDownAtTheScreensTop() {
    let anchor = CGRect(x: 10, y: 880, width: 36, height: 18)
    let layout = place(anchor, .trailing)
    XCTAssertEqual(layout.bubble.maxY, screen.maxY - margin)
    XCTAssertEqual(layout.bubble.minX, anchor.maxX + gap)
  }

  func testAScreenNotAtTheOrigin() {
    // A display to the left of the main one, and lower.
    let left = CGRect(x: -1920, y: -300, width: 1920, height: 1080)
    let anchor = CGRect(x: -1500, y: 740, width: 28, height: 28)
    let layout = place(anchor, .below, screen: left)
    XCTAssertEqual(layout.side, .below)
    XCTAssertEqual(layout.bubble.maxY, anchor.minY - gap)
    XCTAssertGreaterThanOrEqual(layout.bubble.minX, left.minX + margin)
    XCTAssertEqual(layout.bubble.midX, anchor.midX, accuracy: 0.5)
  }

  // MARK: The control never under its tooltip

  func testTheBubbleNeverCoversTheControlWhileASideFits() {
    for side in [DewToolTipSide.below, .above, .trailing, .leading] {
      for x in stride(from: CGFloat(0), through: 1412, by: 47) {
        for y in stride(from: CGFloat(0), through: 872, by: 31) {
          let anchor = CGRect(x: x, y: y, width: 28, height: 28)
          let layout = place(anchor, side)
          XCTAssertFalse(layout.bubble.intersects(anchor), "\(side) at \(anchor): \(layout.bubble)")
          XCTAssertTrue(screen.contains(layout.bubble), "\(side) at \(anchor): \(layout.bubble)")
        }
      }
    }
  }

  // MARK: Rows

  func testNextToAControlInARowTheBubbleClearsTheWholeRow() {
    // A page row's lock, with the row's ✓ on its right.
    let row = CGRect(x: 8, y: 500, width: 240, height: 36)
    let lock = CGRect(x: 190, y: 506, width: 24, height: 24)
    let layout = place(lock, .trailing, lane: row)
    XCTAssertEqual(layout.side, .trailing)
    XCTAssertEqual(layout.bubble.minX, row.maxX + gap)
    XCTAssertEqual(layout.bubble.midY, lock.midY, accuracy: 0.5)
    XCTAssertFalse(layout.bubble.intersects(row))
  }

  func testARowsRoomDecidesTheFlip() {
    // The row ends too near the screen's right edge for the bubble: it goes out past the row's left end.
    let row = CGRect(x: 1190, y: 500, width: 240, height: 36)
    let lock = CGRect(x: 1380, y: 506, width: 24, height: 24)
    let layout = place(lock, .trailing, lane: row)
    XCTAssertEqual(layout.side, .leading)
    XCTAssertEqual(layout.bubble.maxX, row.minX - gap)
  }

  func testWithNoRoomPastTheRowTheBubbleClearsTheControlAlone() {
    // A row as wide as the screen can spare: the bubble fits past neither of its ends, so it goes beside the control,
    // over the row, and never over the control itself.
    let narrow = CGRect(x: 0, y: 0, width: 800, height: 600)
    let row = CGRect(x: 200, y: 100, width: 400, height: 36)
    let button = CGRect(x: 550, y: 100, width: 20, height: 36)
    let layout = place(button, .trailing, lane: row, body: CGSize(width: 220, height: 35), screen: narrow)
    XCTAssertEqual(layout.side, .trailing)
    XCTAssertEqual(layout.bubble.minX, button.maxX + gap)
    XCTAssertFalse(layout.bubble.intersects(button))
    // Wider than the room on either side of the control too: no tooltip.
    XCTAssertNil(placed(CGRect(x: 390, y: 100, width: 20, height: 36), .trailing, lane: row, body: CGSize(width: 390, height: 35), screen: narrow))
  }

  func testBelowAControlInARowClearsTheRowAndStaysCentredOnTheControl() {
    let row = CGRect(x: 8, y: 500, width: 240, height: 36)
    let button = CGRect(x: 190, y: 506, width: 24, height: 24)
    let layout = place(button, .below, lane: row)
    XCTAssertEqual(layout.bubble.maxY, row.minY - gap)
    XCTAssertEqual(layout.bubble.midX, button.midX, accuracy: 0.5)
  }

  // MARK: The window

  func testTheWindowLeavesRoomForTheShadowAllAround() {
    let layout = place(CGRect(x: 700, y: 850, width: 28, height: 28), .below)
    XCTAssertEqual(layout.window, layout.bubble.insetBy(dx: -pad, dy: -pad))
    // The emboss's shadow is drawn up to 8 pt past the bubble.
    XCTAssertGreaterThanOrEqual(pad, 8)
  }

  func testTheBubbleSitsOnWholePoints() {
    // AppKit puts a window on whole points: a bubble placed between two would be drawn half a point off.
    let layout = place(CGRect(x: 700.3, y: 850.7, width: 27, height: 28), .below, body: CGSize(width: 121, height: 35))
    XCTAssertEqual(layout.bubble.minX, layout.bubble.minX.rounded())
    XCTAssertEqual(layout.bubble.minY, layout.bubble.minY.rounded())
    let beside = place(CGRect(x: 10, y: 400, width: 36, height: 38), .trailing)
    XCTAssertEqual(beside.bubble.minY, beside.bubble.minY.rounded())
  }

  // MARK: Which screen

  func testTheScreenIsTheOneHoldingTheControlsCentre() {
    let main = (frame: CGRect(x: 0, y: 0, width: 1440, height: 900), visible: CGRect(x: 0, y: 0, width: 1440, height: 875))
    let second = (frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), visible: CGRect(x: 1440, y: 0, width: 1920, height: 1055))
    let fallback = CGRect(x: 0, y: 0, width: 1, height: 1)
    // A window across both displays, the control on the second.
    XCTAssertEqual(DewToolTipLayout.screen(for: CGRect(x: 1500, y: 800, width: 28, height: 28), screens: [main, second], fallback: fallback),
                   second.visible)
    XCTAssertEqual(DewToolTipLayout.screen(for: CGRect(x: 100, y: 800, width: 28, height: 28), screens: [main, second], fallback: fallback),
                   main.visible)
    // Off every display: the window's screen.
    XCTAssertEqual(DewToolTipLayout.screen(for: CGRect(x: -500, y: -500, width: 28, height: 28), screens: [main, second], fallback: fallback),
                   fallback)
    XCTAssertNil(DewToolTipLayout.screen(for: CGRect(x: -500, y: -500, width: 28, height: 28), screens: [], fallback: nil))
  }

  // MARK: When it shows

  func testDelays() {
    let timing = DewToolTipTiming()
    XCTAssertEqual(timing.delay(for: .hint, reduceHints: false, now: 100), 0.3)
    XCTAssertEqual(timing.delay(for: .info, reduceHints: false, now: 100), 0.3)
    XCTAssertEqual(timing.delay(for: .reveal, reduceHints: false, now: 100), 0.8)
    // "Reduce hints": hints and cut-off texts wait; a "?" icon's explanation was asked for.
    XCTAssertEqual(timing.delay(for: .hint, reduceHints: true, now: 100), 1.5)
    XCTAssertEqual(timing.delay(for: .reveal, reduceHints: true, now: 100), 1.5)
    XCTAssertEqual(timing.delay(for: .info, reduceHints: true, now: 100), 0.3)
  }

  func testATooltipGoesByItselfAfterAFewSeconds() {
    XCTAssertEqual(DewToolTipTiming.lifetime(for: .hint), 5)
    // A text to read stays longer.
    XCTAssertEqual(DewToolTipTiming.lifetime(for: .reveal), 10)
    XCTAssertEqual(DewToolTipTiming.lifetime(for: .info), 10)
  }

  func testTheNextHintShowsAtOnceRightAfterOneWentAway() {
    var timing = DewToolTipTiming()
    timing.hid(at: 100)
    XCTAssertEqual(timing.delay(for: .hint, reduceHints: false, now: 100.2), 0)
    XCTAssertEqual(timing.delay(for: .info, reduceHints: false, now: 100.2), 0)
    // Half a second later it waits again.
    XCTAssertEqual(timing.delay(for: .hint, reduceHints: false, now: 100.5), 0.3)
    XCTAssertEqual(timing.delay(for: .hint, reduceHints: false, now: 103), 0.3)
  }

  func testTheNextHintShowsAtOnceWhileOneIsUp() {
    let timing = DewToolTipTiming()
    XCTAssertEqual(timing.delay(for: .hint, reduceHints: false, now: 100, anotherShown: true), 0)
  }

  func testACutOffTextAlwaysWaits() {
    var timing = DewToolTipTiming()
    timing.hid(at: 100)
    XCTAssertEqual(timing.delay(for: .reveal, reduceHints: false, now: 100.1), 0.8)
    XCTAssertEqual(timing.delay(for: .reveal, reduceHints: false, now: 100.1, anotherShown: true), 0.8)
  }

  func testWithReduceHintsNothingShowsAtOnce() {
    var timing = DewToolTipTiming()
    timing.hid(at: 100)
    XCTAssertEqual(timing.delay(for: .hint, reduceHints: true, now: 100.1, anotherShown: true), 1.5)
    XCTAssertEqual(timing.delay(for: .info, reduceHints: true, now: 100.1, anotherShown: true), 0.3)
  }

  func testAControlInsideARowAlwaysWaits() {
    // A page row's ✓ slides in under the pointer on every row it passes.
    var timing = DewToolTipTiming()
    timing.hid(at: 100)
    XCTAssertEqual(timing.delay(for: .hint, reduceHints: false, now: 100.1, inRow: true), 0.3)
    XCTAssertEqual(timing.delay(for: .hint, reduceHints: false, now: 100.1, inRow: true, anotherShown: true), 0.3)
    XCTAssertEqual(timing.delay(for: .hint, reduceHints: false, now: 100.1), 0)
  }

  func testAfterAClickTheNextOneWaitsAgain() {
    var timing = DewToolTipTiming()
    timing.hid(at: 100)
    timing.reset()
    XCTAssertEqual(timing.delay(for: .hint, reduceHints: false, now: 100.1), 0.3)
  }

  // MARK: The pointer off the control before its exit came

  func testThePointerOffItsControlIsALeaveAndCoveredIsADismissal() {
    let control = CGRect(x: 100, y: 100, width: 28, height: 28)
    func found(_ onControl: Bool, _ pointer: CGPoint, control: CGRect? = control) -> DewToolTipPointer {
      DewToolTipPointer.found(onControl: onControl, control: control, pointer: pointer, slack: 8)
    }
    XCTAssertEqual(found(true, CGPoint(x: 110, y: 110)), .onControl)
    // On the next button already (a quick move, a test's warp), the exit still to come.
    XCTAssertEqual(found(false, CGPoint(x: 150, y: 110)), .left)
    XCTAssertEqual(found(false, CGPoint(x: 110, y: 90)), .left)
    // Where the control is, within the hover's slack, but not seen there: something over it.
    XCTAssertEqual(found(false, CGPoint(x: 110, y: 110)), .lost)
    XCTAssertEqual(found(false, CGPoint(x: 134, y: 110)), .lost)
    // Hidden, or its window gone.
    XCTAssertEqual(found(false, CGPoint(x: 150, y: 110), control: nil), .lost)
  }

  @MainActor
  func testALeaveBeforeTheExitStillShowsTheNextHintAtOnce() {
    let center = DewToolTipCenter.shared
    let saved = center.timing
    defer { center.timing = saved }
    center.timing = DewToolTipTiming()
    let session = DewToolTipSession()
    session.presented = true
    defer { session.presented = false }
    center.pointerChecked(.left, session)
    let now = ProcessInfo.processInfo.systemUptime
    XCTAssertEqual(center.timing.delay(for: .hint, reduceHints: false, now: now), 0)
    // The control covered, hidden or gone: the next one waits.
    center.pointerChecked(.lost, session)
    XCTAssertNil(center.timing.lastHidAt)
    XCTAssertEqual(center.timing.delay(for: .hint, reduceHints: false, now: now), 0.3)
  }

  @MainActor
  func testAControlPassedOverOnTheWayLeavesTheTimingAsItWas() {
    // Its tooltip wasn't up yet (it would have shown at once): the one after it still shows at once.
    let center = DewToolTipCenter.shared
    let saved = center.timing
    defer { center.timing = saved }
    center.timing = DewToolTipTiming()
    let now = ProcessInfo.processInfo.systemUptime
    center.timing.hid(at: now)
    center.pointerChecked(.left, DewToolTipSession())
    XCTAssertEqual(center.timing.lastHidAt, now)
    center.pointerChecked(.onControl, DewToolTipSession())
    XCTAssertEqual(center.timing.lastHidAt, now)
  }

  @MainActor
  func testLeavingAControlInsideARowWarmsNothing() {
    let center = DewToolTipCenter.shared
    let saved = center.timing
    defer { center.timing = saved }
    center.timing = DewToolTipTiming()
    let session = DewToolTipSession()
    session.inLane = true
    session.presented = true
    defer { session.presented = false }
    center.pointerChecked(.left, session)
    XCTAssertNil(center.timing.lastHidAt)
  }

  @MainActor
  func testAPeekOpeningTakesTheShownTooltipAwayButNotOneStillWaiting() {
    // The app sees the peek open a turn late: the pointer may already be on the next control, its wait begun. The gate
    // holds that one while the peek is up, and it shows as the peek closes.
    let center = DewToolTipCenter.shared
    let saved = center.timing
    defer { center.timing = saved }
    center.timing = DewToolTipTiming()
    let shown = DewToolTipSession(), waiting = DewToolTipSession()
    defer {
      shown.end()
      waiting.end()
    }
    // Delays over at once (a hint just went), so both are ready; one is up, the other held by the gate.
    center.timing.hid(at: ProcessInfo.processInfo.systemUptime)
    shown.hover(true)
    waiting.hover(true)
    XCTAssertTrue(shown.ready && waiting.ready)
    shown.presented = true
    center.dismissShown()
    shown.presented = false
    XCTAssertFalse(shown.ready, "the shown one goes")
    XCTAssertTrue(waiting.ready, "the waiting one is still due")
    center.retryGated()
    XCTAssertEqual(waiting.retries, 1, "it shows as the peek closes")
    XCTAssertEqual(shown.retries, 0)
    // Anything else the gate reads (a modal, a drag) takes them all away.
    center.dismissAll()
    XCTAssertFalse(waiting.ready)
  }

  // MARK: Text

  @MainActor
  func testOnlyALongTitleWraps() {
    XCTAssertFalse(DewToolTipBody.wraps("Enter focus mode"))
    XCTAssertFalse(DewToolTipBody.wraps("Tidy: put related pages together"))
    XCTAssertFalse(DewToolTipBody.wraps(""))
    XCTAssertTrue(DewToolTipBody.wraps("Pin web apps for this workspace (it has its own profile, so its own applets)"))
    XCTAssertTrue(DewToolTipBody.wraps("One line\nand another"))
  }
}

/// Every tooltip in the app is Dew's own: no source file brings back macOS's `.help` tooltip or an AppKit `toolTip`.
/// The menu bar item keeps macOS's (it sits in the system's menu bar, beside every other app's).
final class DewToolTipSourceTests: XCTestCase {
  func testNoSystemTooltipsInTheSources() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources")
    let files = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }
      .filter { $0.pathExtension == "swift" }
    XCTAssertGreaterThan(files.count, 100, "the sources at \(root.path)")
    var found: [String] = []
    // The AppKit twin's menu bar item (TwinAgentStatusItem.swift) is the same item.
    for file in files where !["AgentStatusItem.swift", "TwinAgentStatusItem.swift"].contains(file.lastPathComponent) {
      let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false)
      for (index, line) in lines.enumerated() {
        let code = line.trimmingCharacters(in: .whitespaces)
        guard !code.hasPrefix("//") else { continue }
        if [".help(", ".toolTip =", ".toolTip=", "addToolTip("].contains(where: code.contains) {
          found.append("\(file.path.replacingOccurrences(of: root.path + "/", with: "")):\(index + 1)")
        }
      }
    }
    XCTAssertEqual(found, [], "use `.dewToolTip`")
  }
}
