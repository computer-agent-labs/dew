import AppKit
import DewCore
import QuartzCore

/// Moving together, on the bar's move (the row narrowing or widening): the rightmost item that moves leads on the move's
/// curve. Narrowing, each item after it stands still until the one before it (on its right) arrives a normal gap away,
/// then goes on with it, so the row ends packed with nothing having moved apart; widening, it mirrors: they go together
/// from the start and each stops at its place, the leftmost first. What goes or comes holds still where it's drawn and
/// the moving edges cover or uncover it, as without this (`FoldMotion`).
///
/// Each item's way is its leading and trailing edges' distance still to go (pill points, positive while right of where
/// it ends), sampled over the move; its layer runs that way as keyframes, and every cut riding one of its edges runs on
/// the same samples. Every way is a function of the share still to go alone, so the samples are spaced by that share
/// (close together where the curve is fast) rather than by time: an edge setting off with its pusher, between two
/// samples, starts no more than a sample's share of the pusher's distance early.
@MainActor
final class RowPush {
  /// The move's curve: the share of its way still to go at each sample, 1 at the start, 0 at the end.
  let left: [CGFloat]
  /// When each sample is, as a share of the move's length.
  private let times: [Double]
  private let duration: CFTimeInterval
  private let speed: Float
  private let motion: Animation
  /// An item's edges' distance still to go at each sample.
  struct Way {
    var lead: [CGFloat]
    var trail: [CGFloat]
  }
  private var ways: [ObjectIdentifier: Way] = [:]

  /// For `motion` on `layer`'s clock; nil without one, or for a curve it can't sample.
  init?(_ motion: Animation?, on layer: CALayer) {
    guard let motion else { return nil }
    self.motion = motion
    let curve = motion.caAnimation(keyPath: "position", in: layer)
    let length = curve.duration
    guard length > 0 else { return nil }
    duration = length
    speed = curve.speed
    if let known = Self.sampled.first(where: { $0.curve == motion.curve && $0.length == length }) {
      (times, left) = (known.times, known.left)
    } else {
      (times, left) = Self.samples(motion.curve, length: length)
      Self.sampled = [(motion.curve, length, times, left)] + Self.sampled.prefix(7)
    }
  }

  /// The last few curves' samples: the bar's moves take a handful of curves, each sampled once.
  private static var sampled: [(curve: Animation.Curve, length: Double, times: [Double], left: [CGFloat])] = []

  /// The curve's samples: a new one each time the share still to go changes by 1/200 of its whole travel (an overshoot
  /// included), or 1/40 of the move passes; no more than 240 in all with its start and end, so a slowed move (a longer
  /// curve) takes no more.
  private static func samples(_ curve: Animation.Curve, length: Double) -> (times: [Double], left: [CGFloat]) {
    let steps = 2000
    let fine = (0...steps).map { remaining(curve, at: length * Double($0) / Double(steps)) }
    let travel = zip(fine, fine.dropFirst()).reduce(0) { $0 + abs($1.1 - $1.0) }
    let longest = 40
    let share = max(1 / 200, travel / Double(240 - longest - 2))
    var times: [Double] = [0]
    var left: [CGFloat] = [1]
    var last = (step: 0, value: 1.0)
    for k in 1..<steps where abs(fine[k] - last.value) >= share || (k - last.step) * longest >= steps {
      times.append(Double(k) / Double(steps))
      left.append(CGFloat(fine[k]))
      last = (k, fine[k])
    }
    times.append(1)
    left.append(0)
    return (times, left)
  }

  /// Its own way on the move's curve.
  func own(_ distance: CGFloat) -> [CGFloat] { left.map { distance * $0 } }

  /// The way of an edge going `distance` when the edge before it in the row's order (on its right, or the item's own
  /// trailing edge for its leading one) goes `pusher`'s way over `pusherDistance`. Narrowing, it stands still until the
  /// pusher is a normal gap away (its distance still to go no more than this edge's), then goes on with it; widening,
  /// it goes with the pusher from the start and stops at its place. When it goes further than its pusher, or the other
  /// way, nothing pushes it: it goes on the move's curve, as without moving together.
  func pushed(_ distance: CGFloat, by pusher: [CGFloat], over pusherDistance: CGFloat) -> [CGFloat] {
    if distance >= 0, pusherDistance >= 0 {
      return left.indices.map { k in min(distance, max(pusher[k], distance * left[k])) }
    }
    if distance <= 0, pusherDistance <= 0 {
      return left.indices.map { k in
        let pulled = pusher[k] - pusherDistance
        return distance + min(-distance, max(pulled, -distance * (1 - left[k])))
      }
    }
    return own(distance)
  }

  func record(_ object: AnyObject, _ way: Way) { ways[ObjectIdentifier(object)] = way }
  func way(of object: AnyObject) -> Way? { ways[ObjectIdentifier(object)] }

  /// `layer`, at its end frame already, moved there on `way` from `drawn` (where it shows now): what moved it stops.
  func move(_ layer: CALayer, from drawn: CGRect, to end: CGRect, _ way: Way) {
    LayerMotion.stop(layer, "position")
    LayerMotion.stop(layer, "bounds.size")
    let ax = layer.anchorPoint.x
    let dy = drawn.minY - end.minY
    let flipped = layer.superlayer.map { !$0.contentsAreFlipped() } ?? false
    let positions = left.indices.map { k -> CGPoint in
      let width = way.trail[k] - way.lead[k]
      let y = dy * left[k]
      return CGPoint(x: way.lead[k] + ax * width, y: flipped ? -y : y)
    }
    add(keyframes("position", positions, additive: true) { NSValue(point: $0) }, to: layer, "position")
    if left.indices.contains(where: { abs(way.trail[$0] - way.lead[$0]) > 0.01 }) || drawn.height != end.height {
      let sizes = left.indices.map { k in CGPoint(x: way.trail[k] - way.lead[k], y: (drawn.height - end.height) * left[k]) }
      add(keyframes("bounds.size", sizes, additive: true) { NSValue(size: CGSize(width: $0.x, height: $0.y)) }, to: layer, "bounds.size")
    }
  }

  /// Everything of `layer` (a view at `frame`, pill points, standing still) before `from` and past `to` hidden on the
  /// move, each edge on its own sampled way (pill points; nil: no edge on that side). With neither, it's whole
  /// (coming) or gone at once (`going`). The cut is gone once the move ends.
  func cut(_ layer: CALayer, frame: CGRect, from lead: [CGFloat]?, to trail: [CGFloat]?, going: Bool) {
    guard lead != nil || trail != nil || going else {
      layer.mask = nil
      return
    }
    let mask = CALayer()
    mask.backgroundColor = NSColor.black.cgColor
    mask.anchorPoint = .zero
    layer.mask = mask
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    func shown(_ k: Int) -> CGRect {
      guard lead != nil || trail != nil else { return .zero }
      let lo = (lead?[k] ?? frame.minX - 4000) - frame.minX
      let hi = (trail?[k] ?? frame.maxX + 4000) - frame.minX
      return CGRect(x: lo, y: -40, width: max(0, hi - lo), height: frame.height + 80)
    }
    let end = shown(left.count - 1)
    mask.bounds = CGRect(origin: .zero, size: end.size)
    mask.position = end.origin
    CATransaction.commit()
    if lead != nil || trail != nil {
      let frames = left.indices.map(shown)
      add(keyframes("position", frames.map(\.origin), additive: false) { NSValue(point: $0) }, to: mask, "position")
      add(keyframes("bounds.size", frames.map { CGPoint(x: $0.width, y: $0.height) }, additive: false) {
        NSValue(size: CGSize(width: $0.x, height: $0.y))
      }, to: mask, "bounds.size")
    }
    after(on: mask) { [weak layer, weak mask] in
      guard let layer, let mask, layer.mask === mask else { return }
      layer.mask = nil
    }
  }

  /// `mask`, on a layer at `frame` (pill points) whose leading edge runs `lead`, ending at `trail` (pill points) on each
  /// sample, `margin` before the layer's start and above and below it: the edge a held title is cut by. It stays where
  /// the way ends: its owner takes it off.
  func edge(_ mask: CALayer, frame: CGRect, riding lead: [CGFloat], to trail: [CGFloat], margin: CGFloat) {
    let widths = left.indices.map { k in max(0, trail[k] - (frame.minX + lead[k])) + margin }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    mask.anchorPoint = .zero
    mask.position = CGPoint(x: -margin, y: -margin)
    mask.bounds = CGRect(x: 0, y: 0, width: widths[widths.count - 1], height: frame.height + 2 * margin)
    CATransaction.commit()
    LayerMotion.stop(mask, "bounds.size")
    add(keyframes("bounds.size", widths.map { CGPoint(x: $0, y: frame.height + 2 * margin) }, additive: false) {
      NSValue(size: CGSize(width: $0.x, height: $0.y))
    }, to: mask, "bounds.size")
  }

  /// `done` once the move is over, on the layer's clock (a slowed clock slows it too).
  func after(on layer: CALayer, _ done: @escaping @MainActor () -> Void) {
    LayerMotion.after(motion, on: layer, done)
  }

  /// A keyframe animation of `values` (one a sample, two numbers each), keeping only the samples it needs: one is left
  /// out when the line between the samples kept either side of it passes within `Self.slack` of it (in both numbers),
  /// so a short or straight way takes a few keyframes and a long curved one more, each drawn within that of its samples.
  private func keyframes(_ keyPath: String, _ values: [CGPoint], additive: Bool, _ box: (CGPoint) -> NSValue) -> CAKeyframeAnimation {
    let kept = Self.needed(values, at: times)
    let animation = CAKeyframeAnimation(keyPath: keyPath)
    animation.values = kept.map { box(values[$0]) }
    animation.keyTimes = kept.map { NSNumber(value: times[$0]) }
    animation.calculationMode = .linear
    // motion: the move's own curve's length and speed, already at the app's length (it came through the policy)
    animation.duration = duration
    animation.speed = speed
    animation.isAdditive = additive
    LayerMotion.startsShown(animation)
    return animation
  }

  /// How far a keyframe animation may pass from a sample it leaves out, in points (`keyframes`).
  static let slack: CGFloat = 0.1

  /// The samples of `values` (at `times`) that keyframes need, the first and last always: from each kept one, the next
  /// kept is the furthest whose straight line from it passes within `slack` of every sample between (its slope inside
  /// each one's band, as seen from the kept one), in one pass.
  static func needed(_ values: [CGPoint], at times: [Double]) -> [Int] {
    guard values.count > 2 else { return Array(values.indices) }
    var kept = [0]
    var anchor = 0
    var low = (x: -CGFloat.infinity, y: -CGFloat.infinity), high = (x: CGFloat.infinity, y: CGFloat.infinity)
    var last = 0
    var k = 1
    while k < values.count {
      let dt = CGFloat(times[k] - times[anchor])
      let a = values[anchor], v = values[k]
      let slope = (x: (v.x - a.x) / dt, y: (v.y - a.y) / dt)
      if slope.x >= low.x, slope.x <= high.x, slope.y >= low.y, slope.y <= high.y {
        last = k
        low = (max(low.x, (v.x - slack - a.x) / dt), max(low.y, (v.y - slack - a.y) / dt))
        high = (min(high.x, (v.x + slack - a.x) / dt), min(high.y, (v.y + slack - a.y) / dt))
        k += 1
      } else {
        kept.append(last)
        anchor = last
        low = (-.infinity, -.infinity)
        high = (.infinity, .infinity)
        k = anchor + 1
      }
    }
    if kept.last != values.count - 1 { kept.append(values.count - 1) }
    return kept
  }

  private static var serial = 0
  private func add(_ animation: CAAnimation, to layer: CALayer, _ keyPath: String) {
    Self.serial &+= 1
    layer.add(animation, forKey: "dew.\(keyPath).push\(Self.serial)")
  }

  /// The share of the way still to go `t` seconds into the curve (its own time): a mass–spring from rest, or the ease.
  static func remaining(_ curve: Animation.Curve, at t: Double) -> Double {
    switch curve {
    case let .spring(mass, stiffness, damping):
      let w0 = (stiffness / mass).squareRoot()
      let zeta = damping / (2 * (stiffness * mass).squareRoot())
      if zeta < 0.999 {
        let wd = w0 * (1 - zeta * zeta).squareRoot()
        return exp(-zeta * w0 * t) * (cos(wd * t) + zeta * w0 / wd * sin(wd * t))
      }
      if zeta <= 1.001 { return exp(-w0 * t) * (1 + w0 * t) }
      let root = (zeta * zeta - 1).squareRoot()
      let r1 = -w0 * (zeta - root), r2 = -w0 * (zeta + root)
      return (r2 * exp(r1 * t) - r1 * exp(r2 * t)) / (r2 - r1)
    case let .bezier(duration, x1, y1, x2, y2):
      let x = min(1, max(0, t / duration))
      func bez(_ u: Double, _ p1: Double, _ p2: Double) -> Double { 3 * (1 - u) * (1 - u) * u * p1 + 3 * (1 - u) * u * u * p2 + u * u * u }
      func slope(_ u: Double, _ p1: Double, _ p2: Double) -> Double { 3 * (1 - u) * (1 - u) * p1 + 6 * (1 - u) * u * (p2 - p1) + 3 * u * u * (1 - p2) }
      // Newton's method from x itself, then halving where the slope is too flat for it.
      var u = x
      for _ in 0..<8 {
        let error = bez(u, x1, x2) - x
        if abs(error) < 1e-7 { return 1 - bez(u, y1, y2) }
        let d = slope(u, x1, x2)
        if abs(d) < 1e-6 { break }
        u -= error / d
      }
      var lo = 0.0, hi = 1.0
      u = x
      for _ in 0..<40 where hi - lo > 1e-7 {
        if bez(u, x1, x2) < x { lo = u } else { hi = u }
        u = (lo + hi) / 2
      }
      return 1 - bez(u, y1, y2)
    }
  }
}
