#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// A touch display's fingers on a Chromium page. No Mac here has a touch display, and AppKit offers no way to make
/// direct touches, so the test stands in for AppKit's delivery: it feeds the page's own touch recognizer (on the page's
/// host view, where AppKit would find it) stand-in touches, as AppKit hands them over, and checks what the real page did.
/// What it can't show: that AppKit delivers a real finger to the recognizer, and that its mouse emulation then stays out.
extension UISuites {
  func addTouchTests(_ s: E2ESuite) {
    s.test("touch: a finger on a Chromium page taps where it lands, scrolls with fling and selects no text, pinches to zoom, long-presses for the page's menu and gives touch-action areas their moves; the mouse clicks as before",
           timeout: 90, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let ids = try await ctx.workspace(d, "Touch", tree: [("main", [])], urls: [try ctx.fixture("/touch/page.html")])
      try await ctx.clickRow(d, w, ids["main"])
      let b = try await ctx.readyBrowser(d, w, ids["main"])
      // Every Chromium page has a touch recognizer on its host view, where AppKit finds it for a direct touch.
      let recognizer = try ctx.unwrap(b.view.gestureRecognizers.first { NSStringFromClass(type(of: $0)) == "DewPageTouchRecognizer" },
                                      "the page's touch recognizer on its host view")
      let page = try ctx.unwrap(E2ETouch.pageView(in: b.view), "the page's view")

      /// A point in the page (CSS pixels from its top-left) in the window, through the view Chromium draws the page in.
      @MainActor func inWindow(_ x: Double, _ y: Double) -> NSPoint {
        page.convert(NSPoint(x: x, y: page.isFlipped ? y : page.bounds.height - y), to: nil)
      }
      @MainActor func result(_ key: String) async throws -> JSONValue { try await ctx.js(b, "window.__result.\(key)") }
      @MainActor func number(_ js: String) async throws -> Double { try await ctx.js(b, js).double ?? .nan }
      let fingers = E2ETouch(recognizer: recognizer)

      // The mouse first: a click on the button, where AppKit's own routing puts it.
      let target = try await ctx.js(b, "(r => ({x: r.left + 30, y: r.top + 20}))(document.getElementById('target').getBoundingClientRect())")
      let tx = try ctx.unwrap(target["x"].double, "the button's x"), ty = try ctx.unwrap(target["y"].double, "the button's y")
      await E2EInput.click(at: inWindow(tx, ty), in: w)
      try await ctx.waitForJS(b, "window.__result.clicks === 1", timeout: 5)
      let mouse = try await result("click")
      ctx.expectEqual(try await result("touchstart").int, 0, "a mouse click is no touch")

      // A tap at the same spot: a touch start and end, a touch pointer, and a click where the mouse's landed.
      await fingers.tap(at: inWindow(tx, ty))
      try await ctx.waitForJS(b, "window.__result.clicks === 2", timeout: 5)
      let tap = try await result("click")
      ctx.expect(abs((tap["x"].double ?? .nan) - (mouse["x"].double ?? .nan)) <= 1
                   && abs((tap["y"].double ?? .nan) - (mouse["y"].double ?? .nan)) <= 1,
                 "the tap's click lands where the mouse's did", "tap \(tap), mouse \(mouse)")
      ctx.expectEqual(try await result("touchstart").int, 1, "the tap is one touch start")
      ctx.expectEqual(try await result("touchend").int, 1, "and one touch end")
      ctx.expect(try await result("pointerTypes").array?.contains(.string("touch")) == true, "the page sees a touch pointer")

      // A quick one-finger drag up over the text: the page scrolls by about the drag, keeps going once the finger
      // lifts (fling), and no text is selected.
      let text = try await ctx.js(b, "(r => ({x: r.left + 100, y: r.top + 10}))(document.getElementById('text').getBoundingClientRect())")
      let sx = text["x"].double ?? 100, sy = (text["y"].double ?? 300) + 200
      await fingers.drag(from: inWindow(sx, sy), to: inWindow(sx, sy - 300), steps: 12, stepSeconds: 0.008)
      await ctx.sleep(0.05)
      let atLift = try await number("scrollY")
      ctx.expect(atLift >= 150, "a one-finger drag scrolls the page", "scrollY \(atLift)")
      try await ctx.waitUntil("the page keeps scrolling after the finger lifts (fling)", timeout: 3) {
        (try await number("scrollY")) > atLift + 50
      }
      ctx.expectEqual(try await ctx.js(b, "window.getSelection().toString()").string, "", "the drag selected no text")

      // A touch-action: none area gets the finger's touch and pointer moves and the page doesn't scroll for them, before
      // a long press and after one. Its touchmoves need the engine's patch 0111 (without it, a single finger's
      // touchmoves after a touchstart no listener consumed never reach the page; pointer moves do).
      let touchMovesPatch = ctx.hasChromiumPatch("touchmove-beyond-slop-on-mac")
      @MainActor func padDrag(_ when: String) async throws {
        let pad = try await ctx.js(b, "(r => ({x: r.left + 100, y: r.top + 150}))(document.getElementById('pad').getBoundingClientRect())")
        let px = pad["x"].double ?? 360, py = pad["y"].double ?? 190
        let touchMoves = try await result("padMoves").int ?? 0, pointerMoves = try await result("padPointerMoves").int ?? 0
        let scrolled = try await number("scrollY")
        await fingers.drag(from: inWindow(px, py), to: inWindow(px, py - 120), steps: 10, stepSeconds: 0.016)
        await ctx.sleep(0.3)
        let seen = "touch targets \(try await result("touchTargets")), last touch \(try await result("lastTouch")), "
          + "pad touch moves \(try await result("padMoves")), pad at \(px),\(py), scrollY before \(scrolled)"
        if touchMovesPatch {
          ctx.expect((try await result("padMoves").int ?? 0) > touchMoves, "\(when): the touch-action: none area gets the touch moves", seen)
        }
        ctx.expect((try await result("padPointerMoves").int ?? 0) > pointerMoves, "\(when): and the pointer moves", seen)
        ctx.expectEqual(try await number("scrollY"), scrolled, "\(when): and the page doesn't scroll for them")
      }
      // The fling first runs out: a scroll to the top under a fling still going would be carried on by it.
      try await ctx.waitUntil("the fling runs out", timeout: 5) {
        let a = try await number("scrollY")
        await ctx.sleep(0.15)
        return (try await number("scrollY")) == a
      }
      _ = try await ctx.js(b, "window.scrollTo(0, 0), 0")
      try await ctx.waitForJS(b, "scrollY === 0", timeout: 5)
      try await padDrag("before a long press")

      // A long press: the page's context menu event (the page keeps it, so no menu shows).
      await fingers.press(at: inWindow(tx, ty), seconds: 1.2)
      try await ctx.waitForJS(b, "window.__result.contextmenus >= 1", timeout: 5)
      try await padDrag("after a long press")

      // Two fingers spreading apart: the page zooms in (Chromium's pinch, the visual viewport's scale).
      let mid = inWindow(300, 400)
      await fingers.pinch(center: mid, from: 60, to: 260, steps: 20, stepSeconds: 0.016)
      try await ctx.waitUntil("two fingers spreading apart zoom the page in", timeout: 3) {
        (try await number("visualViewport.scale")) > 1.2
      }
      ctx.expectEqual(fingers.recognizerDown, 0, "no finger is left down")
    }
  }
}

/// Stand-in touches for a page's touch recognizer, sent the way AppKit sends them (`touchesBegan` … `touchesEnded`),
/// paced in real time: Chromium reads a gesture's speed and a long press's length from when each touch arrives.
@MainActor
struct E2ETouch {
  let recognizer: NSGestureRecognizer

  /// The view Chromium draws the page in, inside a page's host view.
  static func pageView(in view: NSView) -> NSView? {
    if NSStringFromClass(type(of: view)) == "RenderWidgetHostViewCocoa" { return view }
    for sub in view.subviews { if let found = pageView(in: sub) { return found } }
    return nil
  }

  var recognizerDown: Int { (recognizer.value(forKey: "activeContacts") as? Int) ?? -1 }

  private func send(_ touches: [Finger], _ phase: NSTouch.Phase) {
    let event = FakeTouchEvent(touches: touches.map { FakeTouch($0, phase: phase) })
    switch phase {
    case .began: recognizer.touchesBegan(with: event)
    case .moved: recognizer.touchesMoved(with: event)
    case .ended: recognizer.touchesEnded(with: event)
    default: recognizer.touchesCancelled(with: event)
    }
  }

  struct Finger { let id: Int; let at: NSPoint }

  func tap(at p: NSPoint) async {
    send([Finger(id: 1, at: p)], .began)
    try? await Task.sleep(nanoseconds: 60_000_000)
    send([Finger(id: 1, at: p)], .ended)
  }

  func press(at p: NSPoint, seconds: TimeInterval) async {
    send([Finger(id: 1, at: p)], .began)
    try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
    send([Finger(id: 1, at: p)], .ended)
  }

  func drag(from a: NSPoint, to b: NSPoint, steps: Int, stepSeconds: TimeInterval) async {
    send([Finger(id: 1, at: a)], .began)
    var last = a
    for i in 1...steps {
      try? await Task.sleep(nanoseconds: UInt64(stepSeconds * 1e9))
      let t = CGFloat(i) / CGFloat(steps)
      last = NSPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
      send([Finger(id: 1, at: last)], .moved)
    }
    send([Finger(id: 1, at: last)], .ended)
  }

  /// Two fingers on a horizontal line through `center`, `from` points apart to `to` points apart.
  func pinch(center c: NSPoint, from: CGFloat, to: CGFloat, steps: Int, stepSeconds: TimeInterval) async {
    func fingers(_ gap: CGFloat) -> [Finger] {
      [Finger(id: 1, at: NSPoint(x: c.x - gap / 2, y: c.y)), Finger(id: 2, at: NSPoint(x: c.x + gap / 2, y: c.y))]
    }
    send(fingers(from), .began)
    var gap = from
    for i in 1...steps {
      try? await Task.sleep(nanoseconds: UInt64(stepSeconds * 1e9))
      gap = from + (to - from) * CGFloat(i) / CGFloat(steps)
      send(fingers(gap), .moved)
    }
    send(fingers(gap), .ended)
  }
}

/// A direct touch at a point in the window, as AppKit would report it (`UITouchChromeTests` too).
final class FakeTouch: NSTouch, @unchecked Sendable {
  private let finger: NSNumber
  private let touchPhase: NSTouch.Phase
  private let windowPoint: NSPoint

  init(_ f: E2ETouch.Finger, phase: NSTouch.Phase) {
    finger = NSNumber(value: f.id)
    touchPhase = phase
    windowPoint = f.at
    super.init()
  }

  override var identity: any NSCopying & NSObjectProtocol { finger }
  override var phase: NSTouch.Phase { touchPhase }
  override var type: NSTouch.TouchType { .direct }
  override func location(in view: NSView?) -> NSPoint { view?.convert(windowPoint, from: nil) ?? windowPoint }
}

final class FakeTouchEvent: NSEvent, @unchecked Sendable {
  private let fingers: Set<NSTouch>

  init(touches: [NSTouch]) {
    fingers = Set(touches)
    super.init()
  }

  required init?(coder: NSCoder) { nil }

  override func touches(matching phase: NSTouch.Phase, in view: NSView?) -> Set<NSTouch> {
    fingers.filter { !$0.phase.intersection(phase).isEmpty }
  }
  override var type: NSEvent.EventType { .directTouch }
  override var modifierFlags: NSEvent.ModifierFlags { [] }
}
