import AppKit
import DewCore
import SwiftUI

// What a Tips card leaves in the main window, under its panel (`RootView`, over the shell, under the modals): the
// card's shadow, the ring round the control it's about, and the line from the card to the ring. In the window, not
// the panel: a panel reaching from the card to its control would take the clicks meant for the sidebar between
// them, and here they sit under modals by themselves. None of it takes clicks.
//
// Nothing is hidden or dimmed:
// the line draws in once the card has landed, runs into the ring, and the ring closes round the control from where the
// line meets it. Calm: one pass, no pulse, all of it done within 0.9 s of the card showing.

/// The layer: the shown card's shadow, and its line and ring.
struct HintSpotlightLayer: View {
  let presenter: HintPresenter
  @Environment(Palette.self) private var palette

  var body: some View {
    ZStack(alignment: .topLeading) {
      if let content = presenter.content, let placement = presenter.placement {
        // (Not while the tour's card waits for the next step or is on its way there: it comes back, made afresh, where
        // the card has landed, so it never travels on a clock of its own and trails the card as a ghost.)
        if !presenter.holding, !presenter.gliding {
          HintCardShadow(shape: HintCardShape(side: placement.side, tip: placement.tip), light: content.isTour)
            .frame(width: placement.card.width, height: placement.card.height)
            .modifier(HintStageEffect(stage: presenter.stage, home: placement.home, fadesIn: true))
            .offset(x: placement.card.minX, y: placement.card.minY)
            // motion: the shadow fades back in under the card once it has landed
            .transition(.opacity.animation(.easeOut(duration: 0.15)))
        }
        if let target = placement.target, let plate = placement.plate {
          // The control lit like a selected row (`HintLook.targetCue`): comes and goes with the card.
          RoundedRectangle(cornerRadius: min(placement.targetRadius, target.height / 2), style: .continuous)
            .fill(content.colour(palette).opacity(plate))
            .frame(width: target.width, height: target.height)
            .offset(x: target.minX, y: target.minY)
            .opacity(presenter.stage == .shown || presenter.stage == .mastered ? 1 : 0)
            // motion: the tip cards' timing is tuned (card, then circle, then arrow), and paced by the tour's own waits
            .animation(.easeOut(duration: 0.2), value: presenter.stage)
        } else if placement.target != nil || placement.line != nil, !presenter.holding, !presenter.gliding {
          // (Not while the card waits for the window or is on its way to the next step: they draw once it has landed.)
          // A step just done says so on its card (`TourCardModel.result`): what its circle and arrow pointed at has
          // changed (the row marked done left, the box closed, Dew Agent's button moved as its panel opened), so they go
          // at once rather than ring an empty spot (2026-11-21).
          let done: Bool = { if case .tour(let model) = content { return model.result != nil }; return false }()
          HintConnector(placement: placement, colour: content.colour(palette), shown: presenter.stage == .shown, thin: !content.isTour,
                        lead: presenter.connectorLead)
            .id(presenter.connectorSerial)
            .opacity(done ? 0 : 1)
            // motion: the step's circle and arrow leave as its result shows, quicker than the card's own exit
            .animation(.easeOut(duration: 0.15), value: done)
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    // The walkthrough's end: the intro's band of light across the whole window as its last card goes (`TourFinaleSweep`).
    .overlay { if presenter.finaleSweep > 0 { TourFinaleSweep().id(presenter.finaleSweep) } }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

/// The card's shadow, outside its outline only: glass shows what's under it, so a shadow beneath would grey the card
/// (`GlassPanelShadow`). One soft shadow falling down and a little right, as the rows' emboss falls: no dark line all
/// round the edge (the edge read as an even rim). Stronger in a dark window, where black shows less
/// and the card would otherwise merge with a selected row under it.
struct HintCardShadow: View {
  let shape: HintCardShape
  /// The tour card's in a dark window: closer and fainter (the broad dark shadow on a white page made
  /// the card heavy).
  var light = false
  /// How far the shadow reaches past the card (past the blur's tail: radius 18, 7 down).
  static let reach: CGFloat = 48
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let dark = colorScheme == .dark
    let soft = light && dark
    shape.fill(Color.black)
      .shadow(color: .black.opacity(soft ? 0.16 : dark ? 0.3 : 0.14), radius: soft ? 10 : 16, x: soft ? 1 : 2, y: soft ? 3 : 7)
      .maskedOutside(reach: Self.reach) { shape.fill(Color.black) }
  }
}

/// When the circle and line start to draw.
@MainActor
enum HintConnectorTiming {
  /// After a card comes in: once it has settled.
  static let lead: Duration = .milliseconds(Int((0.03 + HintStageEffect.settleTime + 0.08) * 1000))
  /// After the tour's card has glided to the next step: it has landed already, so a breath.
  static let afterGlide: Duration = .milliseconds(80)
}

/// The line and the ring. They draw in after the card has landed (the line, then the ring from where the line meets
/// it), and fade with the card. With Reduce Motion or animations off they fade in, already whole.
private struct HintConnector: View {
  let placement: HintPlacement
  let colour: Color
  /// The card is up (not on its way in or out).
  let shown: Bool
  /// Use the clean thin rounded connector + concentric ring (hint cards) rather than the tour's hand-drawn marker.
  var thin = false
  /// How long they wait before they draw (`HintConnectorTiming`; nil: after a card comes in).
  var lead: Duration?
  @State private var drawn = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.animationPolicy) private var policy
  @Environment(\.colorScheme) private var colorScheme

  /// The line takes 0.3 s; the ring starts in the line's last 60 ms and takes 0.22 s.
  private static let lineTime = 0.3, ringTime = 0.22, overlap = 0.06
  /// A hand takes a little longer round a circle than a machine round a ring.
  private static let circleTime = 0.45
  /// Each stroke of the arrow's head.
  private static let wingTime = 0.07

  var body: some View {
    let moves = policy.enabled && !reduceMotion
    let hasLine = placement.line != nil
    ZStack(alignment: .topLeading) {
      if !thin, HintLook.line == .marker, let line = placement.line, let target = placement.target {
        // The agents' marker (`AgentPointingArrow`, "Marker" for them, 2026-11-09; for these, 2026-11-18): a
        // 4 pt felt tip in the colour, an open head on a straight last stretch, one layer of ink with a soft shadow and
        // no outline. The control is circled by hand, and the line lands on that circle. In this order: the card lands,
        // the circle draws round, then the line draws out of the card and its head arrives on the circle.
        let style = StrokeStyle(lineWidth: HintMarker.width, lineCap: .round, lineJoin: .round)
        GeometryReader { geometry in
        // (Kept inside the window: round a sidebar part as wide as the sidebar it would run off its left edge.)
        let circle = HandCircle(around: target, within: CGRect(origin: .zero, size: geometry.size))
        let arrow = HintMarker.arrow(line, landingOn: circle)
        let afterCircle = Self.circleTime - Self.overlap
        ZStack {
          HandCircleStroke(circle: circle, progress: drawn || !moves ? 1 : 0)
            .foregroundStyle(colour)
            .animation(moves ? .easeInOut(duration: Self.circleTime) : nil, value: drawn)
          HintMarker.line(arrow)
            .trim(from: 0, to: drawn || !moves ? 1 : 0)
            .stroke(colour, style: style)
            .animation(moves ? .easeOut(duration: Self.lineTime).delay(afterCircle) : nil, value: drawn)
          // The head as a pen draws it, one stroke at a time out of the tip, as soon as the line gets there.
          let (first, second) = HintMarker.wings(arrow)
          first.trim(from: 0, to: drawn || !moves ? 1 : 0)
            .stroke(colour, style: style)
            .animation(moves ? .easeOut(duration: Self.wingTime).delay(afterCircle + Self.lineTime) : nil, value: drawn)
          second.trim(from: 0, to: drawn || !moves ? 1 : 0)
            .stroke(colour, style: style)
            .animation(moves ? .easeOut(duration: Self.wingTime).delay(afterCircle + Self.lineTime + Self.wingTime) : nil, value: drawn)
        }
        }
        .compositingGroup()
        .opacity(0.9)
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.4 : 0.16), radius: 1.5, y: 0.5)
      } else {
        if let line = placement.line {
          HintLineShape(line: line)
            .trim(from: 0, to: drawn || !moves ? 1 : 0)
            .stroke(colour.opacity(HintLook.lineOpacity), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            .animation(moves ? .easeInOut(duration: Self.lineTime) : nil, value: drawn)
        }
        if let target = placement.target {
          let shape = RoundedRectangle(cornerRadius: min(placement.targetRadius, target.height / 2), style: .continuous)
          ZStack {
            // A breath of the colour inside, as the ring closes.
            shape.fill(colour.opacity(HintLook.ringFill ? 0.08 : 0))
              .opacity(drawn ? 1 : 0)
              .animation(moves ? .easeOut(duration: Self.ringTime / 2).delay((hasLine ? Self.lineTime - Self.overlap : 0) + Self.ringTime / 2) : nil,
                         value: drawn)
            HintRingShape(cornerRadius: placement.targetRadius, from: placement.line.map { ringStart($0, target) } ?? .leading,
                          progress: drawn || !moves ? 1 : 0)
              .stroke(colour, style: StrokeStyle(lineWidth: HintLook.ringWidth, lineCap: .round, lineJoin: .round))
              .animation(moves ? .easeInOut(duration: Self.ringTime).delay(hasLine ? Self.lineTime - Self.overlap : 0) : nil, value: drawn)
          }
          .frame(width: target.width, height: target.height)
          .offset(x: target.minX, y: target.minY)
        }
      }
    }
    .opacity(shown && (drawn || moves) ? 1 : 0)
    // motion: the tip cards' timing is tuned by hand (card, then circle, then arrow), and paced by the tour's own waits
    .animation(.easeOut(duration: moves ? 0.16 : 0.22), value: shown)
    .animation(moves ? nil : .easeOut(duration: 0.22), value: drawn)
    .task {
      try? await Task.sleep(for: moves ? lead ?? HintConnectorTiming.lead : .milliseconds(120))
      guard !Task.isCancelled else { return }
      drawn = true
    }
  }

  /// Where the line meets the ring, in the ring's unit square.
  private func ringStart(_ line: HintLine, _ target: CGRect) -> UnitPoint {
    guard target.width > 0, target.height > 0 else { return .center }
    let end = line.end
    return UnitPoint(x: (end.x - target.minX) / target.width, y: (end.y - target.minY) / target.height)
  }
}

/// The line: one straight stroke when the card's edge and the control are level,
/// else out from the card, a rounded corner, across, a rounded corner, and in to the ring. Or (`HintLook.route`
/// `curve`) one smooth curve that leaves the card and meets the ring level, straight when the two line up.
struct HintLineShape: Shape {
  let line: HintLine

  func path(in rect: CGRect) -> Path {
    var path = Path()
    let a = line.start, b = line.end
    let dx = b.x - a.x, dy = b.y - a.y
    path.move(to: a)
    // How far the line has to turn: across its way.
    let turn = line.horizontal ? abs(dy) : abs(dx)
    let r = min(HintCardMetrics.lineCorner, abs(dx) / 2, abs(dy) / 2)
    guard turn >= 1 else {
      path.addLine(to: b)
      return path
    }
    if HintLook.route == .curve {
      // Level (or upright) at both ends: the control points halfway along the line's way.
      if line.horizontal {
        path.addCurve(to: b, control1: CGPoint(x: a.x + dx * 0.55, y: a.y), control2: CGPoint(x: b.x - dx * 0.55, y: b.y))
      } else {
        path.addCurve(to: b, control1: CGPoint(x: a.x, y: a.y + dy * 0.55), control2: CGPoint(x: b.x, y: b.y - dy * 0.55))
      }
      return path
    }
    guard r >= 1 else {
      path.addLine(to: b)
      return path
    }
    let sx: CGFloat = dx > 0 ? 1 : -1, sy: CGFloat = dy > 0 ? 1 : -1
    if line.horizontal, let bend = line.bend, abs(b.x - bend) >= 2, abs(a.x - bend) >= 2 {
      // Out from the card, a corner, along beside the ring, a corner, in to the ring.
      let c = min(HintCardMetrics.lineBendCorner, abs(b.x - bend), abs(a.x - bend), abs(dy) / 2)
      path.addLine(to: CGPoint(x: bend - sx * c, y: a.y))
      path.addQuadCurve(to: CGPoint(x: bend, y: a.y + sy * c), control: CGPoint(x: bend, y: a.y))
      path.addLine(to: CGPoint(x: bend, y: b.y - sy * c))
      path.addQuadCurve(to: CGPoint(x: bend + sx * c, y: b.y), control: CGPoint(x: bend, y: b.y))
      path.addLine(to: b)
    } else if line.horizontal {
      let midX = (a.x + b.x) / 2
      path.addLine(to: CGPoint(x: midX - sx * r, y: a.y))
      path.addQuadCurve(to: CGPoint(x: midX, y: a.y + sy * r), control: CGPoint(x: midX, y: a.y))
      path.addLine(to: CGPoint(x: midX, y: b.y - sy * r))
      path.addQuadCurve(to: CGPoint(x: midX + sx * r, y: b.y), control: CGPoint(x: midX, y: b.y))
      path.addLine(to: b)
    } else {
      let midY = (a.y + b.y) / 2
      path.addLine(to: CGPoint(x: a.x, y: midY - sy * r))
      path.addQuadCurve(to: CGPoint(x: a.x + sx * r, y: midY), control: CGPoint(x: a.x, y: midY))
      path.addLine(to: CGPoint(x: b.x - sx * r, y: midY))
      path.addQuadCurve(to: CGPoint(x: b.x, y: midY + sy * r), control: CGPoint(x: b.x, y: midY))
      path.addLine(to: b)
    }
    return path
  }
}

/// The marker's sizes and paths: the agents' arrow (`AgentPointingLayout.arrow`, drawn as `AgentPointingArrow`), from
/// where the placement's line leaves the card to the hand-drawn circle round the control.
enum HintMarker {
  static let width: CGFloat = 4
  /// How much further a tour card sits from its control with the marker, so the line has room to travel.
  static let room: CGFloat = 56
  /// How much lower than level a card beside its control sits, so the line swooshes (on a flat
  /// short one there is not enough room).
  static let drop: CGFloat = 48
  static let headLength: CGFloat = 11
  /// Each side of the head off the line, radians.
  static let spread: CGFloat = 0.5

  /// A swoosh as the agents' (same reach, same straight neck): out of the card square to its edge, into the circle
  /// square to the control's side, a few points off it.
  struct Arrow: Equatable {
    var start, control1, control2, neck, end: CGPoint
    /// The direction it arrives in, radians: for the head.
    var angle: CGFloat
  }

  static func arrow(_ line: HintLine, landingOn circle: HandCircle) -> Arrow {
    let start = line.start
    // Out of the card toward the control, and back out of the control toward the card: across for a line beside the
    // control, up or down for one above or below it.
    let out: CGVector = line.horizontal ? CGVector(dx: line.end.x >= start.x ? 1 : -1, dy: 0)
      : CGVector(dx: 0, dy: line.end.y >= start.y ? 1 : -1)
    let back = CGVector(dx: -out.dx, dy: -out.dy)
    // Where it lands: just outside the circle, on the side facing the card, level with where the line was aimed.
    let reach = circle.reach + 5
    let end = line.horizontal
      ? CGPoint(x: circle.center.x + back.dx * (circle.halfWidth(right: back.dx > 0) + reach),
                y: min(max(line.end.y, circle.center.y - circle.ry * 0.4), circle.center.y + circle.ry * 0.4))
      : CGPoint(x: min(max(line.end.x, circle.center.x - circle.rx * 0.4), circle.center.x + circle.rx * 0.4), y: circle.center.y + back.dy * (circle.ry + reach))
    let length = max(1, hypot(end.x - start.x, end.y - start.y))
    let neckLength = min(AgentPointingLayout.arrowNeck, length * 0.2)
    let neck = CGPoint(x: end.x + back.dx * neckLength, y: end.y + back.dy * neckLength)
    let rest = length - neckLength
    return Arrow(start: start,
                 control1: CGPoint(x: start.x + out.dx * rest * 0.45, y: start.y + out.dy * rest * 0.45),
                 control2: CGPoint(x: neck.x + back.dx * rest * 0.4, y: neck.y + back.dy * rest * 0.4),
                 neck: neck, end: end, angle: atan2(out.dy, out.dx))
  }

  /// The swoosh to its neck, then straight on to where the head is.
  static func line(_ arrow: Arrow) -> Path {
    Path { p in
      p.move(to: arrow.start)
      p.addCurve(to: arrow.neck, control1: arrow.control1, control2: arrow.control2)
      p.addLine(to: arrow.end)
    }
  }

  /// The head's two strokes, each from the tip back out, in the order a pen draws them.
  static func wings(_ arrow: Arrow) -> (Path, Path) {
    let (end, angle) = (arrow.end, arrow.angle)
    func wing(_ side: CGFloat) -> Path {
      Path { p in
        p.move(to: end)
        p.addLine(to: CGPoint(x: end.x - headLength * cos(angle + side * spread), y: end.y - headLength * sin(angle + side * spread)))
      }
    }
    return (wing(-1), wing(1))
  }


}

/// A control circled by hand with the marker, clean and wide: one
/// smooth, slightly egg-shaped oval, a touch fuller to the left, that holds the whole control (squarish round a wide
/// one, so its corners stay inside). The pen starts thin a little inside, at the top left, swells as it joins the
/// oval, goes round, and runs on over its start along the outside, thinning out: the two ends lie side by side and
/// cross the way a hand's do. No waver, no wobble.
struct HandCircle {
  static let width: CGFloat = 3.5
  let center: CGPoint
  let rx: CGFloat
  let ry: CGFloat
  /// How far past `rx` / `ry` the stroke reaches.
  let reach: CGFloat
  /// 2: an ellipse; more, squarer.
  private let roundness: CGFloat
  /// How far inside the oval the pen starts.
  private let inset: CGFloat
  private static let turns: CGFloat = 1.12
  /// Where it starts, before the top (radians, clockwise on screen from the right).
  private static let begin: CGFloat = -.pi / 2 - 0.7
  /// Over how much of the stroke the start joins the oval.
  private static let merge: CGFloat = 0.2
  private static let egg: CGFloat = 0.04
  private static let tilt: CGFloat = -0.012

  init(around rect: CGRect, within bounds: CGRect) {
    let (w, h) = (rect.width / 2, rect.height / 2)
    let wide = rect.width > rect.height * 2.2
    roundness = wide ? 2.6 : 2
    // (A small control's ring hugs it: round Dew Agent's ✦ in the top bar a wider one cut the icon beside it, design round
    // 5, 2026-11-22.)
    var rx = wide ? w + max(10, rect.width * 0.08) : w + max(6, rect.width * 0.2)
    // Inside `bounds`: a side that would run off it comes in, and the middle moves over by half as much.
    let margin = 3 + Self.width / 2 + rx * Self.egg
    var midX = rect.midX
    let overLeft = (bounds.minX + margin) - (midX - rx), overRight = (midX + rx) - (bounds.maxX - margin)
    if overLeft > 0 { rx -= overLeft / 2; midX += overLeft / 2 }
    if overRight > 0 { rx -= overRight / 2; midX -= overRight / 2 }
    // Tall enough that the control's corners stay inside (with a little to spare), for the width it has.
    var ry = wide ? h + max(8, rect.height * 0.3) : h + max(6, rect.height * 0.2)
    if wide {
      let across = pow(min(w / max(rx, 1), 0.97), roundness)
      // (No taller than half the control's height again: round the applets' box, pressed narrower by the window's edge,
      // it reached up over the window's buttons. A corner may touch the line then; a hand's oval does that too.)
      // (And no more than 5 pt over a row: round Dew Agent's "Set up my browser" it cut through the "Examples" heading
      // above, 2026-11-22.)
      ry = min(max(h / pow(max(0.05, 0.94 - across), 1 / roundness), h + 4), h + 5)
    }
    // And inside it top to bottom (round the top bar's search and Dew Agent buttons the ring ran
    // off the window's top edge): a side that would run off it comes in, the middle moves down or up by half as much, and
    // never so flat that the control's corners poke out; then the middle moves the rest of the way.
    let vMargin = 3 + Self.width / 2
    var midY = rect.midY
    let overTop = (bounds.minY + vMargin) - (midY - ry), overBottom = (midY + ry) - (bounds.maxY - vMargin)
    if overTop > 0 { ry -= overTop / 2; midY += overTop / 2 }
    if overBottom > 0 { ry -= overBottom / 2; midY -= overBottom / 2 }
    ry = max(ry, h + 3)
    midY = min(max(midY, bounds.minY + vMargin + ry), bounds.maxY - vMargin - ry)
    center = CGPoint(x: midX, y: midY)
    self.rx = rx
    self.ry = ry
    inset = min(max(rx, ry) * 0.05, 4.5)
    reach = Self.width / 2
  }

  /// How far the oval reaches to the right or the left of its middle (it is a little fuller to the left).
  func halfWidth(right: Bool) -> CGFloat { rx * (right ? 1 - Self.egg : 1 + Self.egg) }

  /// The stroke as points, with how far along it each is (0…1).
  func samples() -> [(point: CGPoint, along: CGFloat)] {
    let steps = max(200, Int((rx + ry) * 2.4 * Self.turns))
    return (0...steps).map { i in
      let f = CGFloat(i) / CGFloat(steps)
      let t = Self.begin + f * Self.turns * 2 * .pi
      // In a little at the start, joining the oval.
      let out = -inset * (1 - Self.smoothstep(0, Self.merge, f))
      let (c, s) = (cos(t), sin(t))
      let x = (rx * (c < 0 ? 1 + Self.egg : 1 - Self.egg) + out) * copysign(pow(abs(c), 2 / roundness), c)
      let y = (ry + out) * copysign(pow(abs(s), 2 / roundness), s)
      return (CGPoint(x: center.x + x * cos(Self.tilt) - y * sin(Self.tilt), y: center.y + x * sin(Self.tilt) + y * cos(Self.tilt)), f)
    }
  }

  /// How thick the pen is at `along`, as a share of `width`: thin as it starts, full, thinning out at the end.
  static func pressure(_ along: CGFloat) -> CGFloat {
    min(1, 0.25 + 0.75 * smoothstep(0, 0.14, along)) * min(1, 0.35 + 0.65 * (1 - smoothstep(0.93, 1, along)))
  }

  static func smoothstep(_ a: CGFloat, _ b: CGFloat, _ x: CGFloat) -> CGFloat {
    let t = min(max((x - a) / (b - a), 0), 1)
    return t * t * (3 - 2 * t)
  }
}

/// The hand-drawn circle, drawn in as far as `progress`: its stroke in pieces, each as thick as the pen is there (a
/// stroke has one width, so the thin start and end are pieces of their own; the middle is one).
struct HandCircleStroke: View {
  let circle: HandCircle
  var progress: CGFloat

  private struct Piece: Identifiable {
    let id: Int
    let range: Range<Int>
    let width: CGFloat
  }

  var body: some View {
    let samples = circle.samples()
    let pieces = Self.pieces(samples)
    ZStack {
      ForEach(pieces) { piece in
        HandCirclePiece(points: samples, range: piece.range, progress: progress)
          .stroke(style: StrokeStyle(lineWidth: piece.width, lineCap: .round, lineJoin: .round))
      }
    }
  }

  /// The thin ends in short pieces, the full middle in one.
  private static func pieces(_ samples: [(point: CGPoint, along: CGFloat)]) -> [Piece] {
    var pieces: [Piece] = []
    var start = 0
    while start < samples.count - 1 {
      let pressure = HandCircle.pressure(samples[start].along)
      // How far the pen keeps (nearly) this thickness.
      var end = start + 1
      while end < samples.count - 1, abs(HandCircle.pressure(samples[end].along) - pressure) < 0.06 { end += 1 }
      pieces.append(Piece(id: pieces.count, range: start..<(end + 1), width: HandCircle.width * HandCircle.pressure(samples[(start + end) / 2].along)))
      start = end
    }
    return pieces
  }
}

/// A piece of the hand-drawn circle, as far as `progress` (0…1 along the whole stroke) has come.
private struct HandCirclePiece: Shape {
  let points: [(point: CGPoint, along: CGFloat)]
  let range: Range<Int>
  var progress: CGFloat

  var animatableData: CGFloat {
    get { progress }
    set { progress = newValue }
  }

  func path(in rect: CGRect) -> Path {
    var path = Path()
    guard let first = range.first, points[first].along < progress else { return path }
    path.move(to: points[first].point)
    for i in range.dropFirst() {
      guard points[i].along <= progress else {
        // Part way to the next point.
        let previous = points[i - 1]
        let share = (progress - previous.along) / max(points[i].along - previous.along, 0.0001)
        path.addLine(to: CGPoint(x: previous.point.x + (points[i].point.x - previous.point.x) * share,
                                 y: previous.point.y + (points[i].point.y - previous.point.y) * share))
        break
      }
      path.addLine(to: points[i].point)
    }
    return path
  }
}

/// The ring: the control's own outline, a little outside it (a continuous rounded rectangle, concentric with the
/// control's corners), drawn both ways round from the point nearest `from` until the two ends meet
/// on the far side.
struct HintRingShape: Shape {
  var cornerRadius: CGFloat
  /// Where the drawing starts, in the ring's unit square.
  var from: UnitPoint
  /// 0: nothing; 1: the whole ring.
  var progress: CGFloat

  var animatableData: CGFloat {
    get { progress }
    set { progress = newValue }
  }

  func path(in rect: CGRect) -> Path {
    let whole = Path(roundedRect: rect, cornerRadius: min(cornerRadius, rect.height / 2, rect.width / 2), style: .continuous)
    guard progress < 1 else { return whole }
    guard progress > 0 else { return Path() }
    // Where along the outline the start is: the outline's own start is wherever the system puts it, so it's looked for.
    let start = CGPoint(x: rect.minX + from.x * rect.width, y: rect.minY + from.y * rect.height)
    var origin: CGFloat = 0, nearest = CGFloat.infinity
    for step in 0..<64 {
      let fraction = (CGFloat(step) + 0.5) / 64
      guard let point = whole.trimmedPath(from: 0, to: fraction).currentPoint else { continue }
      let distance = hypot(point.x - start.x, point.y - start.y)
      if distance < nearest { (nearest, origin) = (distance, fraction) }
    }
    // Half the drawn part each way from there, wrapping past the outline's own start and end.
    var path = Path()
    let low = origin - progress / 2, high = origin + progress / 2
    path.addPath(whole.trimmedPath(from: max(low, 0), to: min(high, 1)))
    if low < 0 { path.addPath(whole.trimmedPath(from: 1 + low, to: 1)) }
    if high > 1 { path.addPath(whole.trimmedPath(from: 0, to: high - 1)) }
    return path
  }
}
