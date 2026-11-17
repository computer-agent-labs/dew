import AppKit
import DewCore
import SwiftUI

/// What agents point out to the person on a page (`dew point`, `dew ask-human --point`): a box round an element or
/// area, with a tag, a note beside it, or a note with an arrow to it. Drawn by Dew in its
/// own layer over the page's view, never in the page: the page can't see, move or remove it, and its own screenshots
/// don't have it. Placed over the page view's frame (`PaneContent`), so it can't reach Dew's own controls; takes no
/// clicks; keeps off the agent's marker and a question's banner (`AgentPresence.keepClear`, in the card's space).
///
/// Every part says it's the agent's: the session's colour on brackets round the box, and a dot in it beside the text on the
/// agent's tinted glass. Text is plain, one line for a tag and up to four for a note (`AgentPointing.text`).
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
    let boxes = entries.compactMap { entry -> (id: String, box: CGRect)? in
      entry.item.rect.map { (entry.id, AgentPointingLayout.box(AgentCursorGeometry.viewRect($0, facts: entry.item.facts, viewWidth: size.width))) }
    }
    let placed = AgentPointOverlay.placed(entries, boxes: boxes, viewSize: size, clear: Array(clear.values))
    ZStack(alignment: .topLeading) {
      ForEach(entries, id: \.id) { entry in
        // Where its tag or note goes: with the page's others, in the order of what they point at (`placed`).
        AgentPointingView(entry: entry.item, key: entry.key, id: entry.id, serial: entry.serial, viewSize: size,
                          spot: placed[entry.id]?.frame, away: placed[entry.id]?.away ?? false,
                          banner: clear["question"], edgeAlong: along[entry.id], tabID: tabID)
      }
    }
    .frame(width: size.width, height: size.height, alignment: .topLeading)
    .onAgentGlass()
  }
}

/// The appearance every agent part on a page takes: the palette's, as Dew's
/// other bubbles over a page (`FolderPeek`, `TopBarToolTip`), so the glass's fill (`palette.background`, the page's colour
/// in Magic) and the text on it agree.
private struct AgentGlassScheme: ViewModifier {
  @Environment(Palette.self) private var palette

  func body(content: Content) -> some View {
    content.environment(\.colorScheme, palette.resolvedColorScheme)
  }
}

extension View {
  func onAgentGlass() -> some View { modifier(AgentGlassScheme()) }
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
      // The palette's appearance, as on screen (`onAgentGlass`), not the screenshot's caller's.
      .environment(\.colorScheme, palette.resolvedColorScheme)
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
  /// Where each tag and note on the page goes: in the order of what they point at, off Dew's own things and
  /// every box (`AgentPointingLayout.stack`), and whether it ended so far off its box that it takes a leader to it. A
  /// note the agent placed itself (`noteAt`) stays where it was put.
  static func placed(_ entries: [AgentPresence.PointingBook.Entry], boxes: [(id: String, box: CGRect)], viewSize: CGSize,
                     clear: [CGRect]) -> [String: (frame: CGRect, away: Bool)] {
    let spots = entries.compactMap { entry -> AgentPointingLayout.Spot? in
      guard let text = entry.item.text, entry.item.noteAt == nil, let box = boxes.first(where: { $0.id == entry.id })?.box,
            AgentPointingLayout.offView(box, view: viewSize) == nil else { return nil }
      let beside = AgentPointingView.besides(entry.item, box, viewSize: viewSize)
      switch entry.item.style {
      case .box:
        return .init(id: entry.id, size: AgentPointingTag.size(text: text), box: beside, gap: AgentPointingLayout.tagGap, tag: true)
      case .note, .arrow:
        return .init(id: entry.id, size: AgentPointingNote.size(text: text, site: entry.item.site), box: beside,
                     gap: entry.item.style == .arrow ? AgentPointingLayout.arrowGap : AgentPointingLayout.noteGap)
      }
    }
    let frames = AgentPointingLayout.stack(spots, view: viewSize, avoid: clear + boxes.map(\.box))
    var result: [String: (frame: CGRect, away: Bool)] = [:]
    for spot in spots { if let frame = frames[spot.id] { result[spot.id] = (frame, AgentPointingLayout.isAway(frame, from: spot)) } }
    return result
  }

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
  /// Its tag's or note's frame (`AgentPointOverlay.placed`), and whether that's far enough off its box to take a leader.
  let spot: CGRect?
  let away: Bool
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
      if moves { withAnimation(Motion.scaled(.easeOut(duration: 0.2))) { shown = true } } else { shown = true }
    }
  }

  @ViewBuilder private func drawing(_ box: CGRect) -> some View {
    let note = noteFrame(box)
    let tag = tagFrame(box)
    let from = entry.fromQuestion ? banner : note ?? tag
    if let from, entry.style == .arrow || entry.fromQuestion || away, let arrow = AgentPointingLayout.arrow(from: from, to: box, facingSide: !entry.fromQuestion) {
      AgentPointingArrow(arrow: arrow, colour: colour, draws: moves, serial: serial, viewSize: viewSize)
    }
    AgentPointingBox(box: box, colour: colour, e2eName: "agent.point.box.\(tabID.uuidString).\(id)")
    if let frame = tag, let text = entry.text {
      AgentPointingTag(text: text, colour: colour)
        .frame(width: frame.width, height: frame.height)
        .pointFrame("agent.point.tag.\(tabID.uuidString).\(id)")
        .position(x: frame.midX, y: frame.midY)
    }
    if let note, let text = entry.text {
      AgentPointingNote(text: text, site: entry.site, colour: colour)
        .frame(width: note.width, height: note.height)
        .pointFrame("agent.point.note.\(tabID.uuidString).\(id)")
        .position(x: note.midX, y: note.midY)
    }
  }

  private func noteFrame(_ box: CGRect) -> CGRect? {
    guard entry.style != .box, let text = entry.text else { return nil }
    let size = AgentPointingNote.size(text: text, site: entry.site)
    if let at = entry.noteAt {
      let p = AgentCursorGeometry.viewPoint(at, facts: entry.facts, viewWidth: viewSize.width)
      return AgentPointingLayout.clamp(CGRect(origin: p, size: size), in: viewSize)
    }
    return spot ?? AgentPointingLayout.note(size: size, box: Self.besides(entry, box, viewSize: viewSize), view: viewSize,
                                            far: entry.style == .arrow)
  }

  private func tagFrame(_ box: CGRect) -> CGRect? {
    guard entry.style == .box, let text = entry.text else { return nil }
    return spot ?? AgentPointingLayout.tag(size: AgentPointingTag.size(text: text), box: Self.besides(entry, box, viewSize: viewSize),
                                           view: viewSize)
  }

  /// The box and what follows the element on its line (a heading's "[edit]"), which a tag or note beside it keeps clear
  /// of; the arrow still goes to the box.
  static func besides(_ entry: AgentPresence.Pointing, _ box: CGRect, viewSize: CGSize) -> CGRect {
    guard let rect = entry.rect, let end = entry.lineEnd, end > rect.maxX else { return box }
    let rest = AgentCursorGeometry.viewRect(CGRect(x: rect.maxX, y: rect.minY, width: end - rect.maxX, height: rect.height),
                                            facts: entry.facts, viewWidth: viewSize.width)
    let right = rest.maxX + AgentPointingLayout.boxOutset
    return right > box.maxX ? CGRect(x: box.minX, y: box.minY, width: right - box.minX, height: box.height) : box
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

/// The box: corner brackets round the element, like a viewfinder's (pick of six, 2026-11-07): a 2.5 pt line in
/// the colour at each corner, round on the corner, a soft light of the colour behind them and a faint fill. Still: no
/// breathing (a glow that pulses for ever was the loudest thing on the page).
private struct AgentPointingBox: View {
  let box: CGRect
  let colour: Color
  let e2eName: String
  @Environment(\.self) private var environment

  var body: some View {
    let radius = min(8, box.height / 2)
    AgentCornerBrackets(radius: radius)
      .stroke(colour, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
      .background { AgentLightEdge.brackets(radius: radius, colour: colour, in: environment) }
      .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(colour.opacity(0.05)))
      .shadow(color: colour.opacity(0.35), radius: 4)
      .frame(width: box.width, height: box.height)
      .pointFrame(e2eName)
      .position(x: box.midX, y: box.midY)
  }
}

/// An L at each corner of the rect, round on the corner. Each arm (with its curve) is a quarter of its side, at least
/// the curve and 4 pt and at most the curve and 12 pt, and never over 32 % of the side: the gap between two arms stays
/// over a third of the side, so on a small button the brackets don't nearly meet and read as a broken box.
struct AgentCornerBrackets: Shape {
  var radius: CGFloat
  /// Half the line, so the stroke sits inside the rect.
  var inset: CGFloat = 1.25

  static func arm(side: CGFloat, radius: CGFloat) -> CGFloat {
    min(max(side * 0.25, radius + 4), radius + 12, side * 0.32)
  }

  func path(in rect: CGRect) -> Path {
    let box = rect.insetBy(dx: inset, dy: inset)
    let r = min(radius, box.width / 4, box.height / 4)
    let ax = Self.arm(side: box.width, radius: r), ay = Self.arm(side: box.height, radius: r)
    let (x0, y0, x1, y1) = (box.minX, box.minY, box.maxX, box.maxY)
    var p = Path()
    func corner(_ from: CGPoint, _ start: CGPoint, _ tip: CGPoint, _ end: CGPoint, _ to: CGPoint) {
      p.move(to: from); p.addLine(to: start)
      p.addQuadCurve(to: end, control: tip); p.addLine(to: to)
    }
    corner(CGPoint(x: x0, y: y0 + ay), CGPoint(x: x0, y: y0 + r), CGPoint(x: x0, y: y0), CGPoint(x: x0 + r, y: y0), CGPoint(x: x0 + ax, y: y0))
    corner(CGPoint(x: x1 - ax, y: y0), CGPoint(x: x1 - r, y: y0), CGPoint(x: x1, y: y0), CGPoint(x: x1, y: y0 + r), CGPoint(x: x1, y: y0 + ay))
    corner(CGPoint(x: x1, y: y1 - ay), CGPoint(x: x1, y: y1 - r), CGPoint(x: x1, y: y1), CGPoint(x: x1 - r, y: y1), CGPoint(x: x1 - ax, y: y1))
    corner(CGPoint(x: x0 + ax, y: y1), CGPoint(x: x0 + r, y: y1), CGPoint(x: x0, y: y1), CGPoint(x: x0, y: y1 - r), CGPoint(x: x0, y: y1 - ay))
    return p
  }
}

/// "● Your work email": a dot in the colour and the label on the agent's glass (`AgentPointGlass`), beside the box. Without
/// the agent's name: the marker and the glow name it, and two or three tags would each say it again (2026-11-05).
private struct AgentPointingTag: View {
  let text: String
  let colour: Color

  static let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
  static let height: CGFloat = 24

  static func size(text: String) -> CGSize {
    CGSize(width: ceil(AgentPointingText.width(text, font) + 7 + 7 + 20), height: height)
  }

  var body: some View {
    HStack(spacing: 7) {
      Circle().fill(colour).frame(width: 7, height: 7)
      Text(verbatim: text).font(Font(Self.font)).foregroundStyle(.primary).lineLimit(1).fixedSize()
    }
    .padding(.horizontal, 10)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .background { AgentPointGlass(colour: colour) }
    .onAgentGlass()
  }
}

/// A note: a bigger tag, one line where it fits (up to four, `width` wide), so beside a heading it sits in the heading's
/// row, not over the text under it (pick, 2026-11-09). No name line, like a tag.
private struct AgentPointingNote: View {
  let text: String
  /// The page's site, said first in the secondary colour (`dew point --site`; Dew Agent on a secret field or a page it opened):
  /// Dew's words before the agent's.
  var site: String?
  let colour: Color

  static let width: CGFloat = 320
  static let padding: CGFloat = 10
  static let font = NSFont.systemFont(ofSize: 13, weight: .semibold)

  static func size(text: String, site: String? = nil) -> CGSize {
    let inner = width - padding * 2 - 7 - 7
    let shown = (site.map { "\($0) · " } ?? "") + text
    let w = min(inner, AgentPointingText.width(shown, font))
    let h = AgentPointingText.height(shown, font, width: w, lines: 4)
    return CGSize(width: ceil(w + 7 + 7 + padding * 2), height: ceil(max(h, 16) + 7 + 7))
  }

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 7) {
      Circle().fill(colour).frame(width: 7, height: 7).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 0.5 }
      ((site.map { Text(verbatim: "\($0) · ").foregroundColor(.secondary) } ?? Text(verbatim: "")).font(Font(Self.font))
        + Text(verbatim: text).font(Font(Self.font)).foregroundColor(.primary)
      ).lineLimit(4)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.horizontal, Self.padding)
    .padding(.vertical, 7)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .background { AgentPointGlass(colour: colour) }
    .onAgentGlass()
  }
}

/// What a tag, a note or a question's banner sits on: the frame's glass, tinted with the agent's colour as much as a
/// selected page row is with its section's (25%), so it reads as the agent's and not any pop-up, with the page rows'
/// emboss (a thin light inside its top and right, a soft shadow down and right) and their corner
/// (`Metrics.tabRowCornerRadius`, 10). Solid in a still drawing (a page's screenshot: `ImageRenderer` draws no glass)
/// and before macOS 26.
struct AgentPointGlass: View {
  let colour: Color
  @Environment(Palette.self) private var palette
  @Environment(\.agentPointStill) private var still
  @Environment(\.colorScheme) private var colorScheme

  /// A selected page row's tint (`TabRowView.tabColor`).
  static let tint = 0.25

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Metrics.tabRowCornerRadius, style: .continuous)
    ZStack {
      if LiquidGlass.isAvailable && !still {
        // The glass alone, then the frame's fill over it, not inside it: regular Liquid Glass
        // takes its light or dark from what's behind it, so over a light page a dark window's fill inside it came out
        // light, under text that follows the window (white): unreadable. Over it, the fill keeps the window's appearance
        // and the text reads on it, over any page; the glass still blurs the page through it.
        shape.fill(Color.clear).liquidGlass(in: shape)
        shape.fill(palette.background.opacity(Palette.glassFillOpacity(dark: colorScheme == .dark)))
      } else {
        shape.fill(palette.background)
      }
      shape.fill(colour.opacity(Self.tint))
    }
    .embossed(cornerRadius: Metrics.tabRowCornerRadius)
  }
}

/// The arrow (pick "Marker", 2026-11-09): a 4 pt felt-tip line in the colour with an open head, a swoosh that
/// leaves its note square and lands square on the box's edge, straight for its last `AgentPointingLayout.arrowNeck` so
/// the head sits on the line (`AgentPointingLayout.arrow`). Line and head are one layer of ink, so where they meet is no
/// darker. From a question's banner far off, only its end shows, fading in. No outline: a soft shadow is enough on any
/// page and it doesn't wipe out the letters under it. It draws itself in from the note (shows whole, with animations off
/// or Reduce Motion).
private struct AgentPointingArrow: View {
  let arrow: AgentPointingLayout.Arrow
  let colour: Color
  let draws: Bool
  let serial: Int
  let viewSize: CGSize
  @State private var drawn: CGFloat = 0
  @Environment(\.agentPointStill) private var still
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.self) private var environment

  static let width: CGFloat = 4
  static let headLength: CGFloat = 11
  /// Each side of the head off the line, radians.
  static let spread: CGFloat = 0.5

  var body: some View {
    let line = Path { p in
      p.move(to: arrow.start)
      p.addCurve(to: arrow.neck, control1: arrow.control1, control2: arrow.control2)
      p.addLine(to: arrow.end)
    }
    let (end, angle, length) = (arrow.end, arrow.angle, Self.headLength)
    let head = Path { p in
      p.move(to: CGPoint(x: end.x - length * cos(angle - Self.spread), y: end.y - length * sin(angle - Self.spread)))
      p.addLine(to: end)
      p.addLine(to: CGPoint(x: end.x - length * cos(angle + Self.spread), y: end.y - length * sin(angle + Self.spread)))
    }
    let size = CGSize(width: max(1, viewSize.width), height: max(1, viewSize.height))
    let ink = LinearGradient(stops: [.init(color: colour.opacity(arrow.fades ? 0 : 1), location: 0),
                                     .init(color: colour, location: arrow.fades ? 0.35 : 0), .init(color: colour, location: 1)],
                             startPoint: UnitPoint(x: arrow.start.x / size.width, y: arrow.start.y / size.height),
                             endPoint: UnitPoint(x: end.x / size.width, y: end.y / size.height))
    let style = StrokeStyle(lineWidth: Self.width, lineCap: .round, lineJoin: .round)
    let amount = still ? 1 : drawn
    ZStack {
      if AgentLightEdge.needed(colour, in: environment) {
        let edge = StrokeStyle(lineWidth: Self.width + AgentLightEdge.width, lineCap: .round, lineJoin: .round)
        line.trim(from: 0, to: amount).stroke(AgentLightEdge.ink, style: edge)
        head.stroke(AgentLightEdge.ink, style: edge).opacity(amount >= 1 ? 1 : 0)
      }
      line.trim(from: 0, to: amount).stroke(ink, style: style)
      head.stroke(colour, style: style).opacity(amount >= 1 ? 1 : 0)
    }
    .compositingGroup()
    .opacity(0.9)
    .shadow(color: .black.opacity(colorScheme == .dark ? 0.4 : 0.16), radius: 1.5, y: 0.5)
    .task(id: serial) {
      guard draws else { drawn = 1; return }
      drawn = 0
      withAnimation(Motion.scaled(.easeOut(duration: 0.35))) { drawn = 1 }
    }
  }
}

/// Where a box scrolled out of view is: the label at that edge on the agent's glass, with a small copy of the pointer's
/// dart turned toward it (pick, 2026-11-10).
private struct AgentPointingEdgeSign: View {
  let edge: AgentPointingLayout.Edge
  let text: String
  let colour: Color
  @Environment(\.self) private var environment

  static let font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
  static let height: CGFloat = 22
  /// The dart's room.
  static let mark: CGFloat = 12

  /// Its width: the dart, the text, and the padding.
  static func width(_ text: String) -> CGFloat { AgentPointingText.width(text, font) + mark + 5 + 18 }

  /// The dart points up and to the left: turned to the edge.
  private var angle: Double {
    switch edge {
    case .top: return 45
    case .right: return 135
    case .bottom: return 225
    case .left: return -45
    }
  }

  var body: some View {
    HStack(spacing: 5) {
      ZStack {
        if AgentLightEdge.needed(colour, in: environment) {
          AgentDartShape().stroke(AgentLightEdge.ink, style: StrokeStyle(lineWidth: AgentDartShape.edge + AgentLightEdge.width,
                                                                         lineCap: .round, lineJoin: .round))
        }
        AgentDartShape().fill(colour)
        AgentDartShape().stroke(Color.white, style: StrokeStyle(lineWidth: AgentDartShape.edge, lineCap: .round, lineJoin: .round))
      }
      .frame(width: AgentDartShape.size.width, height: AgentDartShape.size.height)
      .rotationEffect(.degrees(angle))
      .scaleEffect(0.62)
      .frame(width: Self.mark, height: Self.mark)
      Text(verbatim: text).font(Font(Self.font)).lineLimit(1).foregroundStyle(.primary)
    }
    .padding(.horizontal, 9)
    .frame(height: Self.height)
    .background { AgentPointGlass(colour: colour) }
    .onAgentGlass()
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
