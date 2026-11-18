import AppKit
import DewCore
import SwiftUI

// The guide's box and card as SwiftUI views (GuidePlayer.swift): kept apart so the AppKit twin
// shares the player and its windows, and draws its own (GuidePlayer+Twin.swift).

extension GuideMarkWindow {
  static func makeContent(_ model: GuideMarkModel) -> NSView { NSHostingView(rootView: GuideMarkView(model: model)) }
}

extension GuideCardPanel {
  static func makeContent(_ model: GuideCardModel, palette: Palette) -> NSView {
    FirstClickHostingView(rootView: AnyView(GuideCardView(model: model).environment(palette)))
  }
}

private final class FirstClickHostingView: NSHostingView<AnyView> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct GuideMarkView: View {
  let model: GuideMarkModel

  var body: some View {
    let colour = Color(nsColor: model.colour)
    let box = model.box
    ZStack(alignment: .topLeading) {
      let radius = min(8, box.height / 2)
      AgentCornerBrackets(radius: radius)
        .stroke(colour, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
        .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(colour.opacity(model.done ? 0.18 : 0.06)))
        .shadow(color: colour.opacity(0.35), radius: 4)
        .frame(width: box.width, height: box.height)
        .position(x: box.midX, y: box.midY)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .allowsHitTesting(false)
  }
}

private struct GuideCardView: View {
  let model: GuideCardModel

  var body: some View {
    let colour = Color.dewAgent
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        Circle().fill(colour).frame(width: 7, height: 7)
        Text("Help · \(model.title)").font(.system(size: 11, weight: .semibold)).foregroundStyle(colour).lineLimit(1)
      }
      if model.finished {
        HStack(spacing: 6) {
          Image(systemName: "checkmark.circle.fill").foregroundStyle(colour)
          Text("Done").font(.system(size: 13, weight: .semibold))
        }
        if !model.note.isEmpty { Text(verbatim: model.note).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true) }
      } else {
        Text(verbatim: model.missing ? "Can't find that here. Next goes on without it." : model.note)
          .font(.system(size: 13, weight: .semibold))
          .fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 6) {
          if model.done {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(colour)
          }
          Text(model.total > 1 ? "Step \(model.index + 1) of \(model.total)" : "")
            .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
          Spacer(minLength: 8)
          Button(model.index + 1 < model.total ? "Next" : "Done") { model.next() }
            .controlSize(.small)
            .e2eFrame("guide.next")
          Button { model.end() } label: { Text("End") + Text("  esc").foregroundColor(.secondary) }
            .controlSize(.small)
            .e2eFrame("guide.end")
        }
      }
    }
    .padding(12)
    .frame(width: 300, alignment: .leading)
    // The glass laid out with room for the notch: drawn outside its frame, the glass and tint were clipped off it.
    .background(GuideCardGlass(colour: colour, notch: model.notch).padding(-GuideCardShape.depth))
    .padding(GuideCardPanel.inset)
    .e2eFrame("guide.card")
  }
}

/// The card's outline as a SwiftUI shape (`GuideCardShape`, GuidePlayer.swift).
extension GuideCardShape: Shape {
  /// `rect` has `depth` of room all round: the card is inside it, the notch in that room.
  func path(in rect: CGRect) -> Path {
    let r = rect.insetBy(dx: Self.depth, dy: Self.depth)
    let body = RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: r)
    guard let notch else { return body }
    let (d, w, o) = (Self.depth, Self.halfBase, notch.offset)
    // The base a point inside the edge, so the union has no hairline where they meet.
    let (a, tip, b): (CGPoint, CGPoint, CGPoint)
    switch notch.edge {
    case .top: (a, tip, b) = (CGPoint(x: r.minX + o - w, y: r.minY + 1), CGPoint(x: r.minX + o, y: r.minY - d), CGPoint(x: r.minX + o + w, y: r.minY + 1))
    case .bottom: (a, tip, b) = (CGPoint(x: r.minX + o + w, y: r.maxY - 1), CGPoint(x: r.minX + o, y: r.maxY + d), CGPoint(x: r.minX + o - w, y: r.maxY - 1))
    case .leading: (a, tip, b) = (CGPoint(x: r.minX + 1, y: r.minY + o + w), CGPoint(x: r.minX - d, y: r.minY + o), CGPoint(x: r.minX + 1, y: r.minY + o - w))
    case .trailing: (a, tip, b) = (CGPoint(x: r.maxX - 1, y: r.minY + o - w), CGPoint(x: r.maxX + d, y: r.minY + o), CGPoint(x: r.maxX - 1, y: r.minY + o + w))
    }
    var triangle = Path()
    triangle.move(to: a)
    triangle.addArc(tangent1End: tip, tangent2End: b, radius: 2.5)
    triangle.addLine(to: b)
    triangle.closeSubpath()
    return body.union(triangle)
  }
}

/// `AgentPointGlass` in the card's notched shape: the glass, the window's fill over it, Dew Agent's tint, a hairline in
/// Dew Agent's colour so the notch reads as the card's, and a soft shadow outside the shape only.
struct GuideCardGlass: View {
  let colour: Color
  let notch: (edge: GuideCardPlacement.Edge, offset: CGFloat)?
  @Environment(Palette.self) private var palette
  @Environment(\.agentPointStill) private var still
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let shape = GuideCardShape(notch: notch)
    let dark = colorScheme == .dark
    ZStack {
      if LiquidGlass.isAvailable && !still {
        shape.fill(Color.clear).liquidGlass(in: shape)
        shape.fill(palette.background.opacity(Palette.glassFillOpacity(dark: dark)))
      } else {
        shape.fill(palette.background)
      }
      shape.fill(colour.opacity(AgentPointGlass.tint))
      shape.stroke(colour.opacity(dark ? 0.5 : 0.35), lineWidth: 0.75)
    }
    .background {
      shape.fill(Color.black.opacity(dark ? 0.45 : 0.14))
        .blur(radius: 3)
        .offset(y: 1.5)
        .maskedOutside(reach: 4) { shape.fill(Color.black) }
        .allowsHitTesting(false)
    }
  }
}
