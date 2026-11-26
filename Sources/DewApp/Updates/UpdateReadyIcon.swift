import DewCore
import SwiftUI

/// The Update ready card's icon (the pick, 2026-10-30): a Fig browser window with a Mandarin page behind it
/// and a Mandarin badge with a white arrow on its corner. Drawn from a QuiverAI sketch on a 64-point canvas; the layout
/// box is the window and page (x 6.5…58.5, y 12…52, 19 × 14.6 pt next to 13 pt text) and the badge reaches past its
/// top-right corner. Each time `play` changes it plays in stages (2026-10-30): after `lead` (the card's
/// own entrance), the page tilts out from behind the window, then the badge pops onto the corner, then the arrow hops
/// up in it (1.6 s after `lead`). Reduce Motion shows it at rest.
struct UpdateReadyIcon: View {
  /// Bumped to play the animation (the card appearing, the pointer entering it).
  let play: Int
  /// Seconds before the page moves: the card's entrance when it appears, none on hover.
  let lead: Double
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private static let scale: CGFloat = 19 / 52
  /// The drawn area in sketch points: the layout box plus the badge above and to the right (at its 1.2× pop too).
  private static let canvas = CGRect(x: 6.5, y: -2, width: 62.5, height: 54)

  var body: some View {
    Color.clear
      .frame(width: 52 * Self.scale, height: 40 * Self.scale)
      .overlay(alignment: .bottomLeading) {
        // No animator under Reduce Motion: switching it on or off mid-card doesn't play the animation.
        if reduceMotion {
          canvas(Motion())
        } else {
          animated
        }
      }
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }

  private func canvas(_ motion: Motion) -> some View {
    Canvas { context, _ in draw(motion, in: &context) }
      .frame(width: Self.canvas.width * Self.scale, height: Self.canvas.height * Self.scale)
  }

  private var animated: some View {
    KeyframeAnimator(initialValue: Motion(), trigger: play) { motion in
      canvas(motion)
    } keyframes: { _ in
      // Page 0…0.6 s after the lead, badge 0.75…1.2 s, arrow 1.15…1.6 s.
      // At the app's length (`DewCore.Motion`), the lead included; the springs too (their 0.5 s, as `.snappy` / `.bouncy`
      // have by default), so they come to rest within their shorter keyframe as before.
      let m = DewCore.Motion.duration
      let wait = max(m(lead), 0.001)
      KeyframeTrack(\.page) {
        MoveKeyframe(-12)
        LinearKeyframe(-12, duration: wait)
        SpringKeyframe(0, duration: m(0.6), spring: .snappy(duration: m(0.5), extraBounce: 0.12))
      }
      KeyframeTrack(\.tilt) {
        MoveKeyframe(-16)
        LinearKeyframe(-16, duration: wait)
        SpringKeyframe(0, duration: m(0.6), spring: .bouncy(duration: m(0.5), extraBounce: 0.1))
      }
      KeyframeTrack(\.badge) {
        MoveKeyframe(0.01)
        LinearKeyframe(0.01, duration: wait + m(0.75))
        CubicKeyframe(1.2, duration: m(0.28))
        CubicKeyframe(1, duration: m(0.17))
      }
      KeyframeTrack(\.arrow) {
        MoveKeyframe(7)
        LinearKeyframe(7, duration: wait + m(1.15))
        CubicKeyframe(-2.5, duration: m(0.3))
        CubicKeyframe(0, duration: m(0.15))
      }
      KeyframeTrack(\.arrowOpacity) {
        MoveKeyframe(0)
        LinearKeyframe(0, duration: wait + m(1.15))
        LinearKeyframe(1, duration: m(0.18))
      }
    }
  }

  /// Offsets in sketch points (tilt in degrees); at rest everything is in place.
  private struct Motion {
    var page: CGFloat = 0
    var tilt: Double = 0
    var badge: CGFloat = 1
    var arrow: CGFloat = 0
    var arrowOpacity: Double = 1
  }

  // The sketch's colours, the same in light and dark: the catalog's mandarin and fig, their light values.
  private static let mandarin = BrandColor.mandarin.color(dark: false)
  private static let fig = BrandColor.fig.color(dark: false)
  private static let paper = Color(white: 0.984)

  private func draw(_ motion: Motion, in context: inout GraphicsContext) {
    context.scaleBy(x: Self.scale, y: Self.scale)
    context.translateBy(x: -Self.canvas.minX, y: -Self.canvas.minY)

    // The page swings out around its bottom-left corner, which stays behind the window.
    var page = context
    page.translateBy(x: motion.page + 42.3, y: 49)
    page.rotate(by: .degrees(motion.tilt))
    page.translateBy(x: -42.3, y: -49)
    page.fill(Self.page, with: .color(Self.mandarin))

    context.fill(Self.window, with: .color(Self.fig))
    for (x, y) in [(14.29, 22.07), (19.76, 21.56), (25.28, 20.97)] {
      let dot = Path(ellipseIn: CGRect(x: x - 1.875, y: y - 1.875, width: 3.75, height: 3.75))
      context.fill(dot, with: .color(Self.paper))
    }
    context.fill(Self.pane, with: .color(Self.paper))

    var badge = context
    badge.translateBy(x: 50, y: 16)
    badge.scaleBy(x: motion.badge, y: motion.badge)
    badge.translateBy(x: -50, y: -16)
    let circle = Path(ellipseIn: CGRect(x: 36.5, y: 2.5, width: 27, height: 27))
    badge.fill(circle, with: .color(Self.mandarin))
    badge.stroke(circle, with: .color(Self.paper), lineWidth: 3)

    var arrow = badge
    arrow.opacity = motion.arrowOpacity
    arrow.translateBy(x: 0, y: motion.arrow)
    let line = StrokeStyle(lineWidth: 4.2, lineCap: .round, lineJoin: .round)
    arrow.stroke(Self.arrow, with: .color(.white), style: line)
  }

  private static let arrow = Path { p in
    p.move(to: CGPoint(x: 50, y: 22.5))
    p.addLine(to: CGPoint(x: 50, y: 10))
    p.move(to: CGPoint(x: 44.6, y: 15.2))
    p.addLine(to: CGPoint(x: 50, y: 9.8))
    p.addLine(to: CGPoint(x: 55.4, y: 15.2))
  }

  private static let page = sketch(start: (57.01, 26.42), [
    .curve(55.522, 39.71, 56.882, 29.068, 56.242, 33.164), .curve(54.634, 44.158, 55.322, 41.422, 55.066, 42.982),
    .curve(47.138, 49.214, 53.338, 47.606, 50.49, 49.278), .line(42.33, 49.054), .line(49.066, 17.674),
    .curve(57.01, 26.426, 54.538, 17.898, 57.218, 21.714),
  ])

  private static let window = sketch(start: (52.34, 37.39), [
    .curve(51.908, 42.766, 52.476, 39.454, 52.38, 41.246), .curve(43.076, 49.03, 50.74, 46.63, 47.284, 48.934),
    .curve(17.966, 50.038, 34.636, 49.246, 25.566, 49.67), .curve(8.486, 41.478, 12.942, 50.286, 9.102, 47.15),
    .curve(7.558, 28.948, 8.15, 38.406, 7.838, 33.134), .curve(7.918, 22.924, 7.406, 26.596, 7.502, 24.604),
    .curve(15.982, 15.82, 8.974, 18.676, 11.878, 16.196), .curve(40.602, 13.916, 23.638, 15.1, 34.232, 14.244),
    .curve(45.954, 14.74, 42.794, 13.804, 44.554, 14.06), .curve(50.866, 21.796, 48.626, 16.012, 50.234, 18.524),
    .curve(51.738, 29.972, 51.282, 23.948, 51.482, 26.756), .curve(52.346, 37.388, 51.938, 32.54, 52.202, 35.26),
  ])

  private static let pane = sketch(start: (48.98, 39.06), [
    .curve(43.356, 45.452, 49.236, 42.78, 46.62, 45.34), .curve(17.496, 46.676, 34.772, 45.82, 23.626, 46.556),
    .curve(11.848, 41.332, 14.496, 46.748, 12.12, 44.46), .curve(11.016, 31.132, 11.584, 38.004, 11.232, 33.692),
    .curve(14.8, 27.156, 10.8, 28.516, 11.936, 27.412), .curve(43.59, 24.9, 23.688, 26.38, 37.44, 25.268),
    .curve(48.166, 28.556, 46.734, 24.7, 47.982, 25.676), .curve(48.974, 39.056, 48.374, 32.204, 48.75, 36.124),
  ])

  /// A closed sketch shape: `curve(x, y, control1 x, y, control2 x, y)` and `line(x, y)` from `start`.
  private enum Segment {
    case line(CGFloat, CGFloat)
    case curve(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)
  }

  private static func sketch(start: (CGFloat, CGFloat), _ segments: [Segment]) -> Path {
    Path { p in
      p.move(to: CGPoint(x: start.0, y: start.1))
      for segment in segments {
        switch segment {
        case let .line(x, y): p.addLine(to: CGPoint(x: x, y: y))
        case let .curve(x, y, x1, y1, x2, y2):
          p.addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: x1, y: y1), control2: CGPoint(x: x2, y: y2))
        }
      }
      p.closeSubpath()
    }
  }
}
