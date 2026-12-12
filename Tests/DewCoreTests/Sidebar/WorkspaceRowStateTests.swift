import XCTest
import CoreGraphics
@testable import DewCore

/// The workspace row's open / close rules (`WorkspaceRowState`): reasons overlap, suppressions win, stale animations
/// change nothing, and a dismissed row isn't reopened by the hover or hold that was already there.
final class WorkspaceRowStateTests: XCTestCase {
  private func opened(_ reasons: WorkspaceRowState.Reason...) -> WorkspaceRowState {
    var s = WorkspaceRowState()
    for r in reasons { s.add(r) }
    if case .open(let g)? = s.reconcile() { s.animationFinished(generation: g) }
    return s
  }

  func testAReasonOpensItAndItsEndClosesIt() {
    var s = WorkspaceRowState()
    XCTAssertNil(s.reconcile(), "nothing holds it: stays hidden")
    s.add(.hover)
    XCTAssertEqual(s.reconcile(), .open(generation: 1))
    XCTAssertEqual(s.phase, .opening)
    XCTAssertFalse(s.isInteractive, "no clicks or numbers while it opens")
    s.animationFinished(generation: 1)
    XCTAssertEqual(s.phase, .open)
    XCTAssertTrue(s.isInteractive)
    s.pointerLeft()
    XCTAssertEqual(s.reconcile(), .close(generation: 2))
    s.animationFinished(generation: 2)
    XCTAssertEqual(s.phase, .hidden)
  }

  func testOverlappingReasonsKeepItOpen() {
    var s = opened(.hover, .command)
    s.pointerLeft()
    XCTAssertNil(s.reconcile(), "⌘ still holds it")
    XCTAssertEqual(s.phase, .open)
    s.add(.pageDrag)
    s.commandReleased()
    XCTAssertNil(s.reconcile(), "the drag still holds it")
    s.remove(.pageDrag)
    XCTAssertEqual(s.reconcile(), .close(generation: 2))
  }

  func testAStaleAnimationEndChangesNothing() {
    var s = WorkspaceRowState()
    s.add(.hover)
    _ = s.reconcile()                       // opening, generation 1
    s.pointerLeft()
    XCTAssertEqual(s.reconcile(), .close(generation: 2))
    s.animationFinished(generation: 1)      // the open's end, after the close began
    XCTAssertEqual(s.phase, .closing, "overtaken: still closing")
    s.add(.hover)
    XCTAssertEqual(s.reconcile(), .open(generation: 3), "reversed mid-close: opens again from where it is")
    s.animationFinished(generation: 2)
    XCTAssertEqual(s.phase, .opening)
    s.animationFinished(generation: 3)
    XCTAssertEqual(s.phase, .open)
  }

  func testEditingWinsAndTheHoverLeftOnTheTitleDoesntReopenIt() {
    var s = opened(.hover)
    s.suppress(.editor)
    XCTAssertEqual(s.reconcile(), .close(generation: 2))
    XCTAssertFalse(s.add(.hover), "pointer still on the title after the name click: no hover until it leaves")
    s.unsuppress(.editor)
    XCTAssertNil(s.reconcile(), "editor closed, pointer parked: stays closed")
    s.pointerLeft()
    XCTAssertTrue(s.add(.hover))
    XCTAssertEqual(s.reconcile(), .open(generation: 3))
  }

  func testWhileEditingNothingOpensIt() {
    var s = WorkspaceRowState()
    s.suppress(.editor)
    s.add(.pinned)
    s.add(.command)
    XCTAssertNil(s.reconcile())
    XCTAssertFalse(s.wantsOpen)
  }

  func testDismissBlocksTheSameHoverAndHold() {
    var s = opened(.hover, .command)
    s.dismiss()
    XCTAssertEqual(s.reconcile(), .close(generation: 2))
    XCTAssertFalse(s.add(.hover))
    XCTAssertFalse(s.add(.command), "the same ⌘ hold doesn't reopen it")
    s.commandReleased()
    XCTAssertTrue(s.add(.command), "the next hold does")
  }

  func testPickingAWorkspaceWithCommandHeldKeepsTheRow() {
    var s = opened(.command, .hover)
    s.dismiss(keepCommand: true)
    XCTAssertNil(s.reconcile(), "⌘2, ⌘3… go on with the row out")
    XCTAssertTrue(s.has(.command))
  }

  func testDragsSurviveADismiss() {
    var s = opened(.pinned, .workspaceDrag)
    s.dismiss()
    XCTAssertNil(s.reconcile())
    XCTAssertTrue(s.has(.workspaceDrag))
  }

  func testAMenuOnlyKeepsAnOpenRow() {
    var s = WorkspaceRowState()
    XCTAssertFalse(s.add(.menu), "a menu never opens it")
    s = opened(.hover)
    XCTAssertTrue(s.add(.menu))
    s.pointerLeft()
    XCTAssertNil(s.reconcile(), "the menu keeps it while it tracks")
    s.remove(.menu)
    XCTAssertEqual(s.reconcile(), .close(generation: 2))
  }

  func testPinThenUnpin() {
    var s = opened(.pinned)
    s.dismiss()
    XCTAssertEqual(s.reconcile(), .close(generation: 2))
    XCTAssertFalse(s.add(.hover), "the icon clicked again with the pointer on it: hover waits for an exit")
  }

  func testResetClearsEverything() {
    var s = opened(.hover, .pinned, .command)
    s.suppress(.editor)
    s.reset()
    XCTAssertTrue(s.suppressions.isEmpty, "an editor closed while the setting was off doesn't keep the row suppressed")
    XCTAssertEqual(s.phase, .hidden)
    XCTAssertTrue(s.reasons.isEmpty)
    XCTAssertTrue(s.add(.hover))
  }
}

/// Two fingers sideways on the sidebar (`WorkspaceSwipeRecognizer`).
final class WorkspaceSwipeRecognizerTests: XCTestCase {
  private typealias R = WorkspaceSwipeRecognizer

  private func run(_ r: inout R, _ packets: [(CGFloat, CGFloat)], momentum: [(CGFloat, CGFloat)] = []) -> [R.Output] {
    var out: [R.Output] = []
    for (i, p) in packets.enumerated() {
      out.append(r.feed(dx: p.0, dy: p.1, phase: i == 0 ? .began : .changed, momentum: .none, precise: true))
    }
    out.append(r.feed(dx: 0, dy: 0, phase: .ended, momentum: .none, precise: true))
    for (i, p) in momentum.enumerated() {
      out.append(r.feed(dx: p.0, dy: p.1, phase: .none, momentum: i == 0 ? .began : (i == momentum.count - 1 ? .ended : .changed), precise: true))
    }
    return out
  }

  func testALeftSwipeSwitchesToTheNextOnce() {
    var r = R()
    let out = run(&r, Array(repeating: (-6, 0.5), count: 20), momentum: Array(repeating: (-10, 0), count: 5))
    XCTAssertEqual(out.filter { $0 == .commit(step: 1) }.count, 1, "one switch per gesture")
    XCTAssertFalse(out.contains(.commit(step: -1)))
    XCTAssertFalse(out.dropFirst().contains(.passThrough), "every sideways packet and its momentum is eaten")
    XCTAssertEqual(r.state, .idle, "done after the momentum")
  }

  func testARightSwipeSwitchesToThePrevious() {
    var r = R()
    let out = run(&r, Array(repeating: (6, 0), count: 10))
    XCTAssertTrue(out.contains(.commit(step: -1)))
  }

  func testAVerticalScrollIsLeftAlone() {
    var r = R()
    let out = run(&r, Array(repeating: (0.5, 6), count: 20), momentum: Array(repeating: (0, 10), count: 4))
    XCTAssertFalse(out.contains { if case .commit = $0 { return true }; return false })
    XCTAssertFalse(out.contains(.consume), "nothing of a vertical scroll is eaten")
  }

  func testADiagonalIsVertical() {
    var r = R()
    let out = run(&r, Array(repeating: (4, 3), count: 20))
    XCTAssertFalse(out.contains { if case .commit = $0 { return true }; return false }, "unclear after 16 pt: vertical")
  }

  func testAShortSwipeDoesNothing() {
    var r = R()
    let out = run(&r, Array(repeating: (-5, 0), count: 6))
    XCTAssertFalse(out.contains { if case .commit = $0 { return true }; return false }, "30 pt: under the 44 pt needed")
  }

  func testGoingBackBeforeTheThresholdCancels() {
    var r = R()
    let out = run(&r, Array(repeating: (-5, 0), count: 6) + Array(repeating: (5, 0), count: 6))
    XCTAssertFalse(out.contains { if case .commit = $0 { return true }; return false })
  }

  func testAWheelMouseNeverSwitches() {
    var r = R()
    for _ in 0..<20 {
      XCTAssertEqual(r.feed(dx: -10, dy: 0, phase: .none, momentum: .none, precise: false), .passThrough)
    }
  }

  func testAGestureBegunElsewhereIsLeftAlone() {
    var r = R()
    for _ in 0..<20 {
      XCTAssertEqual(r.feed(dx: -10, dy: 0, phase: .changed, momentum: .none, precise: true), .passThrough)
    }
  }
}

/// With fluid swipes on, the recognizer only locks the axis and hands the gesture over, once.
final class WorkspaceSwipeLockTests: XCTestCase {
  func testASidewaysGestureLocksOnceThenIsEaten() {
    var r = WorkspaceSwipeRecognizer(nativeTracking: true)
    var outs: [WorkspaceSwipeRecognizer.Output] = [r.feed(dx: -5, dy: 0, phase: .began, momentum: .none, precise: true)]
    for _ in 0..<10 { outs.append(r.feed(dx: -5, dy: 0, phase: .changed, momentum: .none, precise: true)) }
    XCTAssertEqual(outs.filter { $0 == .lock }.count, 1, "one hand-over")
    XCTAssertFalse(outs.contains { if case .commit = $0 { return true }; return false }, "no threshold switch of its own")
    XCTAssertFalse(outs.dropFirst().contains(.passThrough))
  }

  func testOldMomentumCannotEndTheNewGesture() {
    for first: CGFloat in [0, 90] {
      var r = WorkspaceSwipeRecognizer(nativeTracking: true)
      _ = r.feed(dx: first, dy: 0, phase: .began, momentum: .none, precise: true)
      _ = r.feed(dx: 0, dy: 0, phase: .none, momentum: .ended, precise: true)
      XCTAssertEqual(r.feed(dx: 15, dy: 0, phase: .changed, momentum: .none, precise: true), first == 0 ? .lock : .consume)
      XCTAssertEqual(r.feed(dx: 0, dy: 0, phase: .ended, momentum: .none, precise: true), .consume)
    }
  }

  func testAnInterruptionEndsTrackingAndDrainsWithoutAnotherSwitch() {
    typealias R = WorkspaceSwipeRecognizer
    let ends: [(R.GesturePhase, R.MomentumPhase)] = [(.cancelled, .none), (.ended, .none), (.none, .began)]
    for (phase, momentum) in ends {
      var r = R(nativeTracking: true)
      XCTAssertEqual(r.feed(dx: -90, dy: 0, phase: .began, momentum: .none, precise: true), .lock)
      XCTAssertEqual(r.feed(dx: 0, dy: 0, phase: phase, momentum: momentum, precise: false), .consume)
      XCTAssertFalse(r.isTrackingFingers)
      XCTAssertEqual(r.feed(dx: 90, dy: 0, phase: .none, momentum: .changed, precise: true), .consume)
      XCTAssertEqual(r.feed(dx: 90, dy: 0, phase: .began, momentum: .ended, precise: true), .lock)
      XCTAssertTrue(r.isTrackingFingers)
    }
  }

  func testAVerticalScrollNeverLocks() {
    var r = WorkspaceSwipeRecognizer(nativeTracking: true)
    var outs: [WorkspaceSwipeRecognizer.Output] = [r.feed(dx: 0, dy: 6, phase: .began, momentum: .none, precise: true)]
    for _ in 0..<10 { outs.append(r.feed(dx: 0.3, dy: 6, phase: .changed, momentum: .none, precise: true)) }
    XCTAssertFalse(outs.contains(.lock))
  }
}

/// The drip as one shape (`WorkspaceDripGeometry`): poured out on a neck, the neck snapped before it lands, the row at the
/// end.
final class WorkspaceDripGeometryTests: XCTestCase {
  private let g = WorkspaceDripGeometry(source: CGPoint(x: 60, y: -22), sourceRadius: 13,
                                        row: CGRect(x: 0, y: 0, width: 280, height: 36), rowCornerRadius: 10)

  /// The moving row's shadow shows only outside the shape its fill covers, at every point of the pour: the drop and its
  /// neck overlap, which an even-odd cut-out (bounds + shape) counted as outside, showing the shadow inside the drop.
  func testTheShadowsOutsideNeverReachesInsideTheShape() {
    var naiveLeaks = 0
    // Every 0.03 s, and every 0.005 s while the neck thins to a hairline and snaps (two nearly touching curves).
    let times = Array(stride(from: 0.0, through: WorkspaceDripGeometry.duration, by: 0.03))
      + Array(stride(from: WorkspaceDripGeometry.pourEnd, through: WorkspaceDripGeometry.land, by: 0.005))
    for t in times {
      let shape = g.frame(at: t).path
      let outside = WorkspaceDripGeometry.outside(of: shape, in: g.row)
      let naive = CGMutablePath()
      naive.addRect(g.row.insetBy(dx: -200, dy: -200))
      naive.addPath(shape)
      let box = shape.boundingBoxOfPath.insetBy(dx: -3, dy: -3)
      var filled = 0, wrong = 0
      for x in stride(from: box.minX, through: box.maxX, by: 1) {
        for y in stride(from: box.minY, through: box.maxY, by: 1) {
          let p = CGPoint(x: x, y: y)
          let inShape = shape.contains(p, using: .winding)
          // Within half a point of an edge (straight and diagonal neighbours) is the anti-aliased rim either way.
          let rim = [(-0.5, 0.0), (0.5, 0.0), (0.0, -0.5), (0.0, 0.5), (-0.36, -0.36), (0.36, -0.36), (-0.36, 0.36), (0.36, 0.36)]
            .map { CGPoint(x: x + $0.0, y: y + $0.1) }
          guard rim.allSatisfy({ shape.contains($0, using: .winding) == inShape }) else { continue }
          if inShape {
            filled += 1
            if outside.contains(p, using: .winding) { wrong += 1 }
            if naive.contains(p, using: .evenOdd) { naiveLeaks += 1 }
          } else if !outside.contains(p, using: .winding) {
            wrong += 1
          }
        }
      }
      XCTAssertGreaterThan(filled, 0, "t=\(t): the shape covers something")
      XCTAssertEqual(wrong, 0, "t=\(t): the shadow's outside is exactly what the fill doesn't cover")
    }
    XCTAssertGreaterThan(naiveLeaks, 0, "the drop and its neck overlap (the case the subtract is for)")
  }

  func testTheNeckJoinsThenSnaps() {
    let (early, r1, _) = g.drop(at: 0.15)
    XCTAssertNotNil(WorkspaceDripGeometry.bridge(c1: g.source, r1: 13, c2: early, r2: r1, breakFactor: WorkspaceDripGeometry.breakFactor),
                    "pouring: joined by a neck")
    let (late, r2, _) = g.drop(at: 0.33)
    XCTAssertNil(WorkspaceDripGeometry.bridge(c1: g.source, r1: 13, c2: late, r2: r2, breakFactor: WorkspaceDripGeometry.breakFactor),
                 "falling: the neck has snapped")
  }

  func testItLandsOnTheRowsMiddleAndBouncesBack() {
    let (landed, _, _) = g.drop(at: WorkspaceDripGeometry.land)
    XCTAssertEqual(landed.y, 18, accuracy: 0.01)
    let (bounce, _, squash) = g.drop(at: WorkspaceDripGeometry.land + 0.03)
    XCTAssertGreaterThan(bounce.y, 18, "pushed a little past the line")
    XCTAssertGreaterThan(squash, 0, "squashed on landing")
    let (settled, _, _) = g.drop(at: WorkspaceDripGeometry.bounceEnd)
    XCTAssertEqual(settled.y, 18, accuracy: 0.01)
  }

  func testItSpreadsBothWaysAndEndsAsTheRow() {
    let mid = g.spreadPath(at: (WorkspaceDripGeometry.spreadStart + WorkspaceDripGeometry.spreadEnd) / 2).boundingBoxOfPath
    XCTAssertLessThan(mid.minX, g.landX - 9, "grows left")
    XCTAssertGreaterThan(mid.maxX, g.landX + 9, "and right at once")
    let end = g.frame(at: WorkspaceDripGeometry.duration)
    XCTAssertTrue(end.isFinished)
    XCTAssertEqual(end.contentAlpha, 1)
    XCTAssertEqual(g.spreadPath(at: WorkspaceDripGeometry.spreadEnd).boundingBoxOfPath.insetBy(dx: -0.01, dy: -0.01).contains(g.row), true)
  }
}
