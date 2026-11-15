import SwiftUI

/// The All workspaces tile's glyph (after the box on Arc's Library button, drawn our own way): a
/// box so stuffed with pages that its lid can't close, resting crooked on a ball, a pencil and a page. Opened (the
/// tile hovered, or its sheet up), the lid lifts and the clutter hops, one piece after another, then settles back.
///
/// Drawn in a 24 pt square. Every part is cut 1 pt clear of the parts in front of it (its halo erases what's under
/// it), so the pieces stay apart in any colour, on any background and while they move.
public struct ClutterBoxGlyph: View {
  /// Lid up, clutter hopped.
  public var open: Bool
  public var size: CGFloat

  @Environment(\.animationPolicy) private var policy
  /// The parts out of the box right now. Opening raises them one at a time (`part.delay`); closing drops them all.
  @State private var raised: Set<String>
  @State private var opening: Task<Void, Never>?

  public init(open: Bool, size: CGFloat) {
    self.open = open
    self.size = size
    _raised = State(initialValue: open ? Set(Self.parts.map(\.id)) : [])
  }

  public var body: some View {
    ZStack {
      ForEach(Self.parts) { part in
        let up = raised.contains(part.id)
        ClutterBoxPartLayer(part: part, progress: up ? 1 : 0, size: size)
          // Out with a small bounce; back in quickly. Springs both ways and no delayed animation: a spring takes over a
          // running one at its speed, so a quick pass of the pointer never sends a piece below where it rests. Set here,
          // on each part, as the buttons' styles drop the animations of changes made above them (`BouncyButtonStyle`).
          .animationWrapper(up ? .spring(duration: part.duration, bounce: 0.3) : .spring(duration: 0.23, bounce: 0), value: up)
      }
    }
    .frame(width: size, height: size)
    // The halos erase only inside the glyph.
    .compositingGroup()
    .onChange(of: open) { _, open in
      opening?.cancel()
      guard open else {
        // Back in all together; a piece still waiting its turn just never comes out.
        raised = []
        return
      }
      // Out a piece at a time; all at once when nothing animates ("Allow Animations" off).
      guard policy.enabled else {
        raised = Set(Self.parts.map(\.id))
        return
      }
      opening = Task { @MainActor in
        var waited = 0.0
        for part in Self.parts.sorted(by: { $0.delay < $1.delay }) {
          if part.delay > waited {
            try? await Task.sleep(for: .seconds(part.delay - waited))
            waited = part.delay
          }
          guard !Task.isCancelled else { return }
          raised.insert(part.id)
        }
      }
    }
    .onDisappear { opening?.cancel() }
  }

  /// Back to front: the clutter, the lid on top of it, the box in front of everything.
  static let parts: [ClutterBoxPart] = [
    ClutterBoxPart(id: "page", body: roundedRect(center: CGPoint(x: 15, y: 9.2), width: 4, height: 3.6, radius: 0.8, degrees: 18),
                   motion: .init(dx: 0.3, dy: -1.4, degrees: 10, pivot: CGPoint(x: 15, y: 9.2)), delay: 0.06),
    ClutterBoxPart(id: "pencil", body: pencil,
                   motion: .init(dx: 0, dy: -1.6, degrees: 8, pivot: CGPoint(x: 11.5, y: 8.9)), delay: 0.10),
    ClutterBoxPart(id: "ball", body: Path(ellipseIn: CGRect(x: 6.3, y: 8.1, width: 3, height: 3)),
                   motion: .init(dx: -0.2, dy: -1.8, degrees: 0, pivot: CGPoint(x: 7.8, y: 9.6)), delay: 0.14),
    // Hinged at its left end; it tips up 6° more and lifts 1.3 pt as the pile pushes it.
    ClutterBoxPart(id: "lid", body: lid,
                   motion: .init(dx: 0, dy: -1.3, degrees: -6, pivot: CGPoint(x: 4.4, y: 7.4)), delay: 0, duration: 0.42),
    ClutterBoxPart(id: "box", body: boxOutline, holes: boxSlot, motion: .still, delay: 0),
  ]

  /// A rounded rectangle turned `degrees` about its centre.
  private static func roundedRect(center: CGPoint, width: CGFloat, height: CGFloat, radius: CGFloat, degrees: CGFloat) -> Path {
    let rect = CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
    return Path(roundedRect: rect, cornerRadius: radius, style: .continuous)
      .applying(ClutterBoxMotion.rotation(degrees, about: center))
  }

  /// A capsule from (10.6, 10.4) up to (12.4, 7.4), 1.7 pt thick.
  private static var pencil: Path {
    let from = CGPoint(x: 10.6, y: 10.4), to = CGPoint(x: 12.4, y: 7.4), thickness: CGFloat = 1.7
    let length = hypot(to.x - from.x, to.y - from.y) + thickness
    let degrees = atan2(to.y - from.y, to.x - from.x) * 180 / .pi
    return roundedRect(center: CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2), width: length, height: thickness,
                       radius: thickness / 2, degrees: degrees)
  }

  /// A bar 15.6 × 2.1 pt from its hinge at (4.4, 7.4), tipped 9° up off the pile.
  private static var lid: Path {
    Path(roundedRect: CGRect(x: 4.4, y: 5.3, width: 15.6, height: 2.1), cornerRadius: 1.05, style: .continuous)
      .applying(ClutterBoxMotion.rotation(-9, about: CGPoint(x: 4.4, y: 7.4)))
  }

  /// The box: square-ish top corners, round bottom ones.
  private static var boxOutline: Path {
    var p = Path()
    p.move(to: CGPoint(x: 6.2, y: 11))
    p.addLine(to: CGPoint(x: 17.8, y: 11))
    p.addQuadCurve(to: CGPoint(x: 19, y: 12.2), control: CGPoint(x: 19, y: 11))
    p.addArc(tangent1End: CGPoint(x: 19, y: 20), tangent2End: CGPoint(x: 5, y: 20), radius: 3.5)
    p.addArc(tangent1End: CGPoint(x: 5, y: 20), tangent2End: CGPoint(x: 5, y: 11), radius: 3.5)
    p.addLine(to: CGPoint(x: 5, y: 12.2))
    p.addQuadCurve(to: CGPoint(x: 6.2, y: 11), control: CGPoint(x: 5, y: 11))
    p.closeSubpath()
    return p
  }

  /// The box's handle slot.
  private static var boxSlot: Path {
    Path(roundedRect: CGRect(x: 9.55, y: 13.1, width: 4.9, height: 1.7), cornerRadius: 0.85, style: .continuous)
  }
}

/// How a part moves when the box opens: turned `degrees` about `pivot`, then moved by (`dx`, `dy`), all in the 24 pt
/// drawing.
struct ClutterBoxMotion {
  var dx: CGFloat
  var dy: CGFloat
  var degrees: CGFloat
  var pivot: CGPoint

  static let still = ClutterBoxMotion(dx: 0, dy: 0, degrees: 0, pivot: .zero)

  /// `progress` 0 at rest, 1 open (a spring takes it a little past 1 and back).
  func transform(_ progress: CGFloat) -> CGAffineTransform {
    Self.rotation(degrees * progress, about: pivot)
      .concatenating(CGAffineTransform(translationX: dx * progress, y: dy * progress))
  }

  static func rotation(_ degrees: CGFloat, about pivot: CGPoint) -> CGAffineTransform {
    CGAffineTransform(translationX: -pivot.x, y: -pivot.y)
      .concatenating(CGAffineTransform(rotationAngle: degrees * .pi / 180))
      .concatenating(CGAffineTransform(translationX: pivot.x, y: pivot.y))
  }
}

struct ClutterBoxPart: Identifiable {
  let id: String
  /// The part's outline, in the 24 pt drawing.
  let body: Path
  /// Holes cut through it (even-odd), which its halo leaves alone.
  var holes: Path? = nil
  let motion: ClutterBoxMotion
  let delay: Double
  var duration: Double = 0.38
}

/// One part: its halo erasing what's behind it, then the part itself in the foreground style.
private struct ClutterBoxPartLayer: View {
  let part: ClutterBoxPart
  var progress: CGFloat
  let size: CGFloat

  var body: some View {
    let outline = ClutterBoxPartShape(path: part.body, motion: part.motion, progress: progress)
    var filled = part.body
    if let holes = part.holes { filled.addPath(holes) }
    return ZStack {
      ZStack {
        outline.fill(Color.black)
        outline.stroke(Color.black, style: StrokeStyle(lineWidth: 2 * size / 24, lineJoin: .round))
      }
      .blendMode(.destinationOut)
      ClutterBoxPartShape(path: filled, motion: part.motion, progress: progress)
        .fill(.foreground, style: FillStyle(eoFill: true))
    }
  }
}

/// A part's path, moved `progress` of the way open and scaled from the 24 pt drawing to the frame.
private struct ClutterBoxPartShape: Shape {
  let path: Path
  let motion: ClutterBoxMotion
  var progress: CGFloat

  var animatableData: CGFloat {
    get { progress }
    set { progress = newValue }
  }

  func path(in rect: CGRect) -> Path {
    let scale = min(rect.width, rect.height) / 24
    return path
      .applying(motion.transform(progress))
      // The drawing sits 1 pt low in its square, leaving the lid room to lift (and overshoot) inside it.
      .applying(CGAffineTransform(translationX: 0, y: 1))
      .applying(CGAffineTransform(scaleX: scale, y: scale).concatenating(CGAffineTransform(translationX: rect.minX, y: rect.minY)))
  }
}
