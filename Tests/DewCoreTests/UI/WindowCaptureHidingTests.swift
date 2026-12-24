import AppKit
import XCTest
@testable import DewCore

/// Secrets are left out of other apps' captures by their own layer's capture mask, the window staying in
/// (`WindowCaptureHiding.hide`). Where macOS has no mask, the whole window is out instead, only while a holder that wants it
/// is on screen in it, and gets its own sharing back once none is: a holder in a hidden card lets it go, two holders never
/// put back each other's `.none`, and a holder moved to another window lets the first go.
@MainActor
final class WindowCaptureHidingTests: XCTestCase {
  private var savedMasks = true

  override func setUp() async throws {
    savedMasks = WindowCaptureHiding.masksLayers
    // The window-level tests below are the fallback's: a macOS without the mask.
    WindowCaptureHiding.masksLayers = false
  }

  override func tearDown() async throws {
    WindowCaptureHiding.masksLayers = savedMasks
  }

  private func window() -> NSWindow {
    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
    w.isReleasedWhenClosed = false
    return w
  }

  /// This macOS has the mask: a secret's layer carries it from before it's on screen, off again on request, and its holder
  /// keeps no window out of captures, nor does one that held its window before the mask counted.
  func testWithTheMaskOnlyTheSecretsLayerIsLeftOutAndTheWindowStaysIn() throws {
    WindowCaptureHiding.masksLayers = savedMasks
    try XCTSkipUnless(WindowCaptureHiding.masksLayers, "this macOS has no capture mask")
    let secret = NSTextField(), other = NSTextField()
    WindowCaptureHiding.hide(secret)
    XCTAssertTrue(WindowCaptureHiding.isHidden(secret), "masked as it's made, before any window")
    XCTAssertFalse(WindowCaptureHiding.isHidden(other))
    let w = window()
    let holder = NSView()
    holder.addSubview(secret)
    holder.addSubview(other)
    w.contentView?.addSubview(holder)
    WindowCaptureHiding.update(holder, wants: true)
    XCTAssertEqual(w.sharingType, .readOnly, "the window stays in captures")
    XCTAssertTrue(WindowCaptureHiding.isHidden(secret), "still masked in the window")
    WindowCaptureHiding.hide(secret, false)
    XCTAssertFalse(WindowCaptureHiding.isHidden(secret), "an automated run's secret: captured as any view")

    // A holder that kept its window out without the mask lets it go at its next update with it.
    WindowCaptureHiding.masksLayers = false
    WindowCaptureHiding.update(holder, wants: true)
    XCTAssertEqual(w.sharingType, .none)
    WindowCaptureHiding.masksLayers = true
    WindowCaptureHiding.update(holder, wants: true)
    XCTAssertEqual(w.sharingType, .readOnly)
  }

  func testWithoutTheMaskHideMarksNothing() {
    let secret = NSTextField()
    WindowCaptureHiding.hide(secret)
    XCTAssertFalse(WindowCaptureHiding.isHidden(secret), "the holder's window is kept out instead")
  }

  func testTwoHoldersKeepTheWindowOutUntilBothGoInEitherOrder() {
    for firstGoesFirst in [true, false] {
      let w = window()
      let first = NSView(), second = NSView()
      w.contentView?.addSubview(first)
      w.contentView?.addSubview(second)
      WindowCaptureHiding.update(first, wants: true)
      WindowCaptureHiding.update(second, wants: true)
      let (a, b) = firstGoesFirst ? (first, second) : (second, first)
      WindowCaptureHiding.update(a, wants: false)
      XCTAssertEqual(w.sharingType, .none, "the other still shows")
      WindowCaptureHiding.update(b, wants: false)
      XCTAssertEqual(w.sharingType, .readOnly, "its own sharing back, not the other holder's .none")
    }
  }

  func testAHolderMovedToAnotherWindowTakesThatOneAndLetsTheFirstGo() {
    let w1 = window(), w2 = window()
    let holder = NSView()
    w1.contentView?.addSubview(holder)
    WindowCaptureHiding.update(holder, wants: true)
    w2.contentView?.addSubview(holder)
    WindowCaptureHiding.update(holder, wants: true)
    XCTAssertEqual(w1.sharingType, .readOnly)
    XCTAssertEqual(w2.sharingType, .none)
    WindowCaptureHiding.update(holder, wants: false)
    XCTAssertEqual(w2.sharingType, .readOnly)
  }

  func testAHolderInAHiddenCardLetsTheWindowGoUntilTheCardShowsAgain() {
    let w = window()
    let card = NSView(), holder = NSView()
    card.addSubview(holder)
    w.contentView?.addSubview(card)
    WindowCaptureHiding.update(holder, wants: true)
    XCTAssertEqual(w.sharingType, .none)
    card.isHidden = true
    WindowCaptureHiding.update(holder, wants: true)
    XCTAssertEqual(w.sharingType, .readOnly, "the holder still wants it, but its card is hidden with it inside")
    card.isHidden = false
    WindowCaptureHiding.update(holder, wants: true)
    XCTAssertEqual(w.sharingType, .none)
    WindowCaptureHiding.update(holder, wants: false)
  }

  func testTheWindowsOwnSharingComesBack() {
    let w = window()
    w.sharingType = .readWrite
    let holder = NSView()
    w.contentView?.addSubview(holder)
    WindowCaptureHiding.update(holder, wants: true)
    XCTAssertEqual(w.sharingType, .none)
    WindowCaptureHiding.update(holder, wants: false)
    XCTAssertEqual(w.sharingType, .readWrite)
  }
}
