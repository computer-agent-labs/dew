import AppKit
import DewCore
import QuartzCore

// What a Tips card leaves in the main window, under its panel (UI/Hints/HintSpotlight.swift and TourFinale.swift, in
// Core Animation): the card's shadow, the control lit with the rows' tint (a hint card) or circled by hand with the
// agents' marker arrow from the card to it (a tour card), and the walkthrough's band of light at its end. In the window,
// not the panel: a panel reaching from the card to its control would take the clicks meant for the sidebar between them,
// and here they sit under modals by themselves. None of it takes clicks.
//
// In this order: the card lands, the circle draws round, then the line draws out of the card and its head arrives on
// the circle, one stroke at a time. Calm: one pass, no pulse. With Reduce Motion or animations off they fade in,
// already whole.

/// The marker's sizes and paths (`HintMarker`): the agents' arrow, from where the placement's line leaves the card to the
/// hand-drawn circle round the control.
enum HintMarker {
  static let width: CGFloat = 4
  /// How much further a tour card sits from its control with the marker, so the line has room to travel.
  static let room: CGFloat = 56
  /// How much lower than level a card beside its control sits, so the line swooshes.
  static let drop: CGFloat = 48
  static let headLength: CGFloat = 11
  /// Each side of the head off the line, radians.
  static let spread: CGFloat = 0.5

  struct Arrow: Equatable {
    var start, control1, control2, neck, end: CGPoint
    /// The direction it arrives in, radians: for the head.
    var angle: CGFloat
  }

  static func arrow(_ line: HintLine, landingOn circle: HandCircle) -> Arrow {
    let start = line.start
    let out: CGVector = line.horizontal ? CGVector(dx: line.end.x >= start.x ? 1 : -1, dy: 0)
      : CGVector(dx: 0, dy: line.end.y >= start.y ? 1 : -1)
    let back = CGVector(dx: -out.dx, dy: -out.dy)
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
  static func line(_ arrow: Arrow) -> CGPath {
    let p = CGMutablePath()
    p.move(to: arrow.start)
    p.addCurve(to: arrow.neck, control1: arrow.control1, control2: arrow.control2)
    p.addLine(to: arrow.end)
    return p
  }

  /// The head's two strokes, each from the tip back out, in the order a pen draws them.
  static func wings(_ arrow: Arrow) -> (CGPath, CGPath) {
    let (end, angle) = (arrow.end, arrow.angle)
    func wing(_ side: CGFloat) -> CGPath {
      let p = CGMutablePath()
      p.move(to: end)
      p.addLine(to: CGPoint(x: end.x - headLength * cos(angle + side * spread), y: end.y - headLength * sin(angle + side * spread)))
      return p
    }
    return (wing(-1), wing(1))
  }
}

/// A control circled by hand with the marker (`HandCircle`, today's maths): one smooth, slightly egg-shaped oval, a touch
/// fuller to the left, that holds the whole control; the pen starts thin a little inside, at the top left, swells as it
/// joins the oval, goes round, and runs on over its start along the outside, thinning out.
struct HandCircle {
  static let width: CGFloat = 3.5
  let center: CGPoint
  let rx: CGFloat
  let ry: CGFloat
  /// How far past `rx` / `ry` the stroke reaches.
  let reach: CGFloat
  private let roundness: CGFloat
  private let inset: CGFloat
  private static let turns: CGFloat = 1.12
  private static let begin: CGFloat = -.pi / 2 - 0.7
  private static let merge: CGFloat = 0.2
  private static let egg: CGFloat = 0.04
  private static let tilt: CGFloat = -0.012

  init(around rect: CGRect, within bounds: CGRect) {
    let (w, h) = (rect.width / 2, rect.height / 2)
    let wide = rect.width > rect.height * 2.2
    roundness = wide ? 2.6 : 2
    var rx = wide ? w + max(10, rect.width * 0.08) : w + max(6, rect.width * 0.2)
    let margin = 3 + Self.width / 2 + rx * Self.egg
    var midX = rect.midX
    let overLeft = (bounds.minX + margin) - (midX - rx), overRight = (midX + rx) - (bounds.maxX - margin)
    if overLeft > 0 { rx -= overLeft / 2; midX += overLeft / 2 }
    if overRight > 0 { rx -= overRight / 2; midX -= overRight / 2 }
    var ry = wide ? h + max(8, rect.height * 0.3) : h + max(6, rect.height * 0.2)
    if wide {
      let across = pow(min(w / max(rx, 1), 0.97), roundness)
      ry = min(max(h / pow(max(0.05, 0.94 - across), 1 / roundness), h + 4), h + 5)
    }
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

  /// The stroke in pieces, each as thick as the pen is there (`HandCircleStroke.pieces`): the thin ends in short pieces,
  /// the full middle in one.
  func pieces() -> [(points: [CGPoint], along: [CGFloat], width: CGFloat)] {
    let samples = samples()
    var pieces: [(points: [CGPoint], along: [CGFloat], width: CGFloat)] = []
    var start = 0
    while start < samples.count - 1 {
      let pressure = Self.pressure(samples[start].along)
      var end = start + 1
      while end < samples.count - 1, abs(Self.pressure(samples[end].along) - pressure) < 0.06 { end += 1 }
      let range = start...end
      pieces.append((range.map { samples[$0].point }, range.map { samples[$0].along },
                     Self.width * Self.pressure(samples[(start + end) / 2].along)))
      start = end
    }
    return pieces
  }
}

/// The in-window layer (`HintSpotlightLayer`): told by its presenter when the card, its place or its stage changed.
@MainActor
final class HintSpotlightView: NSView {
  weak var presenter: HintPresenter?
  weak var app: AppState?
  private let cardShadow = TwinStillLayer()
  private let plate = CAShapeLayer()
  /// The circle and the arrow, drawn afresh for each card (`connectorSerial`), as one group with its soft shadow.
  private var connector: CALayer?
  private var drawnSerial = -1
  private var drawn = false
  private var drawTask: Task<Void, Never>?
  private var shownPlacement: HintPlacement?
  private var shownContent: HintPresenter.Content?
  private var sweepLayer: CAGradientLayer?

  override var isFlipped: Bool { true }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.masksToBounds = false
    for sub in [cardShadow, plate] as [CALayer] {
      sub.opacity = 0
      layer?.addSublayer(sub)
    }
    setAccessibilityElement(false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    shownPlacement = nil
    sync(animated: false)
  }

  private var moves: Bool { AnimationPolicy.app.enabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

  /// Follows the presenter: the shadow under the card (its stage's motion with it), the lit control, the circle and arrow.
  func sync(animated: Bool) {
    guard let presenter, let app, let content = presenter.content, let placement = presenter.placement else {
      clear()
      return
    }
    let palette = app.palette
    let appearance = effectiveAppearance
    let dark = ColorMath.isDark(appearance)
    let scale = window?.backingScaleFactor ?? 2
    let stage = presenter.stage
    // The card's shadow.
    if placement != shownPlacement || content.isTour != shownContent?.isTour {
      let reach = HintCardShadowMetrics.reach
      let shape = HintCardShape(side: placement.side, tip: placement.tip)
      cardShadow.contents = HintArt.cardShadow(size: placement.card.size, shape: shape, dark: dark, soft: content.isTour && dark, scale: scale)
      cardShadow.contentsScale = scale
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      cardShadow.transform = CATransform3DIdentity
      cardShadow.frame = placement.card.insetBy(dx: -reach, dy: -reach)
      CATransaction.commit()
    }
    stageShadow(stage, placement: placement, animated: animated)
    // The control lit like a selected row (a hint card): comes and goes with the card.
    if let target = placement.target, let fill = placement.plate {
      plate.isHidden = false
      plate.frame = bounds
      plate.path = TwinShapes.continuousAsSwiftUI(target, radius: min(placement.targetRadius, target.height / 2))
      plate.fillColor = content.colour(palette).opacity(fill).cgColor(in: appearance)
      // motion: the tip cards' timing is tuned by hand (card, then circle, then arrow), and paced by the tour's own waits
      TwinLayerMotion.set(plate, "opacity", to: stage == .shown || stage == .mastered ? 1 : 0,
                          animation: animated ? .easeOut(duration: 0.2) : nil, gated: false)
    } else {
      plate.isHidden = true
    }
    // The circle and the arrow (a tour card).
    if HintLook.line == .marker, placement.plate == nil, let line = placement.line, let target = placement.target {
      if presenter.connectorSerial != drawnSerial {
        drawnSerial = presenter.connectorSerial
        buildConnector(line: line, target: target, colour: content.colour(palette), appearance: appearance, dark: dark)
      } else if placement != shownPlacement || content.colour(palette) != shownContent?.colour(palette) {
        // The card moved (a resize, the sidebar): its circle and arrow follow at once, as drawn as they were.
        buildConnector(line: line, target: target, colour: content.colour(palette), appearance: appearance, dark: dark, keepsProgress: true)
      }
      let done: Bool = { if case .tour(let model) = content { return model.result != nil }; return false }()
      if let connector {
        let showing: CGFloat = stage == .shown && (drawn || moves) && !done ? 1 : 0
        // motion: a step's circle and arrow leave as its result shows, quicker than the card's own exit
        let curve: Animation? = !animated ? nil : done ? .easeOut(duration: 0.15) : .easeOut(duration: moves ? 0.16 : 0.22)
        // motion: the tip cards' timing is tuned (card, then circle, then arrow), and paced by the tour's own waits
        TwinLayerMotion.set(connector, "opacity", to: showing, animation: curve, gated: false)
      }
    } else {
      removeConnector()
    }
    shownPlacement = placement
    shownContent = content
  }

  /// The shadow follows the card's stage (`HintStageEffect` with `fadesIn`): it fades in as the fill does, and scales
  /// about the card's tip with it.
  private func stageShadow(_ stage: HintStage, placement: HintPlacement, animated: Bool) {
    let moving = animated && moves
    var scale: CGFloat = 1
    switch stage {
    case .hidden: scale = moves ? HintCardMetrics.settleScale : 1
    case .leaving: scale = moving ? 0.97 : 1
    case .home: scale = moving ? 0.2 : 1
    case .shown, .mastered: scale = 1
    }
    let gone = stage == .leaving || stage == .home
    let opacity: CGFloat = stage == .hidden || gone ? 0 : 1
    let curve = animated ? HintStageMotion.animation(to: stage) : nil
    let fade: Animation? = animated ? (stage == .shown ? AnimationPolicy.app(.easeOut(duration: HintStageMotion.appearTime)) : curve) : nil
    // motion: the tip cards' timing is tuned by hand (card, then circle, then arrow), and paced by the tour's own waits
    TwinLayerMotion.set(cardShadow, "opacity", to: opacity, animation: fade, gated: false)
    // About the card's tip, in the shadow's picture (the card sits `reach` inside it).
    let reach = HintCardShadowMetrics.reach
    let about = stage == .leaving ? CGPoint(x: 0.5, y: 0.5) : placement.home
    let size = cardShadow.bounds.size
    let point = CGPoint(x: reach + about.x * placement.card.width, y: reach + about.y * placement.card.height)
    let flipped = cardShadow.contentsAreFlipped()
    let dx = point.x - cardShadow.anchorPoint.x * size.width
    let dy = (flipped ? point.y : size.height - point.y) - cardShadow.anchorPoint.y * size.height
    var t = CATransform3DMakeTranslation(dx, dy, 0)
    t = CATransform3DScale(t, scale, scale, 1)
    t = CATransform3DTranslate(t, -dx, -dy, 0)
    // motion: the same
    TwinLayerMotion.replace(cardShadow, "transform", to: NSValue(caTransform3D: scale == 1 ? CATransform3DIdentity : t), animation: curve, gated: false)
  }

  private func clear() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    cardShadow.removeAllAnimations()
    cardShadow.opacity = 0
    plate.removeAllAnimations()
    plate.opacity = 0
    CATransaction.commit()
    removeConnector()
    shownPlacement = nil
    shownContent = nil
  }

  private func removeConnector() {
    drawTask?.cancel()
    drawTask = nil
    connector?.removeFromSuperlayer()
    connector = nil
    drawnSerial = -1
    drawn = false
  }

  // MARK: The circle and the arrow

  /// The line starts a moment after the card has settled and takes 0.3 s; the circle before it, 0.45 s (a hand takes a
  /// little longer round a circle than a machine round a ring), each stroke of the head 0.07 s.
  private static let lead = 0.03 + HintStageMotion.settleTime + 0.08
  private static let lineTime = 0.3, overlap = 0.06, circleTime = 0.45, wingTime = 0.07

  /// The group: the circle's pieces, the line and the head's two strokes, at 90 % with the marker's soft shadow; drawn
  /// in after `lead` (or whole, `keepsProgress`, where it already was).
  private func buildConnector(line: HintLine, target: CGRect, colour: NSColor, appearance: NSAppearance, dark: Bool, keepsProgress: Bool = false) {
    let wasDrawn = keepsProgress && drawn
    let opacity = connector?.opacity ?? 0
    connector?.removeFromSuperlayer()
    drawTask?.cancel()
    let group = CALayer()
    group.frame = bounds
    group.allowsGroupOpacity = true
    group.opacity = keepsProgress ? opacity : 0
    group.shadowColor = NSColor.black.cgColor
    group.shadowOpacity = Float(dark ? 0.4 : 0.16)
    group.shadowRadius = 1.5
    let ink = colour.cgColor(in: appearance)
    let circle = HandCircle(around: target, within: bounds)
    let arrow = HintMarker.arrow(line, landingOn: circle)
    var circlePieces: [(CAShapeLayer, [CGFloat], [CGFloat])] = []
    for piece in circle.pieces() {
      let shape = CAShapeLayer()
      let path = CGMutablePath()
      path.addLines(between: piece.points)
      shape.path = path
      shape.fillColor = nil
      shape.strokeColor = ink
      shape.lineWidth = piece.width
      shape.lineCap = .round
      shape.lineJoin = .round
      shape.strokeEnd = wasDrawn ? 1 : 0
      // How far along its own length each of its points is, for the pen's pace.
      var lengths: [CGFloat] = [0]
      for i in 1..<piece.points.count {
        lengths.append(lengths[i - 1] + hypot(piece.points[i].x - piece.points[i - 1].x, piece.points[i].y - piece.points[i - 1].y))
      }
      let total = max(lengths.last ?? 1, 0.0001)
      circlePieces.append((shape, piece.along, lengths.map { $0 / total }))
      group.addSublayer(shape)
    }
    func stroke(_ path: CGPath) -> CAShapeLayer {
      let shape = CAShapeLayer()
      shape.path = path
      shape.fillColor = nil
      shape.strokeColor = ink
      shape.lineWidth = HintMarker.width
      shape.lineCap = .round
      shape.lineJoin = .round
      shape.strokeEnd = wasDrawn ? 1 : 0
      group.addSublayer(shape)
      return shape
    }
    let lineLayer = stroke(HintMarker.line(arrow))
    let (first, second) = HintMarker.wings(arrow)
    let wing1 = stroke(first), wing2 = stroke(second)
    layer?.addSublayer(group)
    TwinShadow.setOffset(down: 0.5, on: group)
    connector = group
    guard !wasDrawn else { return }
    drawn = false
    let moves = self.moves
    drawTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(moves ? Self.lead : 0.12))
      guard let self, !Task.isCancelled, self.connector === group else { return }
      self.drawn = true
      let all = [lineLayer, wing1, wing2] + circlePieces.map { $0.0 }
      guard moves else {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for shape in all { shape.strokeEnd = 1 }
        CATransaction.commit()
        // (Whole, faded in: `.animation(moves ? nil : .easeOut(duration: 0.22), value: drawn)`.)
        self.sync(animated: true)
        return
      }
      self.sync(animated: true)
      let now = CACurrentMediaTime()
      let speed = Motion.duration(1) > 0 ? 1 / Motion.duration(1) : 1
      // The circle: 0 → 1 along the whole stroke on an ease-in-out, each piece drawing its share.
      for (shape, along, share) in circlePieces {
        shape.strokeEnd = 1
        shape.add(Self.circleAnimation(along: along, share: share, begin: now, speed: speed), forKey: "draw")
      }
      let afterCircle = Self.circleTime - Self.overlap
      func draw(_ shape: CAShapeLayer, delay: Double, duration: Double) {
        shape.strokeEnd = 1
        let animation = CABasicAnimation(keyPath: "strokeEnd")
        animation.fromValue = 0
        animation.toValue = 1
        animation.duration = duration  // motion: the marker's strokes, at the app's length through `speed`
        animation.timingFunction = CAMediaTimingFunction(controlPoints: 0, 0, 0.58, 1)
        animation.beginTime = now + delay / speed
        animation.speed = Float(speed)
        animation.fillMode = .backwards
        shape.add(animation, forKey: "draw")
      }
      draw(lineLayer, delay: afterCircle, duration: Self.lineTime)
      draw(wing1, delay: afterCircle + Self.lineTime, duration: Self.wingTime)
      draw(wing2, delay: afterCircle + Self.lineTime + Self.wingTime, duration: Self.wingTime)
    }
  }

  /// One piece of the circle drawing in as the pen passes it: the whole stroke's progress runs 0 → 1 on an ease-in-out
  /// over `circleTime`, and this piece's end follows where that progress is along it (by length, as a stroke end is).
  private static func circleAnimation(along: [CGFloat], share: [CGFloat], begin: CFTimeInterval, speed: Double) -> CAAnimation {
    let curve = CAMediaTimingFunction(controlPoints: 0.42, 0, 0.58, 1)
    let steps = 60
    var times: [NSNumber] = [], values: [NSNumber] = []
    for i in 0...steps {
      let t = Double(i) / Double(steps)
      let progress = CGFloat(ease(curve, t))
      var value: CGFloat = 0
      if let first = along.first, let last = along.last {
        if progress <= first { value = 0 } else if progress >= last { value = 1 } else {
          var k = 1
          while k < along.count - 1, along[k] < progress { k += 1 }
          let f = (progress - along[k - 1]) / max(along[k] - along[k - 1], 0.0001)
          value = share[k - 1] + (share[k] - share[k - 1]) * f
        }
      }
      times.append(NSNumber(value: t))
      values.append(NSNumber(value: Double(value)))
    }
    let animation = CAKeyframeAnimation(keyPath: "strokeEnd")
    animation.keyTimes = times
    animation.values = values
    animation.duration = circleTime  // motion: the hand's circle, 0.45 s, at the app's length through `speed`
    animation.calculationMode = .linear
    animation.beginTime = begin
    animation.speed = Float(speed)
    animation.fillMode = .backwards
    return animation
  }

  /// The curve's progress at time `t` (0…1).
  private static func ease(_ curve: CAMediaTimingFunction, _ t: Double) -> Double {
    var c1: [Float] = [0, 0], c2: [Float] = [0, 0]
    curve.getControlPoint(at: 1, values: &c1)
    curve.getControlPoint(at: 2, values: &c2)
    let (x1, y1, x2, y2) = (Double(c1[0]), Double(c1[1]), Double(c2[0]), Double(c2[1]))
    func bezier(_ s: Double, _ a: Double, _ b: Double) -> Double { 3 * a * s * (1 - s) * (1 - s) + 3 * b * s * s * (1 - s) + s * s * s }
    var low = 0.0, high = 1.0
    for _ in 0..<30 {
      let mid = (low + high) / 2
      if bezier(mid, x1, x2) < t { low = mid } else { high = mid }
    }
    return bezier((low + high) / 2, y1, y2)
  }

  // MARK: The walkthrough's end

  /// The intro's band of light after Get started (`TourFinaleSweep`): a soft band, tilted 20°, across the whole window
  /// from left to right in 0.8 s at an even pace. Always neutral, never the accent: white, added as light on a dark window
  /// and laid over a light one.
  func sweep() {
    sweepLayer?.removeFromSuperlayer()
    guard let host = layer, bounds.width > 0 else { return }
    let dark = ColorMath.isDark(effectiveAppearance)
    let colour = NSColor.white.withAlphaComponent(dark ? 0.12 : 0.45).cgColor
    let width = max(188, bounds.width * 0.2)
    let band = CAGradientLayer()
    band.colors = [NSColor.clear.cgColor, colour, NSColor.clear.cgColor]
    band.locations = [0, 0.5, 1]
    band.startPoint = CGPoint(x: 0, y: 0.5)
    band.endPoint = CGPoint(x: 1, y: 0.5)
    band.bounds = CGRect(x: 0, y: 0, width: width, height: bounds.height * 2)
    if dark { band.compositingFilter = "plusL" }
    // Its middle moves from 1.5 widths left of the window to 2.5 widths past its right edge (`-width * 2 + (w + 4w)·at`,
    // the band's left edge), at the window's middle height.
    let fromX = -width * 2 + width / 2, toX = -width * 2 + bounds.width + width * 4 + width / 2
    let midY = bounds.midY
    host.addSublayer(band)
    sweepLayer = band
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    // 20° clockwise on screen, whichever way the layer's y runs.
    band.transform = CATransform3DMakeRotation(20 * .pi / 180 * (band.contentsAreFlipped() ? 1 : -1), 0, 0, 1)
    band.position = CGPoint(x: toX, y: midY)
    CATransaction.commit()
    let move = CABasicAnimation(keyPath: "position.x")
    move.fromValue = fromX
    move.toValue = toX
    move.duration = 0.8  // motion: the intro's band of light after Get started, now across the window as the walkthrough ends
    move.timingFunction = CAMediaTimingFunction(name: .linear)
    move.speed = Float(1 / max(Motion.duration(1), 0.0001))
    move.fillMode = .both
    move.isRemovedOnCompletion = false
    band.add(move, forKey: "sweep")
    let length = Motion.duration(0.8)
    Task { @MainActor [weak self, weak band] in
      try? await Task.sleep(for: .seconds(length + 0.05))
      band?.removeFromSuperlayer()
      if self?.sweepLayer === band { self?.sweepLayer = nil }
    }
  }
}
