import AppKit
import DewCore
import SwiftUI

// The point's card as a SwiftUI view (UIPointPlayer.swift): kept apart so the AppKit twin shares
// the player and its windows, and draws its own (UIPointPlayer+Twin.swift).

extension UIPointCardPanel {
  static func makeContent(_ model: UIPointCardModel, palette: Palette) -> NSView {
    NSHostingView(rootView: AnyView(UIPointCardView(model: model).environment(palette)))
  }
}

private struct UIPointCardView: View {
  let model: UIPointCardModel

  var body: some View {
    let colour = Color(nsColor: model.colour)
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 6) {
        Circle().fill(colour).frame(width: 7, height: 7)
        // A tag: "Dew Agent · Side page". A note: the name, then the note under it.
        Text(verbatim: model.note || model.text == nil ? model.agent : "\(model.agent) · \(model.text ?? "")")
          .font(.system(size: model.note ? 11 : 12, weight: .semibold))
          .foregroundStyle(colour)
          .lineLimit(1)
      }
      if model.note, let text = model.text {
        Text(verbatim: text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(.horizontal, model.note ? 12 : 10)
    .padding(.vertical, model.note ? 10 : 6)
    .frame(width: model.note ? 280 : nil, alignment: .leading)
    .fixedSize(horizontal: !model.note, vertical: true)
    .background(GuideCardGlass(colour: colour, notch: model.notch).padding(-GuideCardShape.depth))
    .padding(GuideCardPanel.inset)
    .e2eFrame("uiPoint.card")
    .accessibilityHidden(true)
  }
}
