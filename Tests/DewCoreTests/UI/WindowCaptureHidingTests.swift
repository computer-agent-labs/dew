import AppKit
import XCTest
@testable import DewCore

/// A window is out of other apps' captures (`WindowCaptureHiding`) only while a holder that wants it is on screen in it,
/// and gets its own sharing back once none is: a holder in a hidden card lets it go, two holders never put back each
/// other's `.none`, and a holder moved to another window lets the first go.
@MainActor
final class WindowCaptureHidingTests: XCTestCase {
  private func window() -> NSWindow {
    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
    w.isReleasedWhenClosed = false
    return w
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
