import XCTest
@testable import DewCore

/// Where a saved browser window comes back at launch (`WindowPlacement.restoredFrame`).
final class WindowPlacementTests: XCTestCase {
  /// The laptop's display (menu bar) first, as `NSScreen.screens` lists it, and a second display to its right.
  private let laptop = CGRect(x: 0, y: 0, width: 1512, height: 944)
  private let external = CGRect(x: 1512, y: -200, width: 2560, height: 1415)
  private let minSize = CGSize(width: 700, height: 400)

  private func restored(_ saved: CGRect, displays: [CGRect]? = nil) -> CGRect {
    WindowPlacement.restoredFrame(saved, displays: displays ?? [laptop, external], fallback: laptop, minSize: minSize)
  }

  func testAWindowStaysOnTheDisplayItIsMostlyOn() {
    // Mostly on the second display, a 40 pt sliver on the laptop's.
    let saved = CGRect(x: 1472, y: 100, width: 1400, height: 900)
    XCTAssertEqual(restored(saved), CGRect(x: 1512, y: 100, width: 1400, height: 900),
                   "it comes back on the second display, fitted into it, not moved onto the laptop's")
    // Mostly on the laptop's, a sliver on the second: fitted into the laptop's.
    let mostlyLaptop = CGRect(x: 200, y: 0, width: 1400, height: 900)
    XCTAssertEqual(restored(mostlyLaptop), CGRect(x: 112, y: 0, width: 1400, height: 900))
  }

  func testAWindowOnADisplayThatIsGoneComesBackOnTheMainOne() {
    let saved = CGRect(x: 1600, y: 100, width: 1800, height: 1000)
    XCTAssertEqual(restored(saved, displays: [laptop]), CGRect(x: 0, y: 0, width: 1512, height: 944),
                   "fitted into the main display, never off screen")
  }

  func testATinySavedFrameGrowsToTheMinimum() {
    XCTAssertEqual(restored(CGRect(x: 100, y: 100, width: 300, height: 200)), CGRect(x: 100, y: 100, width: 700, height: 400))
  }

  func testAWindowForADroppedPageHasItsTitleBarUnderThePointAndStaysOnItsDisplay() {
    // Left and below the laptop's: both origins negative.
    let lowerLeft = CGRect(x: -1920, y: -300, width: 1920, height: 1055)
    let size = CGSize(width: 600, height: 500)
    let cases: [(String, CGSize, CGPoint, CGRect, CGRect)] = [
      ("clear of the edges", size, CGPoint(x: 700, y: 686), laptop, CGRect(x: 400, y: 200, width: 600, height: 500)),
      ("left edge", size, CGPoint(x: 10, y: 686), laptop, CGRect(x: 0, y: 200, width: 600, height: 500)),
      ("right edge", size, CGPoint(x: 1500, y: 686), laptop, CGRect(x: 912, y: 200, width: 600, height: 500)),
      ("top edge", size, CGPoint(x: 700, y: 940), laptop, CGRect(x: 400, y: 444, width: 600, height: 500)),
      ("bottom edge", size, CGPoint(x: 700, y: 5), laptop, CGRect(x: 400, y: 0, width: 600, height: 500)),
      ("as tall as the display: across only", CGSize(width: 600, height: 944), CGPoint(x: 700, y: 100), laptop,
       CGRect(x: 400, y: 0, width: 600, height: 944)),
      ("bigger than the display: fills it", CGSize(width: 2000, height: 1200), CGPoint(x: 700, y: 100), laptop, laptop),
      ("a second display", size, CGPoint(x: 2600, y: 536), external, CGRect(x: 2300, y: 50, width: 600, height: 500)),
      ("a second display's near corner", size, CGPoint(x: 1520, y: -190), external, CGRect(x: 1512, y: -200, width: 600, height: 500)),
      ("a display left and below", size, CGPoint(x: -1000, y: 336), lowerLeft, CGRect(x: -1300, y: -150, width: 600, height: 500)),
      ("its far corner", size, CGPoint(x: -5, y: 750), lowerLeft, CGRect(x: -600, y: 255, width: 600, height: 500))
    ]
    for (name, size, point, visible, expected) in cases {
      XCTAssertEqual(WindowPlacement.droppedFrame(size: size, at: point, in: visible), expected, name)
    }
  }

  func testPagesDroppedTogetherCascadeWithEveryTitleBarShowingWhereverTheyAreLetGo() {
    let size = CGSize(width: 600, height: 500)
    func frames(_ count: Int, size: CGSize, at point: CGPoint) -> [CGRect] {
      (0..<count).map { WindowPlacement.droppedFrame(size: size, at: point, in: laptop, index: $0, of: count) }
    }
    let drops: [(String, CGPoint, [CGPoint])] = [
      ("clear of the edges", CGPoint(x: 700, y: 686), [CGPoint(x: 400, y: 200), CGPoint(x: 420, y: 156), CGPoint(x: 440, y: 112)]),
      ("top edge", CGPoint(x: 700, y: 940), [CGPoint(x: 400, y: 444), CGPoint(x: 420, y: 400), CGPoint(x: 440, y: 356)]),
      ("low: the first moves up", CGPoint(x: 900, y: 500), [CGPoint(x: 600, y: 88), CGPoint(x: 620, y: 44), CGPoint(x: 640, y: 0)]),
      ("right: the first moves left", CGPoint(x: 1500, y: 686), [CGPoint(x: 872, y: 200), CGPoint(x: 892, y: 156), CGPoint(x: 912, y: 112)]),
      ("low on the right: both", CGPoint(x: 1300, y: 500), [CGPoint(x: 872, y: 88), CGPoint(x: 892, y: 44), CGPoint(x: 912, y: 0)])
    ]
    for (name, point, expected) in drops {
      XCTAssertEqual(frames(3, size: size, at: point).map(\.origin), expected, name)
    }

    // More than there's room for: closer together, still each on the display with a frame of its own.
    let corner = CGPoint(x: 1500, y: 5)
    for (name, count, size) in [("too many", 60, size), ("as tall as the display", 3, CGSize(width: 600, height: 944))] {
      let opened = frames(count, size: size, at: corner)
      XCTAssertEqual(Set(opened.map { "\($0)" }).count, count, name)
      XCTAssertTrue(opened.allSatisfy(laptop.contains), name)
    }
    XCTAssertEqual(frames(2, size: CGSize(width: 2000, height: 1200), at: corner), [laptop, laptop], "no room at all")
  }

  func testEarlyWindowAdoptionPreservesMovesAndAppliesExpectedWhenUntouched() {
    let early = CGRect(x: 0, y: 30, width: 1280, height: 696)
    let expected = CGRect(x: 0, y: 30, width: 1280, height: 698)
    let placed = CGRect(x: 100, y: 80, width: 1000, height: 640)

    XCTAssertFalse(WindowPlacement.shouldApplyExpectedFrame(current: placed, expected: expected, earlyShown: early),
                   "a move or resize before adoption must not snap back to the saved frame")
    XCTAssertFalse(WindowPlacement.shouldApplyExpectedFrame(current: placed, expected: early, earlyShown: early),
                   "a move away from an early frame that already matched expected must be kept")
    XCTAssertFalse(WindowPlacement.shouldApplyExpectedFrame(current: early, expected: expected, earlyShown: early, earlyAdjusted: true),
                   "moving away and back to the early frame before adoption must still keep the user's frame")
    XCTAssertTrue(WindowPlacement.shouldApplyExpectedFrame(current: early, expected: expected, earlyShown: early),
                  "an untouched early window still takes the expected frame when they differ")
    XCTAssertFalse(WindowPlacement.shouldApplyExpectedFrame(current: expected, expected: expected, earlyShown: expected),
                   "an untouched early window already at expected skips setFrame")
    XCTAssertTrue(WindowPlacement.shouldApplyExpectedFrame(current: early, expected: expected, earlyShown: nil),
                  "a freshly created non-early window still corrects a frame mismatch")
    XCTAssertFalse(WindowPlacement.shouldApplyExpectedFrame(current: expected, expected: expected, earlyShown: nil),
                   "a freshly created non-early window already at expected skips setFrame")
  }
}
