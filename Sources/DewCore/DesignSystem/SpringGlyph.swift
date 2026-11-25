import SwiftUI

/// A glyph drawn the way the All workspaces box is (`ClutterBoxGlyph`): one colour, every part cut 1 pt clear of the
/// parts behind it (its halo erases what's under it), and on `open` the parts spring out one after another, then settle
/// back together.
///
/// A design (`SpringGlyphDesign`) is drawn in a 24 pt square, back to front. Each part moves with its own spring
/// (`spring(duration:bounce:)`'s maths, so it matches the gallery's mock), from where it is when `open` changes.
/// A part can ride another (`parent`), fade in or out with its spring, cut through what's under it (`cut`), or be woven
/// threads that go over and under each other (`weave`).
public struct SpringGlyph: View {
  public let design: SpringGlyphDesign
  public var open: Bool
  public var size: CGFloat

  @Environment(\.animationPolicy) private var policy
  @State private var springs: [[SpringGlyphSegment]]
  /// Frames are drawn until this time; after it every part is at its target and nothing moves.
  @State private var movingUntil: TimeInterval = 0

  public init(design: SpringGlyphDesign, open: Bool, size: CGFloat) {
    self.design = design
    self.open = open
    self.size = size
    let target: CGFloat = open ? 1 : 0
    _springs = State(initialValue: design.parts.map { _ in [SpringGlyphSegment(start: 0, from: target, velocity: 0, to: target, duration: 0, bounce: 0)] })
  }

  public var body: some View {
    Group {
      if movingUntil == 0 {
        // Still: every part where it rests, no frames ticking.
        canvas(at: .infinity)
      } else {
        TimelineView(.animation) { timeline in canvas(at: timeline.date.timeIntervalSinceReferenceDate) }
      }
    }
    // Still and moving are two views: the swap between them is never animated (a hover animation around the glyph would
    // crossfade the old pose under the moving parts).
    .transaction { $0.animation = nil }
    .frame(width: size, height: size)
    .compositingGroup()
    .onChange(of: open) { _, open in retarget(open) }
  }

  private func canvas(at time: TimeInterval) -> some View {
    Canvas { context, canvasSize in draw(in: &context, size: canvasSize, at: time) }
  }

  // MARK: Springs

  private func retarget(_ open: Bool) {
    let now = Date.timeIntervalSinceReferenceDate
    let target: CGFloat = open ? 1 : 0
    var end = now
    for (i, part) in design.parts.enumerated() where springs.indices.contains(i) {
      // Out a part at a time, with its own spring; back in all together, quickly and without a bounce, so a quick pass
      // of the pointer never sends a part past where it rests. All at once when nothing animates.
      let animate = policy.enabled
      let start = open && animate ? now + Motion.duration(part.delay) : now
      // A part still waiting its turn to come out never does.
      var chain = springs[i].filter { $0.start <= now }
      if chain.isEmpty { chain = [springs[i][0]] }
      let from = SpringGlyphSegment.value(chain, at: start), velocity = SpringGlyphSegment.velocity(chain, at: start)
      let segment = SpringGlyphSegment(start: start, from: from, velocity: velocity, to: target,
                                       duration: animate ? Motion.duration(open ? part.duration : 0.23) : 0, bounce: open ? part.bounce : 0)
      chain.append(segment)
      // Only the last two matter: the running one and the one that takes over from it.
      springs[i] = Array(chain.suffix(2))
      end = max(end, segment.start + segment.settles)
    }
    // Nothing animates (Allow Animations off): every part is already where it ends, so no frames tick.
    guard end > now else { movingUntil = 0; return }
    movingUntil = end
    let ends = end
    Task { @MainActor in
      try? await Task.sleep(for: .seconds(max(0, ends - Date.timeIntervalSinceReferenceDate) + 0.05))
      if movingUntil == ends { movingUntil = 0 }
    }
  }

  // MARK: Drawing

  private func draw(in context: inout GraphicsContext, size canvasSize: CGSize, at time: TimeInterval) {
    let unit = min(canvasSize.width, canvasSize.height) / 24
    // The 24 pt drawing, moved by the design's offset and scaled about its middle, then to the frame.
    let base = CGAffineTransform(translationX: -12, y: -12 + design.offsetY)
      .concatenating(CGAffineTransform(scaleX: design.scale, y: design.scale))
      .concatenating(CGAffineTransform(translationX: 12, y: 12))
      .concatenating(CGAffineTransform(scaleX: unit, y: unit))
    var placed: [String: CGAffineTransform] = [:]
    for (i, part) in design.parts.enumerated() where springs.indices.contains(i) {
      let progress = SpringGlyphSegment.value(springs[i], at: time)
      var transform = part.motion.transform(progress)
      if let parent = part.parent, let ride = placed[parent] { transform = transform.concatenating(ride) }
      placed[part.id] = transform
      let alpha = part.fade.alpha(progress)
      guard alpha > 0.001 else { continue }
      var c = context
      c.concatenate(transform.concatenating(base))
      c.opacity = alpha
      if part.cut {
        c.blendMode = .destinationOut
        for path in part.body { c.fill(path, with: .color(.black)) }
        continue
      }
      if let weave = part.weave {
        for piece in weave.pieces(progress) {
          c.blendMode = .destinationOut
          c.stroke(piece.halo, with: .color(.black), style: StrokeStyle(lineWidth: 2, lineCap: .butt, lineJoin: .round))
          c.blendMode = .normal
          c.fill(piece.fill, with: .foreground)
          for end in piece.ends { c.fill(end, with: .foreground) }
        }
        continue
      }
      // The halo: the part and 1 pt around it, erased.
      c.blendMode = .destinationOut
      let halo = StrokeStyle(lineWidth: 2 + part.round, lineCap: .round, lineJoin: .round)
      for path in part.body {
        c.fill(path, with: .color(.black))
        c.stroke(path, with: .color(.black), style: halo)
      }
      // The part itself, its corners rounded by `round`.
      c.blendMode = .normal
      for path in part.body {
        c.fill(path, with: .foreground)
        if part.round > 0 { c.stroke(path, with: .foreground, style: StrokeStyle(lineWidth: part.round, lineCap: .round, lineJoin: .round)) }
      }
      if !part.holes.isEmpty {
        c.blendMode = .destinationOut
        for hole in part.holes { c.fill(hole, with: .color(.black)) }
      }
    }
  }
}

/// A glyph's parts, back to front, in a 24 pt square.
public struct SpringGlyphDesign: Sendable {
  public var parts: [SpringGlyphPart]
  /// Moves the drawing down (or up) in its square.
  public var offsetY: CGFloat = 0
  /// Scales the drawing about the square's middle.
  public var scale: CGFloat = 1

  public init(offsetY: CGFloat = 0, scale: CGFloat = 1, parts: [SpringGlyphPart]) {
    self.parts = parts
    self.offsetY = offsetY
    self.scale = scale
  }
}

public struct SpringGlyphPart: Sendable {
  public enum Fade: Sendable {
    /// Always there.
    case none
    /// In with the spring, out with it.
    case appear
    /// Out with the spring.
    case disappear
    /// There only past halfway open (a part that swaps in), or only before it.
    case openHalf, shutHalf
    /// There for most of the way, then gone at the end (a link that becomes something else).
    case tail

    func alpha(_ p: CGFloat) -> CGFloat {
      let c = min(1, max(0, p))
      switch self {
      case .none: return 1
      case .appear: return c
      case .disappear: return 1 - c
      case .openHalf: return p > 0.5 ? 1 : 0
      case .shutHalf: return p > 0.5 ? 0 : 1
      case .tail: return p < 0.7 ? 1 : max(0, (1 - p) / 0.3)
      }
    }
  }

  public var id: String
  public var body: [Path]
  /// Cut through the part (they show what's behind the glyph, not the parts behind it).
  public var holes: [Path] = []
  /// Rounds the part's corners by this much (a stroke of the part's own colour).
  public var round: CGFloat = 0
  /// Erases its shape from the parts behind it instead of drawing.
  public var cut = false
  public var motion = SpringGlyphMotion()
  public var delay: Double = 0
  public var duration: Double = 0.38
  public var bounce: Double = 0.3
  public var fade = Fade.none
  /// Rides that part (listed before it): its own motion is on top of the parent's.
  public var parent: String?
  public var weave: SpringGlyphWeave?

  public init(_ id: String, _ body: [Path], holes: [Path] = [], round: CGFloat = 0, cut: Bool = false, motion: SpringGlyphMotion = .init(),
              delay: Double = 0, duration: Double = 0.38, bounce: Double = 0.3, fade: Fade = .none, parent: String? = nil,
              weave: SpringGlyphWeave? = nil) {
    self.id = id
    self.body = body
    self.holes = holes
    self.round = round
    self.cut = cut
    self.motion = motion
    self.delay = delay
    // motion: the design's own length; `SpringGlyph.retarget` scales it (and the delay) with `Motion.duration`.
    self.duration = duration
    self.bounce = bounce
    self.fade = fade
    self.parent = parent
    self.weave = weave
  }
}

/// How a part moves when the glyph opens: scaled and turned about `pivot`, then moved by (`dx`, `dy`).
public struct SpringGlyphMotion: Sendable {
  public var dx: CGFloat = 0
  public var dy: CGFloat = 0
  public var degrees: CGFloat = 0
  public var pivot = CGPoint(x: 12, y: 12)
  /// Its scale open, and at rest.
  public var scale = CGSize(width: 1, height: 1)
  public var restScale = CGSize(width: 1, height: 1)

  public init(dx: CGFloat = 0, dy: CGFloat = 0, degrees: CGFloat = 0, pivot: CGPoint = CGPoint(x: 12, y: 12),
              scale: CGSize = CGSize(width: 1, height: 1), restScale: CGSize = CGSize(width: 1, height: 1)) {
    self.dx = dx
    self.dy = dy
    self.degrees = degrees
    self.pivot = pivot
    self.scale = scale
    self.restScale = restScale
  }

  /// `progress` 0 at rest, 1 open (a spring takes it a little past 1 and back).
  func transform(_ p: CGFloat) -> CGAffineTransform {
    let sx = restScale.width + (scale.width - restScale.width) * p, sy = restScale.height + (scale.height - restScale.height) * p
    return CGAffineTransform(translationX: -pivot.x, y: -pivot.y)
      .concatenating(CGAffineTransform(scaleX: sx, y: sy))
      .concatenating(CGAffineTransform(rotationAngle: degrees * p * .pi / 180))
      .concatenating(CGAffineTransform(translationX: pivot.x + dx * p, y: pivot.y + dy * p))
  }
}

/// One spring from `from` to `to`, starting at `start` with `velocity`: SwiftUI's `spring(duration:bounce:)` (mass 1,
/// stiffness (2π / duration)², damping 4π (1 − bounce) / duration).
struct SpringGlyphSegment {
  var start: TimeInterval
  var from: CGFloat
  var velocity: CGFloat
  var to: CGFloat
  var duration: Double
  var bounce: Double

  /// Time until it is within a thousandth of its target.
  var settles: TimeInterval { duration <= 0 ? 0 : 1.2 * duration / max(0.05, 1 - bounce) }

  func value(_ t: TimeInterval) -> CGFloat {
    if duration <= 0 || t >= settles { return to }
    if t <= 0 { return from }
    let w = 2 * Double.pi / duration, zeta = 1 - bounce, x0 = Double(from - to), v0 = Double(velocity)
    let x: Double
    if zeta < 1 {
      let wd = w * (1 - zeta * zeta).squareRoot()
      x = exp(-zeta * w * t) * (x0 * cos(wd * t) + (v0 + zeta * w * x0) / wd * sin(wd * t))
    } else {
      x = exp(-w * t) * (x0 + (v0 + w * x0) * t)
    }
    return to + CGFloat(x)
  }

  static func value(_ chain: [SpringGlyphSegment], at time: TimeInterval) -> CGFloat {
    guard let segment = chain.last(where: { $0.start <= time }) ?? chain.first else { return 0 }
    return segment.value(time - segment.start)
  }

  static func velocity(_ chain: [SpringGlyphSegment], at time: TimeInterval) -> CGFloat {
    (value(chain, at: time + 0.001) - value(chain, at: time - 0.001)) / 0.002
  }
}

/// Threads woven over and under each other (after the T3 app icon). Each strand is y = f(x, progress). A strand is cut
/// into pieces at the midpoints between its crossings, so each piece holds at most one; at a crossing the strand
/// climbing (y falling) goes over, unless `depth` says otherwise. Pieces are drawn back to front, each with a halo
/// along its sides only, so a strand's pieces join.
public struct SpringGlyphWeave: Sendable {
  public typealias Strand = @Sendable (CGFloat, CGFloat) -> CGFloat
  public var from: CGFloat
  public var to: CGFloat
  public var width: CGFloat
  public var strands: [Strand]
  /// Which strand is in front at a crossing (higher is in front): (strand, x, progress).
  public var depth: (@Sendable (Int, CGFloat, CGFloat) -> CGFloat)?

  public init(from: CGFloat, to: CGFloat, width: CGFloat, strands: [Strand], depth: (@Sendable (Int, CGFloat, CGFloat) -> CGFloat)? = nil) {
    self.from = from
    self.to = to
    self.width = width
    self.strands = strands
    self.depth = depth
  }

  struct Piece {
    var z: CGFloat
    var fill: Path
    var halo: Path
    var ends: [Path]
  }

  func pieces(_ p: CGFloat) -> [Piece] {
    let n = 120, span = to - from
    let ys = strands.map { f in (0...n).map { k in f(from + span * CGFloat(k) / CGFloat(n), p) } }
    func slope(_ i: Int, _ x: CGFloat) -> CGFloat { (strands[i](x + 0.01, p) - strands[i](x - 0.01, p)) / 0.02 }
    var crossings = strands.map { _ in [(x: CGFloat, z: CGFloat)]() }
    for i in strands.indices {
      for j in strands.indices where j > i {
        for k in 0..<n {
          let d0 = ys[i][k] - ys[j][k], d1 = ys[i][k + 1] - ys[j][k + 1]
          // Two strands lying on each other for a step (both meeting at an end) cross nowhere in it.
          guard d0 != d1, d0 == 0 || d0 * d1 < 0 else { continue }
          let x = from + span * (CGFloat(k) + d0 / (d0 - d1)) / CGFloat(n)
          crossings[i].append((x, depth?(i, x, p) ?? -slope(i, x)))
          crossings[j].append((x, depth?(j, x, p) ?? -slope(j, x)))
        }
      }
    }
    var pieces: [Piece] = []
    for (i, f) in strands.enumerated() {
      let cs = crossings[i].sorted { $0.x < $1.x }
      var cuts = [from]
      for c in cs.indices.dropLast() { cuts.append((cs[c].x + cs[c + 1].x) / 2) }
      cuts.append(to)
      for q in 0..<(cuts.count - 1) {
        let a = cuts[q], b = cuts[q + 1]
        let inside = cs.filter { $0.x >= a && $0.x <= b }
        let z = inside.map(\.z).max() ?? (-1e9 + CGFloat(i))
        let startEnd = q == 0, endEnd = q == cuts.count - 2
        // Pieces of one strand overlap a little where they meet, so no hairline shows between them.
        let aa = startEnd ? a : a - 0.5, bb = endEnd ? b : b + 0.5
        let steps = max(6, Int(((bb - aa) * 3).rounded(.up)))
        var left: [CGPoint] = [], right: [CGPoint] = []
        for s in 0...steps {
          let x = aa + (bb - aa) * CGFloat(s) / CGFloat(steps), y = f(x, p)
          let dy = (f(x + 0.01, p) - f(x - 0.01, p)) / 0.02, len = (1 + dy * dy).squareRoot()
          let nx = -dy / len * width / 2, ny = 1 / len * width / 2
          left.append(CGPoint(x: x + nx, y: y + ny))
          right.append(CGPoint(x: x - nx, y: y - ny))
        }
        var fill = Path(), halo = Path()
        fill.addLines(left + right.reversed())
        fill.closeSubpath()
        halo.addLines(left)
        halo.addLines(right)
        var ends: [Path] = []
        for (real, x) in [(startEnd, aa), (endEnd, bb)] where real {
          let end = Path(ellipseIn: CGRect(x: x - width / 2, y: f(x, p) - width / 2, width: width, height: width))
          ends.append(end)
          halo.addPath(end)
        }
        pieces.append(Piece(z: z, fill: fill, halo: halo, ends: ends))
      }
    }
    return pieces.sorted { $0.z < $1.z }
  }
}

/// Shapes for designs, in the 24 pt square.
public enum GlyphShape {
  static func rotated(_ path: Path, _ degrees: CGFloat, about pivot: CGPoint) -> Path {
    guard degrees != 0 else { return path }
    return path.applying(CGAffineTransform(translationX: -pivot.x, y: -pivot.y)
      .concatenating(CGAffineTransform(rotationAngle: degrees * .pi / 180))
      .concatenating(CGAffineTransform(translationX: pivot.x, y: pivot.y)))
  }

  /// A rounded rectangle by its top-left corner.
  public static func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat, rotated degrees: CGFloat = 0,
                          about pivot: CGPoint? = nil) -> Path {
    rotated(Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: r, style: .continuous), degrees,
            about: pivot ?? CGPoint(x: x + w / 2, y: y + h / 2))
  }

  /// A rounded rectangle by its centre.
  public static func centred(_ cx: CGFloat, _ cy: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat, rotated degrees: CGFloat = 0) -> Path {
    rect(cx - w / 2, cy - h / 2, w, h, r, rotated: degrees)
  }

  public static func circle(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) -> Path {
    Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r))
  }

  /// A capsule `thickness` thick from one point to another (round ends past both).
  public static func capsule(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat, _ thickness: CGFloat) -> Path {
    let length = hypot(x2 - x1, y2 - y1) + thickness
    let degrees = atan2(y2 - y1, x2 - x1) * 180 / .pi
    return rotated(Path(roundedRect: CGRect(x: (x1 + x2) / 2 - length / 2, y: (y1 + y2) / 2 - thickness / 2, width: length, height: thickness),
                        cornerRadius: thickness / 2, style: .circular),
                   degrees, about: CGPoint(x: (x1 + x2) / 2, y: (y1 + y2) / 2))
  }

  /// A band `width` wide along a circle of radius `r`, from one angle to another (degrees, clockwise from 3 o'clock).
  public static func band(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, _ width: CGFloat, from a1: CGFloat, to a2: CGFloat) -> Path {
    var p = Path()
    p.addArc(center: CGPoint(x: cx, y: cy), radius: r + width / 2, startAngle: .degrees(a1), endAngle: .degrees(a2), clockwise: false)
    p.addArc(center: CGPoint(x: cx, y: cy), radius: r - width / 2, startAngle: .degrees(a2), endAngle: .degrees(a1), clockwise: true)
    p.closeSubpath()
    return p
  }

  /// A polygon through the points (rounded by the part's `round`).
  public static func polygon(_ points: [CGPoint]) -> Path {
    var p = Path()
    p.addLines(points)
    p.closeSubpath()
    return p
  }
}
