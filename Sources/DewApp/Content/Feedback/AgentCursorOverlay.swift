import AppKit
import DewCore
import SwiftUI

/// The agent's pointer over a page it's acting on, and a box round the element it's about to act on: drawn by Dew
/// in its own layer over the page's view, never in the page, so the page can't see or
/// remove it and its own screenshots don't have it (`dew screenshot --page --cursor` draws it in on request,
/// `AgentCursorDrawing`). Placed over the page view's frame (`PaneContent`); takes no clicks. Shows while the page has
/// the marker, not while the person has the page (paused) or a question is open on it.
struct AgentCursorOverlay: View {
  let tab: BrowserTab
  @Environment(Palette.self) private var palette

  var body: some View {
    let presence = AgentPresence.shared
    let cursor = presence.cursors[tab.id].flatMap { cursor in
      presence.marks[tab.id] != nil && presence.pauses[tab.id] == nil && presence.questions[tab.id] == nil
        && presence.markersHidden == 0 ? cursor : nil
    }
    ZStack(alignment: .topLeading) {
      if let cursor {
        let colour = AgentPresence.colour(of: presence.marks[tab.id]?.key, cursor.colour, else: palette.accent)
        if let box = cursor.target {
          AgentTargetBox(box: box, colour: colour, serial: cursor.serial, tabID: tab.id)
        }
        if let tip = cursor.point {
          AgentPointer(tip: tip, colour: colour, label: cursor.label, serial: cursor.serial, presses: cursor.kind == .click,
                       tabID: tab.id)
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .clipped()
    .allowsHitTesting(false)
    // E2E's frame probe only while the agent's pointer shows: a native view over every page, it was clipped each frame
    // while a Peek's cut-back closed in, about 150 ms of dropped frames per Peek in E2E runs (none outside them).
    .background { if cursor != nil { Color.clear.e2eFrame("agent.cursor.\(tab.id.uuidString)") } }
  }
}

/// The box: the corner brackets of what agents point out (`AgentCornerBrackets`, the pick), in the session's
/// colour a little outside the element, with a faint fill, shown for a moment each time the agent acts (`serial`): it
/// comes in with a slight settle, then fades. With animations off or Reduce Motion, it appears and fades without moving.
private struct AgentTargetBox: View {
  let box: CGRect
  let colour: Color
  let serial: Int
  let tabID: UUID
  /// How long it stays before fading.
  static let shownFor: Duration = .milliseconds(1200)
  @State private var shown = false
  @State private var settled = false
  @Environment(\.self) private var environment
  @Environment(\.animationPolicy) private var policy
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let frame = AgentCursorBox.frame(box)
    let radius = AgentCursorBox.radius(frame)
    AgentCornerBrackets(radius: radius)
      .stroke(colour, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
      .background { AgentLightEdge.brackets(radius: radius, colour: colour, in: environment) }
      .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(colour.opacity(0.06)))
      .shadow(color: colour.opacity(0.35), radius: 4)
      .frame(width: frame.width, height: frame.height)
      .scaleEffect(settled ? 1 : 1.06)
      .opacity(shown ? 1 : 0)
      .e2eFrame("agent.cursor.box.\(tabID.uuidString)")
      .position(x: frame.midX, y: frame.midY)
      .task(id: serial) {
        let moves = policy.enabled && !reduceMotion
        shown = true
        settled = !moves
        if moves { withAnimation(Motion.scaled(.easeOut(duration: 0.18))) { settled = true } }
        try? await Task.sleep(for: Self.shownFor)
        guard !Task.isCancelled else { return }
        withAnimation(Motion.scaled(.easeOut(duration: 0.35))) { shown = false }
      }
  }
}

/// A light agent colour (sunrise, poison: under 2 : 1 against white) on a light page: its dart, brackets and arrow get a
/// thin dark edge so they show on white (2026-11-11). The colour itself stays.
enum AgentLightEdge {
  static let ink = Color.black.opacity(0.4)
  /// How much wider the edge's stroke is than the line it's under: 0.75 pt each side.
  static let width: CGFloat = 1.5

  static func needed(_ colour: Color, in environment: EnvironmentValues) -> Bool {
    guard environment.colorScheme == .light else { return false }
    let c = colour.resolve(in: environment)
    let luminance = 0.2126 * Double(c.linearRed) + 0.7152 * Double(c.linearGreen) + 0.0722 * Double(c.linearBlue)
    return 1.05 / (luminance + 0.05) < 2
  }

  /// The edge under a box's corner brackets (2.5 pt), when it's needed.
  @ViewBuilder static func brackets(radius: CGFloat, colour: Color, in environment: EnvironmentValues) -> some View {
    if needed(colour, in: environment) {
      AgentCornerBrackets(radius: radius).stroke(ink, style: StrokeStyle(lineWidth: 2.5 + width, lineCap: .round, lineJoin: .round))
    }
  }
}

/// The box round what the agent acts on: the pointing box's outset and corner.
enum AgentCursorBox {
  static func frame(_ box: CGRect) -> CGRect { AgentPointingLayout.box(box) }
  static func radius(_ frame: CGRect) -> CGFloat { min(8, frame.height / 2, frame.width / 2) }
}

/// The agent's pointer: a paper dart in the session's colour with a white edge, its tip on the point, and the agent's name in
/// a small tag below it. It moves like a hand (pick, 2026-11-10): it glides to a new point on a soft spring, leans
/// into the move and settles with a small wobble, gives a little press when it clicks, and sways gently while it waits
/// for the agent's next step. With animations off or Reduce Motion it jumps and keeps still.
private struct AgentPointer: View {
  let tip: CGPoint
  let colour: Color
  let label: String
  let serial: Int
  let presses: Bool
  let tabID: UUID
  @State private var lean: Double = 0
  @State private var pressed = false
  @State private var movedAt = Date()
  /// It has been still a moment: the sway's timeline runs only then (no redraws while it glides).
  @State private var still = false
  @Environment(\.animationPolicy) private var policy
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var moves: Bool { policy.enabled && !reduceMotion }

  var body: some View {
    VStack(alignment: .leading, spacing: 1) {
      glyph
      AgentPointerTag(label: label, colour: colour)
    }
    .fixedSize()
    .e2eFrame("agent.cursor.pointer.\(tabID.uuidString)")
    .alignmentGuide(.leading) { _ in -tip.x }
    .alignmentGuide(.top) { _ in -tip.y }
    .animation(moves ? Motion.scaled(.spring(response: 0.42, dampingFraction: 0.86)) : nil, value: tip)
    .onChange(of: tip) { old, new in
      movedAt = Date()
      waitForStill()
      guard moves else { return }
      let dx = Double(new.x - old.x), distance = Double(hypot(new.x - old.x, new.y - old.y))
      guard distance > 4 else { return }
      // Into the move: toward where it's going sideways, more for a longer move, 10° at most.
      let target = max(-10, min(10, dx / distance * min(10, distance / 12)))
      withAnimation(Motion.scaled(.easeOut(duration: 0.12))) { lean = target }
      Task { @MainActor in
        try? await Task.sleep(for: .seconds(Motion.duration(0.2)))
        withAnimation(Motion.scaled(.spring(response: 0.45, dampingFraction: 0.55))) { lean = 0 }
      }
    }
    .onAppear { waitForStill() }
    // The first click too: the pointer comes up with that click's serial.
    .onChange(of: serial, initial: true) {
      guard moves, presses else { return }
      Task { @MainActor in
        try? await Task.sleep(for: .seconds(Motion.duration(0.3)))  // once it's there (its spring, at the app's length)
        withAnimation(Motion.scaled(.easeIn(duration: 0.07))) { pressed = true }
        try? await Task.sleep(for: .seconds(Motion.duration(0.09)))
        withAnimation(Motion.scaled(.spring(response: 0.3, dampingFraction: 0.5))) { pressed = false }
      }
    }
  }

  /// Still after 0.8 s with no move (a newer move starts the wait again).
  private func waitForStill() {
    still = false
    let at = movedAt
    Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(800))
      if movedAt == at { still = true }
    }
  }

  @ViewBuilder private var glyph: some View {
    let base = AgentPointerGlyph(colour: colour)
      .scaleEffect(pressed ? 0.84 : 1, anchor: .topLeading)
      .rotationEffect(.degrees(lean), anchor: .topLeading)
    if moves {
      TimelineView(.animation(minimumInterval: 1 / 30, paused: !still)) { context in
        // While it waits: ±4° and about a point, every 1.8 s, fading in once it has been still a moment.
        let amount = max(0, min(1, (context.date.timeIntervalSince(movedAt) - 0.8) / 0.6))
        let phase = context.date.timeIntervalSinceReferenceDate * 2 * .pi / 1.8
        base.rotationEffect(.degrees(sin(phase) * 4 * amount), anchor: .topLeading)
          .offset(y: sin(phase * 0.5 + 1) * 1.2 * amount)
      }
    } else {
      base
    }
  }
}

/// The name under the pointer (pick of four, 2026-11-10): a dot in the colour and the name on the agent's glass
/// (`AgentPointGlass`), like its tags; it was a capsule in the colour with white text.
private struct AgentPointerTag: View {
  let label: String
  let colour: Color

  var body: some View {
    HStack(spacing: 5) {
      Circle().fill(colour).frame(width: 6, height: 6)
      Text(label).font(.system(size: 11, weight: .semibold)).foregroundStyle(.primary).lineLimit(1).fixedSize()
    }
    .padding(.horizontal, 8)
    .frame(height: 20)
    .background { AgentPointGlass(colour: colour) }
    .onAgentGlass()
    .padding(.leading, 9)
    .padding(.top, 2)
  }
}

/// The pointer itself: the dart in the colour with a white edge and a small shadow.
private struct AgentPointerGlyph: View {
  let colour: Color
  @Environment(\.self) private var environment

  var body: some View {
    ZStack {
      if AgentLightEdge.needed(colour, in: environment) {
        AgentDartShape().stroke(AgentLightEdge.ink, style: StrokeStyle(lineWidth: AgentDartShape.edge + AgentLightEdge.width,
                                                                       lineCap: .round, lineJoin: .round))
      }
      AgentDartShape().fill(colour)
      AgentDartShape().stroke(Color.white, style: StrokeStyle(lineWidth: AgentDartShape.edge, lineCap: .round, lineJoin: .round))
    }
    .frame(width: AgentDartShape.size.width, height: AgentDartShape.size.height)
    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
  }
}

/// A paper dart pointing up and left, its tip on the top left of an 18 × 18 pt box: along the diagonal from the tip, two
/// wings `wing` back and `spread` out, the tail notched in to `notch`. Each corner is rounded by its own radius (cut down
/// where two would meet).
struct AgentDartShape: Shape {
  static let size = CGSize(width: 18, height: 18)
  /// The white edge's width.
  static let edge: CGFloat = 2
  static let wing: CGFloat = 16.5, spread: CGFloat = 8.5, notch: CGFloat = 12.5
  /// Corner radii (pick of four, 2026-11-10: round and a little chunky).
  static let tip: CGFloat = 2.4, wings: CGFloat = 2.8, tail: CGFloat = 5

  /// (along the diagonal from the tip, across it) → the box.
  static func at(_ along: CGFloat, _ across: CGFloat) -> CGPoint {
    let k = 0.7071
    return CGPoint(x: 0.6 + (along + across) * k, y: 0.6 + (along - across) * k)
  }

  func path(in rect: CGRect) -> Path {
    let sharp = [(0, 0), (Self.wing, Self.spread), (Self.notch, 0), (Self.wing, -Self.spread)].map { along, across in
      let p = Self.at(along, across)
      return CGPoint(x: rect.minX + p.x, y: rect.minY + p.y)
    }
    let radii = [Self.tip, Self.wings, Self.tail, Self.wings]
    // The tip and wings move out along their middle line by r / sin(half the angle) − r, so each round corner still
    // reaches where the sharp one did: the tip stays on the point. The tail's notch curves in, so it stays.
    let halves = Self.halfAngles(sharp)
    let corners = sharp.indices.map { i -> CGPoint in
      guard i != 2, radii[i] > 0 else { return sharp[i] }
      let b = sharp[i], a = sharp[(i + 3) % 4], c = sharp[(i + 1) % 4]
      let u = Self.unit(from: b, to: a), v = Self.unit(from: b, to: c)
      let out = CGVector(dx: -(u.dx + v.dx), dy: -(u.dy + v.dy))
      let size = hypot(out.dx, out.dy), push = radii[i] / sin(halves[i]) - radii[i]
      return CGPoint(x: b.x + out.dx / size * push, y: b.y + out.dy / size * push)
    }
    return Self.rounded(corners, radii: radii)
  }

  static func unit(from a: CGPoint, to b: CGPoint) -> CGVector {
    let length = hypot(b.x - a.x, b.y - a.y)
    return CGVector(dx: (b.x - a.x) / length, dy: (b.y - a.y) / length)
  }

  /// Half the inside angle at each corner.
  static func halfAngles(_ corners: [CGPoint]) -> [CGFloat] {
    let n = corners.count
    return (0..<n).map { i in
      let u = unit(from: corners[i], to: corners[(i + n - 1) % n]), v = unit(from: corners[i], to: corners[(i + 1) % n])
      return acos(max(-1, min(1, u.dx * v.dx + u.dy * v.dy))) / 2
    }
  }

  /// A closed outline through `corners`, each rounded by its radius; two roundings sharing a side never take more than
  /// 90% of it.
  static func rounded(_ corners: [CGPoint], radii: [CGFloat]) -> Path {
    let n = corners.count
    func length(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(b.x - a.x, b.y - a.y) }
    let halves = halfAngles(corners)
    let reach = (0..<n).map { i in radii[i] > 0 ? radii[i] / tan(halves[i]) : 0 }
    let scale: [CGFloat] = (0..<n).map { i in
      let before = (i + n - 1) % n, after = (i + 1) % n
      let s1 = reach[i] + reach[before] > 0 ? 0.9 * length(corners[before], corners[i]) / (reach[i] + reach[before]) : 1
      let s2 = reach[i] + reach[after] > 0 ? 0.9 * length(corners[i], corners[after]) / (reach[i] + reach[after]) : 1
      return min(1, s1, s2)
    }
    return Path { p in
      let last = corners[n - 1], first = corners[0]
      p.move(to: CGPoint(x: (last.x + first.x) / 2, y: (last.y + first.y) / 2))
      for i in 0..<n {
        let r = reach[i] * scale[i] * tan(halves[i])
        if r > 0.01 {
          p.addArc(tangent1End: corners[i], tangent2End: corners[(i + 1) % n], radius: r)
        } else {
          p.addLine(to: corners[i])
        }
      }
      p.closeSubpath()
    }
  }
}

/// The pointer and box drawn into a page's own screenshot, when asked (`dew screenshot --page --cursor`): the last place
/// the agent acted, whether or not the box has faded on screen.
enum AgentCursorDrawing {
  static func draw(_ cursor: AgentPresence.Cursor, colour: NSColor, on image: CGImage) -> CGImage? {
    let width = image.width, height = image.height
    guard cursor.viewSize.width > 0, let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    // View points (top left) → image pixels (bottom left).
    let scale = CGFloat(width) / cursor.viewSize.width
    context.translateBy(x: 0, y: CGFloat(height))
    context.scaleBy(x: scale, y: -scale)
    if let box = cursor.target {
      let frame = AgentCursorBox.frame(box), radius = AgentCursorBox.radius(frame)
      context.addPath(CGPath(roundedRect: frame, cornerWidth: radius, cornerHeight: radius, transform: nil))
      context.setFillColor(colour.withAlphaComponent(0.06).cgColor)
      context.fillPath()
      context.addPath(AgentCornerBrackets(radius: radius).path(in: frame).cgPath)
      context.setStrokeColor(colour.cgColor)
      context.setLineWidth(2.5)
      context.setLineCap(.round)
      context.setLineJoin(.round)
      context.strokePath()
    }
    if let tip = cursor.point {
      let arrow = AgentDartShape().path(in: CGRect(origin: tip, size: AgentDartShape.size)).cgPath
      context.addPath(arrow)
      context.setFillColor(colour.cgColor)
      context.fillPath()
      context.addPath(arrow)
      context.setStrokeColor(NSColor.white.cgColor)
      context.setLineWidth(AgentDartShape.edge)
      context.setLineJoin(.round)
      context.strokePath()
    }
    return context.makeImage()
  }
}
