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
