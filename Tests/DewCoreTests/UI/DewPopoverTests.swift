import AppKit
import Observation
import SwiftUI
import XCTest
@testable import DewCore

/// Dew's own popovers (`DewPopover`): where the bubble goes, and what shows and closes it.
@MainActor
final class DewPopoverTests: XCTestCase {
  private let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
  private let body = CGSize(width: 200, height: 100)
  private let radius: CGFloat = 16
  private var t: CGFloat { DewPopoverLayout.tipStyle.length }

  // MARK: Placement

  func testBelowItsAnchorWithTheTipAtTheAnchorsMiddle() {
    let anchor = CGRect(x: 400, y: 500, width: 40, height: 20)
    let layout = DewPopoverLayout.place(body: body, anchor: anchor, screen: screen, preferred: .bottom, cornerRadius: radius)
    XCTAssertEqual(layout.placement, .bottom)
    XCTAssertEqual(layout.side, .top)
    XCTAssertEqual(layout.frame, CGRect(x: 320, y: 500 - t - 100, width: 200, height: 100 + t))
    XCTAssertEqual(layout.tip, .centered(100))
  }

  func testBesideItsAnchorOnTheTrailingSide() {
    let anchor = CGRect(x: 100, y: 400, width: 200, height: 36)
    let layout = DewPopoverLayout.place(body: body, anchor: anchor, screen: screen, preferred: .trailing, cornerRadius: radius)
    XCTAssertEqual(layout.placement, .trailing)
    XCTAssertEqual(layout.side, .leading)
    XCTAssertEqual(layout.frame, CGRect(x: 300, y: 418 - 50, width: 200 + t, height: 100))
    XCTAssertEqual(layout.tip, .centered(50))   // from the bubble's top to the anchor's middle
  }

  func testTheOtherSideWhenOnlyThatOneHasRoom() {
    let low = CGRect(x: 400, y: 40, width: 40, height: 20)
    XCTAssertEqual(DewPopoverLayout.place(body: body, anchor: low, screen: screen, preferred: .bottom, cornerRadius: radius).placement, .top)
    let right = CGRect(x: 900, y: 400, width: 60, height: 20)
    let beside = DewPopoverLayout.place(body: body, anchor: right, screen: screen, preferred: .trailing, cornerRadius: radius)
    XCTAssertEqual(beside.placement, .leading)
    XCTAssertEqual(beside.side, .trailing)
    XCTAssertEqual(beside.frame.maxX, right.minX)
    // No room either way: the roomier side, kept on the screen.
    let tall = CGSize(width: 200, height: 760)   // fits neither above (740 pt) nor below (40 pt), but the screen
    let squeezed = DewPopoverLayout.place(body: tall, anchor: low, screen: screen, preferred: .bottom, cornerRadius: radius)
    XCTAssertEqual(squeezed.placement, .top)
    XCTAssertGreaterThanOrEqual(squeezed.frame.minY, screen.minY)
    XCTAssertLessThanOrEqual(squeezed.frame.maxY, screen.maxY)
    let wide = CGSize(width: 600, height: 100)   // fits neither leading (400 pt) nor trailing (560 pt)
    let sideways = DewPopoverLayout.place(body: wide, anchor: CGRect(x: 400, y: 400, width: 40, height: 20), screen: screen, preferred: .trailing, cornerRadius: radius)
    XCTAssertEqual(sideways.placement, .trailing)
    XCTAssertGreaterThanOrEqual(sideways.frame.minX, screen.minX)
    XCTAssertLessThanOrEqual(sideways.frame.maxX, screen.maxX)
  }

  func testSlidAlongToStayOnScreenTheTipTurningIntoTheCorner() {
    let anchor = CGRect(x: 0, y: 500, width: 10, height: 20)
    let layout = DewPopoverLayout.place(body: body, anchor: anchor, screen: screen, preferred: .bottom, cornerRadius: radius)
    XCTAssertEqual(layout.frame.minX, PopoverBubbleMetrics.screenMargin)
    XCTAssertEqual(layout.tip, .corner(atEnd: false))
  }

  /// The tip area (where the emboss light is left out): the tip and the seam at its base, never the body.
  func testTheTipAreaIsTheTipNotTheBody() {
    let rect = CGRect(x: 0, y: 0, width: 200, height: 100 + t)
    let centred = PopoverTipArea(bubble: PopoverBubbleShape(side: .top, tip: .centered(100), cornerRadius: radius,
                                                            style: DewPopoverLayout.tipStyle)).path(in: rect)
    XCTAssertTrue(centred.contains(CGPoint(x: 100, y: t - 2)))         // in the tip, just over its base
    XCTAssertFalse(centred.contains(CGPoint(x: 100, y: t + 20)))       // the body
    XCTAssertFalse(centred.contains(CGPoint(x: 20, y: t - 2)))         // beside the tip: outside the bubble altogether
    let tail = PopoverTipArea(bubble: PopoverBubbleShape(side: .top, tip: .corner(atEnd: true), cornerRadius: radius,
                                                         style: DewPopoverLayout.tipStyle)).path(in: rect)
    XCTAssertTrue(tail.contains(CGPoint(x: 199, y: t + 1)))            // the squared-off top-right corner
    XCTAssertFalse(tail.contains(CGPoint(x: 100, y: t + 20)))
  }

  /// Our popovers' tip is Apple's (measured on its create menu at 2x, macOS 27): 10.75 pt long, 32.2 pt across its feet,
  /// a 6 pt round point; the folder peek keeps its soft 7 pt one.
  func testTheTipIsApplesSizeWithARoundPointAndRoundFeet() {
    let a = PopoverTipStyle.Apple.self
    XCTAssertEqual(a.halfWidth * 2, 32.2, accuracy: 0.1)
    for side in [Edge.top, .bottom, .leading, .trailing] {
      let vertical = side == .top || side == .bottom
      let rect = vertical ? CGRect(x: 0, y: 0, width: 200, height: 100 + t) : CGRect(x: 0, y: 0, width: 200 + t, height: 100)
      let c: CGFloat = 50
      let bubble = PopoverBubbleShape(side: side, tip: .centered(c), cornerRadius: radius, style: .apple).path(in: rect)
      // `u` along the edge, `v` from the point towards the body, as the shape draws it.
      func at(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
        switch side {
        case .top: CGPoint(x: u, y: v)
        case .bottom: CGPoint(x: u, y: rect.maxY - v)
        case .leading: CGPoint(x: v, y: u)
        case .trailing: CGPoint(x: rect.maxX - v, y: u)
        }
      }
      // The point: round (6 pt). A sharp one as long would be 1.5 pt across a point and a half in; this one is over 7.
      // (`contains` flattens curves into chords, so these keep half a point clear of the true outline.)
      XCTAssertTrue(bubble.contains(at(c, 0.3)), "\(side)")
      XCTAssertTrue(bubble.contains(at(c + 3, 1.5)), "\(side)")
      XCTAssertFalse(bubble.contains(at(c + 3, 0.5)), "\(side)")
      // The straight sides at 46°: halfway down, the tip reaches about 7.7 pt each way.
      XCTAssertTrue(bubble.contains(at(c - 7, t / 2)), "\(side)")
      XCTAssertFalse(bubble.contains(at(c - 8.5, t / 2)), "\(side)")
      // The feet: round (7.5 pt) into the edge, ending 16.1 pt from the middle: a fifth of a point over the edge they reach
      // 14.4 pt out, where sharp ones would stop at 12.75.
      XCTAssertTrue(bubble.contains(at(c + 13.5, t - 0.2)), "\(side)")
      XCTAssertFalse(bubble.contains(at(c + a.halfWidth + 0.5, t - 0.2)), "\(side)")
    }
  }

  // MARK: Showing and closing (our glass)

  private final class Delegate: NSObject, NSPopoverDelegate {
    var heard: [String] = []
    func popoverWillShow(_ notification: Notification) { heard.append("willShow") }
    func popoverDidShow(_ notification: Notification) { heard.append("didShow") }
    func popoverWillClose(_ notification: Notification) { heard.append("willClose") }
    var onDidClose: (() -> Void)?
    func popoverDidClose(_ notification: Notification) {
      heard.append("didClose")
      onDidClose?()
    }
  }

  private func makeParent() -> (NSWindow, NSView) {
    _ = NSApplication.shared
    let parent = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 500, height: 400), styleMask: [.titled], backing: .buffered,
                          defer: false)
    parent.isReleasedWhenClosed = false
    let anchor = NSView(frame: NSRect(x: 100, y: 200, width: 60, height: 24))
    parent.contentView?.addSubview(anchor)
    return (parent, anchor)
  }

  private func makePopover(_ behavior: NSPopover.Behavior, delegate: Delegate) -> DewPopover {
    let popover = DewPopover()
    popover.behavior = behavior
    popover.animates = false
    popover.delegate = delegate
    popover.contentViewController = NSHostingController(rootView: Text("Hello").frame(width: 180, height: 60))
    return popover
  }

  func testItShowsInAChildPanelOfOurOwnThatReadsAsAPopover() throws {
    let (parent, anchor) = makeParent()
    let delegate = Delegate()
    let popover = makePopover(.transient, delegate: delegate)
    popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    defer { popover.close() }
    let window = try XCTUnwrap(popover.window)
    XCTAssertTrue(popover.isShown)
    XCTAssertTrue(window.parent === parent)
    XCTAssertTrue(window is DewPopoverWindow)
    XCTAssertTrue(String(describing: type(of: window)).contains("Popover"))   // the E2E tests find popovers by that
    XCTAssertEqual(window.accessibilityRole(), .popover)
    XCTAssertFalse(window.isOpaque)
    XCTAssertEqual(delegate.heard, ["willShow", "didShow"])
    // Below the anchor (minY of an unflipped view), its content inside the bubble, the shadow's room around it.
    let anchorOnScreen = parent.convertToScreen(anchor.convert(anchor.bounds, to: nil))
    XCTAssertEqual(window.frame.maxY, anchorOnScreen.minY, accuracy: 0.5)
    // Its shadow: a window of its own under it, round it, that lets clicks through to what's under it.
    let shadow = try XCTUnwrap(parent.childWindows?.first { $0 is DewBubbleShadowWindow })
    XCTAssertTrue(shadow.ignoresMouseEvents)
    XCTAssertEqual(shadow.frame, window.frame.insetBy(dx: -DewPopover.margin, dy: -DewPopover.margin))
    XCTAssertFalse(String(describing: type(of: shadow)).contains("Popover"))   // the tests find popovers by that
    let content = try XCTUnwrap(popover.contentViewController?.view)
    XCTAssertTrue(content.window === window)
  }

  /// Near the screen's top (Workspace Settings beside the sidebar's title): the bubble and its shadow's window stay where
  /// they're placed, the shadow exactly round the bubble (macOS kept the shadow's window below the menu bar, 20 pt off).
  func testNearTheScreensTopItsShadowStaysRoundTheBubble() throws {
    let (parent, anchor) = makeParent()
    let screen = try XCTUnwrap(parent.screen ?? NSScreen.main)
    parent.setFrameTopLeftPoint(NSPoint(x: screen.visibleFrame.minX + 40, y: screen.visibleFrame.maxY))
    // On screen, so its child windows are too (macOS only moves a window it shows).
    parent.orderFront(nil)
    defer { parent.orderOut(nil) }
    anchor.frame = NSRect(x: 100, y: parent.contentLayoutRect.maxY - 30, width: 60, height: 24)
    let popover = makePopover(.transient, delegate: Delegate())
    // Tall enough that, centred on the anchor, it would reach past the screen's top: it's kept 4 pt under it, and its
    // shadow's 8 pt room reaches past it.
    popover.contentViewController = NSHostingController(rootView: Text("Hello").frame(width: 180, height: 160))
    popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxX)
    defer { popover.close() }
    let window = try XCTUnwrap(popover.window)
    let shadow = try XCTUnwrap(parent.childWindows?.first { $0 is DewBubbleShadowWindow })
    XCTAssertTrue(shadow.isVisible)
    XCTAssertGreaterThan(shadow.frame.maxY, screen.visibleFrame.maxY)   // reaches past the top line, as placed
    XCTAssertEqual(shadow.frame, window.frame.insetBy(dx: -DewPopover.margin, dy: -DewPopover.margin))
  }

  @Observable fileprivate final class Grows { var tall = false }

  /// SwiftUI content whose size changes with nothing else drawing (a new workspace's icon picker): the bubble follows it,
  /// its glass and rim too. `NSHostingController` tells no one its `preferredContentSize` changed, so the popover kept
  /// the old size.
  func testItTakesItsSwiftUIContentsNewSize() throws {
    let (parent, anchor) = makeParent()
    let model = Grows()
    let popover = DewPopover()
    popover.animates = false
    // The body reads `model` itself, so its change reaches the hosting view and nothing else.
    popover.contentViewController = DewPopoverHostingController(rootView: GrowingContent(model: model))
    popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxX)
    defer { popover.close(); parent.close() }
    let window = try XCTUnwrap(popover.window)
    XCTAssertEqual(window.frame.height, 60, accuracy: 0.5)
    model.tall = true
    let deadline = Date().addingTimeInterval(2)
    while abs(window.frame.height - 160) > 0.5, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    XCTAssertEqual(window.frame.height, 160, accuracy: 0.5)
    let content = try XCTUnwrap(popover.contentViewController?.view)
    XCTAssertEqual(content.frame.height, 160, accuracy: 0.5)
    // The bubble's glass and rim fill the window: placed again from inside its content's layout pass, the window's view
    // took the change twice (60 → 260 pt), the bubble drawn at its top, its outline ending above the content.
    let frameView = try XCTUnwrap(window.contentView)
    XCTAssertEqual(frameView.frame, CGRect(origin: .zero, size: window.frame.size))
    for view in frameView.subviews where view !== content.superview {
      XCTAssertEqual(view.frame, frameView.bounds, "\(type(of: view))")
    }
    // Placed again the same (its content laid out again for a hover, a scroll, a keystroke) it does nothing, though its
    // layout is 190.75 pt wide and AppKit made the window 191; moved by something else, it's put back.
    let placements = popover.placements
    let frame = window.frame
    popover.reposition()
    popover.reposition()
    XCTAssertEqual(popover.placements, placements)
    window.setFrameOrigin(NSPoint(x: frame.minX + 40, y: frame.minY + 40))
    popover.reposition()
    XCTAssertEqual(popover.placements, placements + 1)
    XCTAssertEqual(window.frame, frame)
    // Shrunk, it ends at its content's size: the shrink's setFrame displays at once, and in that pass AppKit resized the
    // window from its view's constraints (60 → 100 pt), the glass 40 pt above the content.
    model.tall = false
    let shrinkDeadline = Date().addingTimeInterval(2)
    while abs(window.frame.height - 60) > 0.5, Date() < shrinkDeadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    XCTAssertEqual(window.frame.height, 60, accuracy: 0.5)
    XCTAssertEqual(content.frame.height, 60, accuracy: 0.5)
    XCTAssertEqual(frameView.frame, CGRect(origin: .zero, size: window.frame.size))
    for view in frameView.subviews where view !== content.superview {
      XCTAssertEqual(view.frame, frameView.bounds, "\(type(of: view))")
    }
  }

  private struct GrowingContent: View {
    let model: Grows
    var body: some View { Color.clear.frame(width: 180, height: model.tall ? 160 : 60) }
  }

  func testEscClosesATransientOneAndTellsTheDelegateThenItsContentLeavesTheWindow() throws {
    let (parent, anchor) = makeParent()
    let delegate = Delegate()
    let popover = makePopover(.transient, delegate: delegate)
    popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    let window = try XCTUnwrap(popover.window)
    let content = try XCTUnwrap(popover.contentViewController?.view)
    window.cancelOperation(nil)
    XCTAssertFalse(popover.isShown)
    XCTAssertNil(window.parent)
    XCTAssertTrue(parent.childWindows?.isEmpty ?? true)   // its shadow's window went too
    XCTAssertFalse(window.isVisible)
    XCTAssertNil(content.window)
    XCTAssertEqual(delegate.heard, ["willShow", "didShow", "willClose", "didClose"])
    // Shown again: the same content back in.
    popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    XCTAssertTrue(content.window === popover.window)
    popover.close()
  }

  func testAnApplicationDefinedOneStaysOnEsc() throws {
    let (_, anchor) = makeParent()
    let popover = makePopover(.applicationDefined, delegate: Delegate())
    popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    try XCTUnwrap(popover.window).cancelOperation(nil)
    XCTAssertTrue(popover.isShown)
    popover.close()
    XCTAssertFalse(popover.isShown)
  }

  func testAPressOutsideClosesItAndOneOnTheBubbleDoesNot() throws {
    let (parent, anchor) = makeParent()
    let popover = makePopover(.semitransient, delegate: Delegate())
    popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    let window = try XCTUnwrap(popover.window)
    func press(_ point: NSPoint, in w: NSWindow) -> NSEvent? {
      NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber,
                         context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
    }
    // On the bubble's middle: stays.
    let middle = NSPoint(x: window.frame.width / 2, y: window.frame.height / 2)
    popover.mouseDown(try XCTUnwrap(press(middle, in: window)))
    XCTAssertTrue(popover.isShown)
    // On the panel but off the bubble (a corner's curve): outside.
    popover.mouseDown(try XCTUnwrap(press(NSPoint(x: 2, y: 2), in: window)))
    XCTAssertFalse(popover.isShown)
    // In the parent window: outside, and it goes on to what's under it.
    popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    XCTAssertFalse(popover.mouseDown(try XCTUnwrap(press(NSPoint(x: 5, y: 5), in: parent))))
    XCTAssertFalse(popover.isShown)
    // On what it points at (its button): closes it and goes no further, so the button doesn't open it again.
    popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    let onAnchor = NSPoint(x: anchor.frame.midX, y: anchor.frame.midY)
    XCTAssertTrue(popover.mouseDown(try XCTUnwrap(press(onAnchor, in: parent))))
    XCTAssertFalse(popover.isShown)
    // Unless its anchor holds other controls: closes it and goes on.
    popover.anchorClickOnlyCloses = false
    popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    XCTAssertFalse(popover.mouseDown(try XCTUnwrap(press(onAnchor, in: parent))))
    XCTAssertFalse(popover.isShown)
  }

  func testFromTheStartOfItsCloseItTakesNoClickAndShownAgainItDoes() throws {
    let (_, anchor) = makeParent()
    let popover = makePopover(.transient, delegate: Delegate())
    popover.animates = true
    popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    let window = try XCTUnwrap(popover.window as? DewPopoverWindow)
    XCTAssertFalse(window.fading)
    popover.close()
    XCTAssertTrue(window.fading)   // through its fade, not only once it's gone
    popover.closeNow()
    popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    XCTAssertFalse(window.fading)
    popover.closeNow()
  }

  func testFadingItTakesNoNewPressButAPressBegunBeforeGetsItsRelease() throws {
    let (_, anchor) = makeParent()
    let counter = PressCounter(frame: NSRect(x: 0, y: 0, width: 180, height: 60))
    let controller = NSViewController()
    controller.view = counter
    let popover = DewPopover()
    popover.animates = true
    popover.contentViewController = controller
    popover.contentSize = counter.frame.size
    popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    let window = try XCTUnwrap(popover.window)
    let middle = NSPoint(x: window.frame.width / 2, y: window.frame.height / 2)
    func send(_ type: NSEvent.EventType) throws {
      window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: middle, modifierFlags: [], timestamp: 0,
                                                        windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                        clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)))
    }
    // Pressed, then closed: its release still comes.
    try send(.leftMouseDown)
    popover.close()
    try send(.leftMouseUp)
    XCTAssertEqual([counter.downs, counter.ups], [1, 1])
    // Pressed while it fades: nothing of it.
    try send(.leftMouseDown)
    try send(.leftMouseUp)
    XCTAssertEqual([counter.downs, counter.ups], [1, 1])
    popover.closeNow()
  }

  func testItsParentClosingClosesIt() throws {
    let (parent, anchor) = makeParent()
    let popover = makePopover(.transient, delegate: Delegate())
    popover.animates = true
    popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    parent.close()
    XCTAssertFalse(popover.isShown)
    XCTAssertTrue(popover.animates)
  }

  /// `PanelKeyboard` at the popover: with Dew in front it takes the keyboard; behind, an agent's input opens nothing (its
  /// delegate hears it close, so a binding goes back, and the agent's command hears why), and nobody's shows it without.
  func testItTakesTheKeyboardOnlyAsPanelKeyboardSays() async throws {
    let (parent, anchor) = makeParent()
    parent.orderFront(nil)
    defer { PanelKeyboard.frontOverride = nil; parent.close() }

    PanelKeyboard.frontOverride = true
    let inFront = makePopover(.transient, delegate: Delegate())
    inFront.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    XCTAssertTrue(inFront.isShown)
    XCTAssertTrue(inFront.tookKeyboard, "Dew in front")
    inFront.close()

    PanelKeyboard.frontOverride = false
    let delegate = Delegate()
    let closed = expectation(description: "the delegate hears it close")
    delegate.onDidClose = { closed.fulfill() }
    // Not kept by the test once shown, as an owner that keeps a popover only when it shows (the translator's) doesn't.
    weak var refused: DewPopover?
    let heard = await AgentInput.during { () -> String? in
      let byAgent = makePopover(.transient, delegate: delegate)
      refused = byAgent
      byAgent.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
      XCTAssertFalse(byAgent.isShown, "an agent's, with Dew behind: not opened")
      XCTAssertNil(byAgent.window)
      return AgentInput.command?.refusedKeyboard
    }
    XCTAssertEqual(heard, PanelKeyboard.refusal("a popover"), "and its command hears why")
    XCTAssertEqual(delegate.heard, [], "told on the next turn, outside the update that showed it")
    await fulfillment(of: [closed], timeout: 5)
    XCTAssertEqual(delegate.heard, ["willClose", "didClose"], "even let go: a binding goes back")
    XCTAssertNil(refused, "and it goes once told")

    let nobodys = makePopover(.transient, delegate: Delegate())
    nobodys.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    defer { nobodys.close() }
    let window = try XCTUnwrap(nobodys.window)
    XCTAssertTrue(nobodys.isShown, "nobody's, with Dew behind: shown")
    XCTAssertTrue(window.isVisible)
    XCTAssertFalse(nobodys.tookKeyboard, "without the keyboard")
    XCTAssertFalse(window.isKeyWindow)
  }
}

/// Counts the presses and releases that reach it.
private final class PressCounter: NSView {
  var downs = 0, ups = 0
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseDown(with event: NSEvent) { downs += 1 }
  override func mouseUp(with event: NSEvent) { ups += 1 }
}
