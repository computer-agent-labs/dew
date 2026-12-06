import AppKit
import XCTest
@testable import DewCore

/// macOS 27's title-bar double-click counts only the clicks a window says count (`TitleBarDoubleClickFilter`): a
/// stand-in for the frame's own gesture (same action name) on a view in the window's frame. The window is borderless, so
/// macOS 27's real one isn't there too.
@MainActor
final class TitleBarDoubleClickFilterTests: XCTestCase {
  private final class Strip: NSView {}
  private final class Button: NSView {}

  /// The frame's double-click gesture's target; a delegate that may refuse.
  private final class Frame: NSObject, NSGestureRecognizerDelegate {
    var allows = true
    @objc func _handlePossibleDoubleClickWithModifiers(_ sender: Any?) {}
    @objc func _handleTitledFrameSingleClickGesture(_ sender: Any?) {}
    @objc func click(_ sender: Any?) {}
    func gestureRecognizer(_ recognizer: NSGestureRecognizer, shouldAttemptToRecognizeWith event: NSEvent) -> Bool { allows }
  }

  private var window: NSWindow!
  private let target = Frame()
  private let strip = Strip(frame: NSRect(x: 0, y: 260, width: 150, height: 40))
  private let button = Button(frame: NSRect(x: 150, y: 260, width: 150, height: 40))
  private let titleBar = NSView(frame: NSRect(x: 0, y: 260, width: 300, height: 40))
  private var doubleClick: NSClickGestureRecognizer!
  private var contentClick: NSClickGestureRecognizer!
  private var filter: TitleBarDoubleClickFilter!

  override func setUp() async throws {
    window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 300),
                      styleMask: [.borderless], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    let frame = try XCTUnwrap(window.contentView?.superview)
    doubleClick = NSClickGestureRecognizer(target: target, action: #selector(Frame._handlePossibleDoubleClickWithModifiers(_:)))
    doubleClick.numberOfClicksRequired = 2
    doubleClick.delegate = target
    titleBar.addGestureRecognizer(doubleClick)
    frame.addSubview(titleBar)
    frame.addSubview(strip)
    frame.addSubview(button)
    // The content's own double-click: not the title bar's.
    contentClick = NSClickGestureRecognizer(target: target, action: #selector(Frame._handlePossibleDoubleClickWithModifiers(_:)))
    window.contentView?.addGestureRecognizer(contentClick)
    filter = TitleBarDoubleClickFilter(window: window) { $0 is Strip }
    filter.prepare()
  }

  override func tearDown() async throws {
    window.close()
    window = nil
  }

  private func down(at view: NSView) throws -> NSEvent {
    try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: view.frame.midX, y: view.frame.midY),
                                     modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1,
                                     clickCount: 1, pressure: 1))
  }

  func testOnlyTheTitleBarsDoubleClickIsFiltered() {
    XCTAssertTrue(filter.isGuarding)
    XCTAssertTrue(doubleClick.delegate === filter)
    XCTAssertTrue(contentClick.delegate == nil, "the window's content keeps its own gestures")
    XCTAssertFalse(TitleBarDoubleClickFilter.isDoubleClick(NSClickGestureRecognizer(target: target, action: #selector(Frame.click(_:)))))
  }

  func testClicksOnAButtonNeverCountOnlyTheStripsDo() throws {
    XCTAssertFalse(filter.gestureRecognizer(doubleClick, shouldAttemptToRecognizeWith: try down(at: button)))
    XCTAssertTrue(filter.gestureRecognizer(doubleClick, shouldAttemptToRecognizeWith: try down(at: strip)))
  }

  func testTheGesturesOwnDelegateStillDecidesOnTheStrip() throws {
    target.allows = false
    XCTAssertFalse(filter.gestureRecognizer(doubleClick, shouldAttemptToRecognizeWith: try down(at: strip)))
  }

  func testAGestureGivenAnotherDelegateIsTakenAgainKeepingThatOne() throws {
    let other = Frame()
    other.allows = false
    doubleClick.delegate = other
    filter.prepare()
    XCTAssertTrue(doubleClick.delegate === filter)
    XCTAssertFalse(filter.gestureRecognizer(doubleClick, shouldAttemptToRecognizeWith: try down(at: strip)), "its new delegate decides")
  }

  func testAGestureGoneGetsItsDelegateBackAndOneAddedLaterIsFound() throws {
    titleBar.removeGestureRecognizer(doubleClick)
    filter.prepare()
    XCTAssertTrue(doubleClick.delegate === target, "a gesture no longer in the window has its own delegate back")
    XCTAssertFalse(filter.isGuarding)
    // The frame rebuilt a click later: still looked for.
    let again = NSClickGestureRecognizer(target: target, action: #selector(Frame._handlePossibleDoubleClickWithModifiers(_:)))
    titleBar.addGestureRecognizer(again)
    filter.prepare()
    XCTAssertTrue(again.delegate === filter)
    XCTAssertFalse(filter.gestureRecognizer(again, shouldAttemptToRecognizeWith: try down(at: button)))
  }

  func testAGestureTheFrameAddsAfterTheFirstClicksIsStillFound() throws {
    // The frame had none of its single-click gestures at the window's first clicks.
    let singles = TitleBarDoubleClickFilter(window: window, matches: TitleBarDoubleClickFilter.isSingleClick) { $0 is Strip }
    singles.prepare()
    singles.prepare()
    XCTAssertFalse(singles.isGuarding)
    let single = NSClickGestureRecognizer(target: target, action: #selector(Frame._handleTitledFrameSingleClickGesture(_:)))
    titleBar.addGestureRecognizer(single)
    singles.prepare()
    XCTAssertTrue(single.delegate === singles, "found at the next click")
    XCTAssertTrue(doubleClick.delegate === filter, "the double-click stays with its own filter")
    XCTAssertFalse(singles.gestureRecognizer(single, shouldAttemptToRecognizeWith: try down(at: button)))
    XCTAssertTrue(singles.gestureRecognizer(single, shouldAttemptToRecognizeWith: try down(at: strip)))
  }
}
