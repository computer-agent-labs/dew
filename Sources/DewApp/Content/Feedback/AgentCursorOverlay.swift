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
          AgentPointer(tip: tip, colour: colour, label: cursor.label, tabID: tab.id)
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

/// The box: a 2 pt line in the session's colour a little outside the element, with a faint fill, shown for a moment
/// each time the agent acts (`serial`): it comes in with a slight settle, then fades. With animations off or Reduce
/// Motion, it appears and fades without moving.
private struct AgentTargetBox: View {
  let box: CGRect
  let colour: Color
  let serial: Int
  let tabID: UUID
  /// How long it stays before fading.
  static let shownFor: Duration = .milliseconds(1200)
  @State private var shown = false
  @State private var settled = false
  @Environment(\.animationPolicy) private var policy
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let frame = box.insetBy(dx: -3, dy: -3)
    let shape = RoundedRectangle(cornerRadius: min(6, frame.height / 2), style: .continuous)
    shape.fill(colour.opacity(0.1))
      .overlay(shape.strokeBorder(colour, lineWidth: 2))
      .shadow(color: colour.opacity(0.35), radius: 6)
      .frame(width: frame.width, height: frame.height)
      .scaleEffect(settled ? 1 : 1.06)
      .opacity(shown ? 1 : 0)
      .e2eFrame("agent.cursor.box.\(tabID.uuidString)")
      .position(x: frame.midX, y: frame.midY)
      .task(id: serial) {
        let moves = policy.enabled && !reduceMotion
        shown = true
        settled = !moves
        if moves { withAnimation(.easeOut(duration: 0.18)) { settled = true } }
        try? await Task.sleep(for: Self.shownFor)
        guard !Task.isCancelled else { return }
        withAnimation(.easeOut(duration: 0.35)) { shown = false }
      }
  }
}

/// The agent's pointer: an arrow in the session's colour with a white edge, its tip on the point, and the agent's name in
/// a small tag below it. It glides to a new point (jumps, with animations off or Reduce Motion).
private struct AgentPointer: View {
  let tip: CGPoint
  let colour: Color
  let label: String
  let tabID: UUID
  @Environment(\.animationPolicy) private var policy
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    VStack(alignment: .leading, spacing: 1) {
      AgentPointerShape()
        .fill(colour)
        .overlay(AgentPointerShape().stroke(Color.white, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round)))
        .frame(width: AgentPointerShape.size.width, height: AgentPointerShape.size.height)
        .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
      Text(label)
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(.white)
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Capsule().fill(colour))
        .padding(.leading, 9)
    }
    .fixedSize()
    .e2eFrame("agent.cursor.pointer.\(tabID.uuidString)")
    .alignmentGuide(.leading) { _ in -tip.x }
    .alignmentGuide(.top) { _ in -tip.y }
    .animation(policy.enabled && !reduceMotion ? .easeOut(duration: 0.15) : nil, value: tip)
  }
}

/// An arrow pointer, 13 × 19 pt, its tip at the top left.
struct AgentPointerShape: Shape {
  static let size = CGSize(width: 13, height: 19)
  /// The outline in a 13 × 19 box, tip at (0, 0).
  static let outline: [CGPoint] = [
    CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 16.5), CGPoint(x: 4.2, y: 12.6), CGPoint(x: 7, y: 18.8), CGPoint(x: 9.8, y: 17.6),
    CGPoint(x: 7.1, y: 11.6), CGPoint(x: 12.6, y: 11.6),
  ]

  func path(in rect: CGRect) -> Path {
    Path { path in
      path.addLines(Self.outline.map { CGPoint(x: rect.minX + $0.x, y: rect.minY + $0.y) })
      path.closeSubpath()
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
      let frame = box.insetBy(dx: -3, dy: -3)
      let path = CGPath(roundedRect: frame, cornerWidth: min(6, frame.height / 2), cornerHeight: min(6, frame.height / 2), transform: nil)
      context.addPath(path)
      context.setFillColor(colour.withAlphaComponent(0.1).cgColor)
      context.fillPath()
      context.addPath(CGPath(roundedRect: frame.insetBy(dx: 1, dy: 1), cornerWidth: min(5, frame.height / 2 - 1),
                             cornerHeight: min(5, frame.height / 2 - 1), transform: nil))
      context.setStrokeColor(colour.cgColor)
      context.setLineWidth(2)
      context.strokePath()
    }
    if let tip = cursor.point {
      let arrow = CGMutablePath()
      arrow.addLines(between: AgentPointerShape.outline.map { CGPoint(x: tip.x + $0.x, y: tip.y + $0.y) })
      arrow.closeSubpath()
      context.addPath(arrow)
      context.setFillColor(colour.cgColor)
      context.fillPath()
      context.addPath(arrow)
      context.setStrokeColor(NSColor.white.cgColor)
      context.setLineWidth(1.5)
      context.setLineJoin(.round)
      context.strokePath()
    }
    return context.makeImage()
  }
}
