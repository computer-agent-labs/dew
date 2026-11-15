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
    let colour = Color.dewAgent
    let box = model.box
    ZStack(alignment: .topLeading) {
      let radius = min(8, box.height / 2)
      AgentCornerBrackets(radius: radius)
        .stroke(colour, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
        .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(colour.opacity(model.done ? 0.18 : 0.06)))
        .shadow(color: colour.opacity(0.35), radius: 4)
        .frame(width: box.width, height: box.height)
        .position(x: box.midX, y: box.midY)
      if let card = model.card, !card.intersects(box) {
        GuideArrow(from: card, to: box)
          .stroke(colour, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
          .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .allowsHitTesting(false)
  }
}

/// A soft curve from the card's nearest edge to the box's, with an open head on the box.
private struct GuideArrow: Shape {
  let from: CGRect
  let to: CGRect

  func path(in rect: CGRect) -> Path {
    let start = CGPoint(x: min(max(to.midX, from.minX + 12), from.maxX - 12),
                        y: to.midY < from.minY ? from.minY : (to.midY > from.maxY ? from.maxY : from.midY))
    let end = CGPoint(x: min(max(start.x, to.minX + 6), to.maxX - 6), y: start.y < to.minY ? to.minY - 3 : to.maxY + 3)
    var path = Path()
    path.move(to: start)
    let control = CGPoint(x: (start.x + end.x) / 2 + (end.y - start.y) * 0.25, y: (start.y + end.y) / 2)
    path.addQuadCurve(to: end, control: control)
    // The head, along the curve's last direction.
    let angle = atan2(end.y - control.y, end.x - control.x)
    for side in [-1.0, 1.0] {
      let a = angle + .pi - side * 0.45
      path.move(to: end)
      path.addLine(to: CGPoint(x: end.x + cos(a) * 10, y: end.y + sin(a) * 10))
    }
    return path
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
    .background(AgentPointGlass(colour: colour))
    .padding(6)
    .e2eFrame("guide.card")
  }
}
