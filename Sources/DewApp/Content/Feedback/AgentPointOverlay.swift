import AppKit
import DewCore
import SwiftUI

/// What agents point out to the person on a page (`dew point`, `dew ask-human --point`): a box round an element or
/// area, with a tag, a note beside it, or a note with an arrow to it. Drawn by Dew in its
/// own layer over the page's view, never in the page: the page can't see, move or remove it, and its own screenshots
/// don't have it. Placed over the page view's frame (`PaneContent`), so it can't reach Dew's own controls; takes no
/// clicks; keeps off the agent's marker and a question's banner (`AgentPresence.keepClear`, in the card's space).
///
/// Every part says it's the agent's: the session's colour in the marker's style (a dot and the label in a capsule like the
/// marker, or a card with the colour along its top and the agent's name, like the question's banner). Text is plain, one line for a tag
/// and up to four for a note (`AgentPointing.text`).
struct AgentPointOverlay: View {
  let tab: BrowserTab
  /// The page view's top left in the card (`cardSpace`), where Dew's own things over the page are measured.
  let origin: CGPoint
  static let cardSpace = "agent.card"

  var body: some View {
    let presence = AgentPresence.shared
    GeometryReader { geometry in
      let entries = presence.markersHidden == 0 ? presence.pointings(on: tab.id).filter { !$0.item.pending } : []
      let clear = (presence.keepClear[tab.id] ?? [:]).mapValues { $0.offsetBy(dx: -origin.x, dy: -origin.y) }
      AgentPointLayer(tabID: tab.id, entries: entries, size: geometry.size, clear: clear)
    }
    .clipped()
    .allowsHitTesting(false)
    .accessibilityHidden(true)
    .e2eFrame("agent.point.\(tab.id.uuidString)")
  }
}

/// What's pointed out on a page, laid out for a view `size`: on screen (`AgentPointOverlay`), or drawn into the page's
/// own screenshot when asked (`AgentPointDrawing`).
struct AgentPointLayer: View {
  let tabID: UUID
  let entries: [AgentPresence.PointingBook.Entry]
  let size: CGSize
  /// Dew's own things over the page, in the page view's points (`keepClear`).
  let clear: [String: CGRect]

  var body: some View {
    let along = AgentPointOverlay.edgeSigns(entries, viewSize: size)
    ZStack(alignment: .topLeading) {
      ForEach(entries, id: \.id) { entry in
        AgentPointingView(entry: entry.item, key: entry.key, id: entry.id, serial: entry.serial, viewSize: size, avoid: Array(clear.values),
                          banner: clear["question"], edgeAlong: along[entry.id], tabID: tabID)
      }
    }
    .frame(width: size.width, height: size.height, alignment: .topLeading)
  }
}

extension EnvironmentValues {
  /// Drawn still, as it looks once in (a screenshot): no fade, no drawing in, no breathing.
  @Entry var agentPointStill = false
}

/// `e2eFrame`, but not in a still drawing: its probe is an AppKit view, which `ImageRenderer` can't draw.
private struct AgentPointFrame: ViewModifier {
  let id: String
  @Environment(\.agentPointStill) private var still

  func body(content: Content) -> some View {
    if still { content } else { content.e2eFrame(id) }
  }
}

private extension View {
  func pointFrame(_ id: String) -> some View { modifier(AgentPointFrame(id: id)) }
}

/// What's pointed out on a page, drawn into its own screenshot (`dew screenshot --page --cursor`): the same views as on
/// screen, rendered still at the image's scale.
@MainActor
enum AgentPointDrawing {
  static func draw(_ tabID: UUID, viewSize: CGSize, palette: Palette, scheme: ColorScheme, on image: CGImage) -> CGImage? {
    let entries = AgentPresence.shared.pointings(on: tabID).filter { !$0.item.pending }
    guard !entries.isEmpty, viewSize.width > 0, viewSize.height > 0 else { return nil }
    let layer = AgentPointLayer(tabID: tabID, entries: entries, size: viewSize, clear: [:])
      .environment(palette)
      .environment(\.colorScheme, scheme)
      .environment(\.agentPointStill, true)
    let renderer = ImageRenderer(content: layer)
    renderer.scale = CGFloat(image.width) / viewSize.width
    guard let over = renderer.cgImage,
          let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    let all = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    context.draw(image, in: all)
    context.draw(over, in: all)
    return context.makeImage()
  }
}

extension AgentPointOverlay {
  /// Where along its edge each sign for a box out of view goes, spread so none covers another.
  static func edgeSigns(_ entries: [AgentPresence.PointingBook.Entry], viewSize: CGSize) -> [String: CGFloat] {
    let signs = entries.compactMap { entry -> (id: String, edge: AgentPointingLayout.Edge, along: CGFloat, length: CGFloat)? in
      guard let rect = entry.item.rect else { return nil }
      let box = AgentPointingLayout.box(AgentCursorGeometry.viewRect(rect, facts: entry.item.facts, viewWidth: viewSize.width))
      guard let edge = AgentPointingLayout.offView(box, view: viewSize) else { return nil }
      let side = edge.edge == .top || edge.edge == .bottom
      let length = side ? AgentPointingEdgeSign.width(entry.item.text ?? entry.item.agent) : AgentPointingEdgeSign.height
      return (entry.id, edge.edge, edge.along, length)
    }
    return AgentPointingLayout.spread(signs, view: viewSize)
  }
}

/// One pointing: its box (or a sign at the view's edge while it's scrolled out of it), and its tag, note and arrow.
private struct AgentPointingView: View {
  let entry: AgentPresence.Pointing
  /// Whose it is: its colour, as the agent's marker and pointer (`AgentPresence.colour(of:)`; Dew Agent's purple).
  let key: AgentCallerKey
  let id: String
  let serial: Int
  let viewSize: CGSize
  let avoid: [CGRect]
  let banner: CGRect?
  /// Where along the edge its sign goes, spread from the others (`AgentPointOverlay.edgeSigns`).
  let edgeAlong: CGFloat?
  let tabID: UUID
  @Environment(Palette.self) private var palette
  @Environment(\.animationPolicy) private var policy
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var shown = false
  @Environment(\.agentPointStill) private var still

  private var moves: Bool { policy.enabled && !reduceMotion }
  private var colour: Color { AgentPresence.colour(of: key, entry.colour, else: palette.accent) }

  var body: some View {
    let box = entry.rect.map { AgentPointingLayout.box(AgentCursorGeometry.viewRect($0, facts: entry.facts, viewWidth: viewSize.width)) }
    ZStack(alignment: .topLeading) {
      if let box {
        if let edge = AgentPointingLayout.offView(box, view: viewSize) {
          AgentPointingEdgeSign(edge: edge.edge, text: entry.text ?? entry.agent, colour: colour)
            .pointFrame("agent.point.edge.\(tabID.uuidString).\(id)")
            .position(edgeSpot(edge))
        } else {
          drawing(box)
        }
      }
    }
    .opacity(shown || still ? 1 : 0)
    .task(id: serial) {
      shown = false
      if moves { withAnimation(.easeOut(duration: 0.2)) { shown = true } } else { shown = true }
    }
  }

  @ViewBuilder private func drawing(_ box: CGRect) -> some View {
    let note = noteFrame(box)
    let from = entry.fromQuestion ? banner.map { CGRect(x: $0.midX - 1, y: $0.maxY - 2, width: 2, height: 2) } : note
    if let from, entry.style == .arrow || entry.fromQuestion, let arrow = AgentPointingLayout.arrow(from: from, to: box) {
      AgentPointingArrow(arrow: arrow, colour: colour, outline: palette.background, draws: moves, serial: serial)
    }
    AgentPointingBox(box: box, colour: colour, breathes: moves, e2eName: "agent.point.box.\(tabID.uuidString).\(id)")
    if entry.style == .box, let text = entry.text {
      let size = AgentPointingTag.size(text: text)
      let frame = AgentPointingLayout.tag(size: size, box: box, view: viewSize, avoid: avoid)
      AgentPointingTag(text: text, colour: colour)
        .frame(width: frame.width, height: frame.height)
        .pointFrame("agent.point.tag.\(tabID.uuidString).\(id)")
        .position(x: frame.midX, y: frame.midY)
    }
    if let note, let text = entry.text {
      AgentPointingNote(agent: entry.agent, text: text, colour: colour)
        .frame(width: note.width, height: note.height)
        .pointFrame("agent.point.note.\(tabID.uuidString).\(id)")
        .position(x: note.midX, y: note.midY)
    }
  }

  private func noteFrame(_ box: CGRect) -> CGRect? {
    guard entry.style != .box, let text = entry.text else { return nil }
    let size = AgentPointingNote.size(agent: entry.agent, text: text)
    if let at = entry.noteAt {
      let p = AgentCursorGeometry.viewPoint(at, facts: entry.facts, viewWidth: viewSize.width)
      return AgentPointingLayout.clamp(CGRect(origin: p, size: size), in: viewSize)
    }
    return AgentPointingLayout.note(size: size, box: box, view: viewSize, avoid: avoid, far: entry.style == .arrow)
  }

  private func edgeSpot(_ edge: (edge: AgentPointingLayout.Edge, along: CGFloat)) -> CGPoint {
    let inset: CGFloat = 22, along = edgeAlong ?? edge.along
    let half = AgentPointingEdgeSign.width(entry.text ?? entry.agent) / 2
    switch edge.edge {
    case .top: return CGPoint(x: along, y: inset)
    case .bottom: return CGPoint(x: along, y: viewSize.height - inset)
    case .left: return CGPoint(x: AgentPointingLayout.margin + half, y: along)
    case .right: return CGPoint(x: viewSize.width - AgentPointingLayout.margin - half, y: along)
    }
  }
}

/// The box: a 2.5 pt line in the colour round the element, a faint fill, and a soft glow that breathes slowly (still,
/// with animations off or Reduce Motion).
private struct AgentPointingBox: View {
  let box: CGRect
  let colour: Color
  let breathes: Bool
  let e2eName: String
  @State private var bright = false
  @Environment(\.agentPointStill) private var still

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: min(8, box.height / 2), style: .continuous)
    shape.fill(colour.opacity(0.06))
      .overlay(shape.strokeBorder(colour, lineWidth: 2.5))
      .background(shape.stroke(colour.opacity(bright || still ? 0.35 : 0.15), lineWidth: 8).blur(radius: 4))
      .frame(width: box.width, height: box.height)
      .pointFrame(e2eName)
      .position(x: box.midX, y: box.midY)
      .onAppear {
        guard breathes else { bright = true; return }
        withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) { bright = true }
      }
  }
}

/// "● Your work email": the marker's capsule, on the box's corner. Without the agent's name: the marker and the glow
/// name it, and two or three tags would each say it again (2026-11-05); a note card keeps it.
private struct AgentPointingTag: View {
  let text: String
  let colour: Color
  @Environment(Palette.self) private var palette

  static let font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)

  static func size(text: String) -> CGSize {
    CGSize(width: ceil(AgentPointingText.width(text, font) + 7 + 7 + 20), height: 23)
  }

  var body: some View {
    HStack(spacing: 7) {
      Circle().fill(colour).frame(width: 7, height: 7)
      Text(verbatim: text).font(Font(Self.font)).foregroundStyle(.primary).lineLimit(1).fixedSize()
    }
    .padding(.horizontal, 10)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .background {
      Capsule().fill(palette.background)
        .overlay(Capsule().strokeBorder(colour.opacity(0.8), lineWidth: 1))
        .shadow(color: .black.opacity(0.14), radius: 6, y: 2)
    }
  }
}

/// A note: a small card like the question's banner, the colour along its top, the agent's name, then the note.
private struct AgentPointingNote: View {
  let agent: String
  let text: String
  let colour: Color
  @Environment(Palette.self) private var palette

  static let width: CGFloat = 240
  static let padding: CGFloat = 12
  static let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
  static let agentFont = NSFont.systemFont(ofSize: 11, weight: .semibold)

  static func size(agent: String, text: String) -> CGSize {
    let inner = width - padding * 2
    let one = AgentPointingText.width(text, font)
    let w = min(inner, max(one, AgentPointingText.width(agent, agentFont) + 14))
    let h = AgentPointingText.height(text, font, width: w, lines: 4)
    return CGSize(width: ceil(w + padding * 2), height: ceil(h + 3 + padding + 15 + 5 + padding))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 6) {
        Circle().fill(colour).frame(width: 6, height: 6)
        Text(verbatim: agent).font(Font(Self.agentFont)).foregroundStyle(.secondary).lineLimit(1)
      }
      .frame(height: 15)
      Text(verbatim: text).font(Font(Self.font)).foregroundStyle(.primary).lineLimit(4)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.horizontal, Self.padding)
    .padding(.top, Self.padding + 3)
    .padding(.bottom, Self.padding)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background {
      let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
      shape.fill(palette.background)
        .overlay(alignment: .top) { Rectangle().fill(colour).frame(height: 3) }
        .clipShape(shape)
        .overlay(shape.strokeBorder(colour.opacity(0.5), lineWidth: 1))
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
    }
  }
}

/// The arrow: a bowed line in the colour with an outline so it reads on any page, and a head at the box. It draws itself
/// in from the note (shows whole, with animations off or Reduce Motion).
private struct AgentPointingArrow: View {
  let arrow: AgentPointingLayout.Arrow
  let colour: Color
  let outline: Color
  let draws: Bool
  let serial: Int
  @State private var drawn: CGFloat = 0
  @Environment(\.agentPointStill) private var still

  var body: some View {
    let line = Path { p in
      p.move(to: arrow.start)
      p.addCurve(to: arrow.neck, control1: arrow.control1, control2: arrow.control2)
      p.addLine(to: arrow.end)
    }
    let head = Path { p in
      let length: CGFloat = 11, spread: CGFloat = 0.45
      p.move(to: arrow.end)
      p.addLine(to: CGPoint(x: arrow.end.x - length * cos(arrow.angle - spread), y: arrow.end.y - length * sin(arrow.angle - spread)))
      p.addLine(to: CGPoint(x: arrow.end.x - length * cos(arrow.angle + spread), y: arrow.end.y - length * sin(arrow.angle + spread)))
      p.closeSubpath()
    }
    let amount = still ? 1 : drawn
    ZStack {
      line.trim(from: 0, to: amount).stroke(outline, style: StrokeStyle(lineWidth: 6, lineCap: .round))
      line.trim(from: 0, to: amount).stroke(colour, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
      head.stroke(outline, style: StrokeStyle(lineWidth: 3.5, lineJoin: .round)).opacity(amount >= 1 ? 1 : 0)
      head.fill(colour).opacity(amount >= 1 ? 1 : 0)
    }
    .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
    .task(id: serial) {
      guard draws else { drawn = 1; return }
      drawn = 0
      withAnimation(.easeOut(duration: 0.35)) { drawn = 1 }
    }
  }
}

/// Where a box scrolled out of view is: a capsule at that edge with an arrow toward it.
private struct AgentPointingEdgeSign: View {
  let edge: AgentPointingLayout.Edge
  let text: String
  let colour: Color

  private var symbol: String {
    switch edge {
    case .top: return "arrow.up"
    case .bottom: return "arrow.down"
    case .left: return "arrow.left"
    case .right: return "arrow.right"
    }
  }

  static let font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
  static let height: CGFloat = 22

  /// Its width: the arrow, the text, and the padding.
  static func width(_ text: String) -> CGFloat { AgentPointingText.width(text, font) + 10 + 5 + 18 }

  var body: some View {
    HStack(spacing: 5) {
      Image(systemName: symbol).font(.system(size: 10, weight: .bold)).frame(width: 10)
      Text(verbatim: text).font(Font(Self.font)).lineLimit(1)
    }
    .foregroundStyle(.white)
    .padding(.horizontal, 9)
    .padding(.vertical, 4)
    .background(Capsule().fill(colour).shadow(color: .black.opacity(0.2), radius: 4, y: 1))
    .fixedSize()
  }
}

/// Text measured as the views draw it, so a part is placed before it's drawn.
enum AgentPointingText {
  static func width(_ text: String, _ font: NSFont) -> CGFloat {
    ceil((text as NSString).size(withAttributes: [.font: font]).width)
  }

  static func height(_ text: String, _ font: NSFont, width: CGFloat, lines: Int) -> CGFloat {
    let rect = (text as NSString).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                               options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
    let line = ceil(font.ascender - font.descender + font.leading)
    return min(ceil(rect.height), line * CGFloat(lines))
  }
}
