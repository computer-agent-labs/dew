import AppKit
import DewCore
import SwiftUI

// AgentEdgeGlowLayer.swift's SwiftUI half: today's host for the shared `AgentGlowLayerView`, and the card's shape as
// SwiftUI draws it (the AppKit twin's is in Sources/DewTwin/Shell/AgentEdgeGlowLayer+Twin.swift).

/// The glow round a card (`AgentEdgeGlows`) as one Core Animation layer: the band, blurred and clipped once into a
/// picture, and its breath an opacity animation that runs in the render server. The main thread does nothing for it from
/// one frame to the next (SwiftUI's `repeatForever` drives each frame of its own animation from the main thread). Still
/// under Reduce Motion or with animations off, at the breath's start, as before.
struct AgentEdgeGlowLayer: NSViewRepresentable {
  let colour: Color
  let cornerRadius: CGFloat

  func makeNSView(context: Context) -> AgentGlowLayerView { AgentGlowLayerView() }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: AgentGlowLayerView, context: Context) -> CGSize? {
    proposal.replacingUnspecifiedDimensions()
  }

  func updateNSView(_ view: AgentGlowLayerView, context: Context) {
    view.update(colour: NSColor(colour), cornerRadius: cornerRadius,
                breathes: context.environment.animationPolicy.enabled && !context.environment.accessibilityReduceMotion
                  && !AgentGlowDrawing.stillForTests)
  }
}

extension AgentGlowPicture {
  /// The card's shape in `rect` (`RoundedRectangle` in the window's corner style), `inset` in on every side as
  /// `InsetShape` insets it (SwiftUI's `strokeBorder`).
  static func cardPath(_ rect: CGRect, cornerRadius: CGFloat, inset: CGFloat = 0) -> CGPath {
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: WindowCorners.style)
    return inset == 0 ? shape.path(in: rect).cgPath : shape.inset(by: inset).path(in: rect).cgPath
  }
}
