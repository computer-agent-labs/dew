@testable import DewCore
import CoreGraphics
import XCTest

final class FolderGulpPathTests: XCTestCase {
  private let start = CGPoint(x: 300, y: 500)
  private let end = CGPoint(x: 40, y: 470)
  private let content = CGRect(x: 160, y: 470, width: 280, height: 48)
  private let times = stride(from: 0.0, through: 1.0, by: 0.05).map { $0 }

  /// The value at time `x` of the cubic Bézier timing curve through (0, 0), `c1`, `c2`, (1, 1), as Core Animation
  /// evaluates a `CAMediaTimingFunction` (solve x(s) = x, return y(s)).
  private func bezier(_ x: Double, _ c1: (Double, Double), _ c2: (Double, Double)) -> Double {
    func coord(_ s: Double, _ a: Double, _ b: Double) -> Double {
      3 * (1 - s) * (1 - s) * s * a + 3 * (1 - s) * s * s * b + s * s * s
    }
    var lo = 0.0, hi = 1.0
    for _ in 0..<60 {
      let mid = (lo + hi) / 2
      if coord(mid, c1.0, c2.0) < x { lo = mid } else { hi = mid }
    }
    return coord((lo + hi) / 2, c1.1, c2.1)
  }

  func testTheCoreAnimationTimingCurveIsExactlyTheEasing() {
    let (x1, y1, x2, y2) = FolderGulpPath.caTimingControlPoints
    for t in times {
      // Exact but for the control points' Float rounding (Core Animation takes Floats).
      XCTAssertEqual(bezier(t, (Double(x1), Double(y1)), (Double(x2), Double(y2))), FolderGulpPath.eased(t), accuracy: 1e-6,
                     "t = \(t)")
    }
  }

  func testThePathStartsAtTheCursorAndEndsOnTheIconWhole() {
    XCTAssertEqual(FolderGulpPath.pivot(from: start, to: end, at: 0), start)
    XCTAssertEqual(FolderGulpPath.pivot(from: start, to: end, at: 1), end)
    XCTAssertEqual(FolderGulpPath.scale(at: 0), 1)
    XCTAssertEqual(FolderGulpPath.scale(at: 1), FolderGulpPath.endScale, accuracy: 1e-12)
    XCTAssertEqual(FolderGulpPath.opacity(at: 0), 1)
    XCTAssertEqual(FolderGulpPath.opacity(at: 0.6), 1)
    XCTAssertEqual(FolderGulpPath.opacity(at: 0.8), 0.5, accuracy: 1e-12)
    XCTAssertEqual(FolderGulpPath.opacity(at: 1), 0)
  }

  /// The old step loop's formulas (`DragPreviewPanel.gulp` before the path had its own type).
  func testThePathIsTheStepLoopsPath() {
    for t in times {
      let e = t * t
      let p = FolderGulpPath.pivot(from: start, to: end, at: t)
      XCTAssertEqual(p.x, start.x + (end.x - start.x) * e, accuracy: 1e-9)
      XCTAssertEqual(p.y, start.y + (end.y - start.y) * e, accuracy: 1e-9)
      XCTAssertEqual(FolderGulpPath.scale(at: t), 1 - 0.88 * e, accuracy: 1e-9)
      XCTAssertEqual(FolderGulpPath.opacity(at: t), t < 0.6 ? 1 : max(0, 1 - (t - 0.6) / 0.4), accuracy: 1e-12)
    }
  }

  /// The Core Animation arm: the panel's mover translated by (end − start)·e, and the preview's layer scaled with the
  /// `pivotTranslation` its anchor needs, interpolated in a straight line by the same e, put each point where the path does.
  func testATranslatedParentAndAScaledChildFollowThePath() {
    let position = CGPoint(x: content.minX, y: content.minY)  // an AppKit view's layer: anchor (0, 0)
    let endTranslation = FolderGulpPath.pivotTranslation(scale: FolderGulpPath.endScale, pivot: start, position: position)
    for t in times {
      let e = CGFloat(FolderGulpPath.eased(t))
      let s = 1 + (FolderGulpPath.endScale - 1) * e
      let child = CGVector(dx: endTranslation.dx * e, dy: endTranslation.dy * e)
      let parent = CGVector(dx: (end.x - start.x) * e, dy: (end.y - start.y) * e)
      for q in [CGPoint(x: content.minX, y: content.minY), CGPoint(x: content.maxX, y: content.maxY), start,
                CGPoint(x: content.midX, y: content.minY + 3)] {
        let scaled = CGPoint(x: position.x + s * (q.x - position.x) + child.dx, y: position.y + s * (q.y - position.y) + child.dy)
        let onScreen = CGPoint(x: scaled.x + parent.dx, y: scaled.y + parent.dy)
        let want = FolderGulpPath.place(q, from: start, to: end, at: t)
        XCTAssertEqual(onScreen.x, want.x, accuracy: 1e-9, "t = \(t), q = \(q)")
        XCTAssertEqual(onScreen.y, want.y, accuracy: 1e-9, "t = \(t), q = \(q)")
      }
    }
  }

  func testThePivotTranslationScalesAboutThePivotWhateverTheAnchor() {
    for position in [CGPoint(x: content.minX, y: content.minY), CGPoint(x: content.midX, y: content.midY)] {
      let s: CGFloat = 0.4
      let tr = FolderGulpPath.pivotTranslation(scale: s, pivot: start, position: position)
      let pivotAfter = CGPoint(x: position.x + s * (start.x - position.x) + tr.dx, y: position.y + s * (start.y - position.y) + tr.dy)
      XCTAssertEqual(pivotAfter.x, start.x, accuracy: 1e-9)
      XCTAssertEqual(pivotAfter.y, start.y, accuracy: 1e-9)
    }
  }

  /// The icon moved during the gulp: the first move's animation plus an additive one of the move since (same start,
  /// same curve) is the path to the icon's latest place, at every t; the jump as it's taken is the old loop's too.
  func testARetargetAddsTheIconsMoveOnTheSameCurve() {
    let moved = CGPoint(x: end.x + 3, y: end.y + 28)
    for t in times {
      let e = CGFloat(FolderGulpPath.eased(t))
      let first = FolderGulpPath.pivot(from: start, to: end, at: t)
      let summed = CGPoint(x: first.x + (moved.x - end.x) * e, y: first.y + (moved.y - end.y) * e)
      let want = FolderGulpPath.pivot(from: start, to: moved, at: t)
      XCTAssertEqual(summed.x, want.x, accuracy: 1e-9)
      XCTAssertEqual(summed.y, want.y, accuracy: 1e-9)
    }
  }

  func testTheCoverageHoldsThePreviewAllTheWay() {
    for target in [end, CGPoint(x: 600, y: 900), CGPoint(x: -50, y: 100)] {
      let cover = FolderGulpPath.coverage(of: content, cursor: start, end: target)
      XCTAssertTrue(cover.contains(content))
      for t in times {
        for q in [CGPoint(x: content.minX, y: content.minY), CGPoint(x: content.maxX, y: content.maxY),
                  CGPoint(x: content.minX, y: content.maxY), CGPoint(x: content.maxX, y: content.minY)] {
          let p = FolderGulpPath.place(q, from: start, to: target, at: t)
          XCTAssertTrue(cover.insetBy(dx: -1e-9, dy: -1e-9).contains(p), "t = \(t), \(p) outside \(cover)")
        }
      }
      let last = FolderGulpPath.endRect(of: content, cursor: start, end: target)
      XCTAssertEqual(last.width, content.width * FolderGulpPath.endScale, accuracy: 1e-9)
      XCTAssertTrue(last.insetBy(dx: -1e-9, dy: -1e-9).contains(target), "the cursor point ends on the icon")
    }
  }
}
