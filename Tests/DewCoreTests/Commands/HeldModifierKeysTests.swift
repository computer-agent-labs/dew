import CoreGraphics
import XCTest
@testable import DewCore

/// The runner's check for a modifier key a failed test left held (`E2EHeldModifiers.releaseLeftovers`).
final class HeldModifierKeysTests: XCTestCase {
  func testNothingHeldInAnIdleFlagsWord() {
    // What an idle Mac reports: only the non-coalesced bit.
    XCTAssertEqual(HeldModifierKeys.held(inRaw: 0x100), [])
    XCTAssertEqual(HeldModifierKeys.releaseSequence(for: CGEventFlags(rawValue: 0x100)).count, 0)
  }

  func testOtherBitsAreNotModifiers() {
    // Caps lock, fn, numeric pad and help are left alone.
    let flags: CGEventFlags = [.maskAlphaShift, .maskSecondaryFn, .maskNumericPad, .maskHelp, .maskNonCoalesced]
    XCTAssertEqual(HeldModifierKeys.held(in: flags), [])
  }

  func testCommandHeldOnATestMac() {
    // The word read on a test Mac with ⌘ stuck (2026-11-15).
    let held = HeldModifierKeys.held(inRaw: 0x20b0_0000)
    XCTAssertEqual(held.map(\.keyCode), [55])
    XCTAssertEqual(HeldModifierKeys.symbols(held), "⌘")
  }

  func testAllFourInReleaseOrder() {
    let flags: CGEventFlags = [.maskCommand, .maskShift, .maskAlternate, .maskControl]
    XCTAssertEqual(HeldModifierKeys.held(in: flags).map(\.keyCode), [59, 58, 56, 55])
    XCTAssertEqual(HeldModifierKeys.symbols(HeldModifierKeys.held(in: flags)), "⌘⇧⌥⌃")
  }

  func testReleaseTapsEachKeyAndEndsWithNoModifiers() {
    let seq = HeldModifierKeys.releaseSequence(for: [.maskCommand, .maskShift, .maskNumericPad])
    XCTAssertEqual(seq.map { $0.keyCode }, [56, 56, 55, 55])
    XCTAssertEqual(seq.map { $0.down }, [true, false, true, false])
    XCTAssertEqual(seq.map { $0.flags }, [[.maskCommand, .maskShift], [.maskCommand], [.maskCommand], []])
    XCTAssertEqual(seq.last?.flags.intersection(HeldModifierKeys.mask), [])
  }
}
