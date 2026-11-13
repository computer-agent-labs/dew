import AppKit
import DewCore
import QuartzCore

/// A page card's faint fill or its outline and typing glow (PaneCardViews.swift's `PeekCardEdgesView`, the same layer
/// properties), as a layer the card moves with its own animation: today's view sizes its layer in `layout()`, which
/// SwiftUI runs on every frame of a slide; the twin's slides run on the render server, so every layer of the card carries
/// the slide's animation itself (`TwinLayerMotion`). A change of colour, width or glow (typing starts or stops) eases
/// over on the Peek's spring, as today's.
@MainActor
final class TwinCardEdges {
  let layer = TwinStillLayer()
  private var look: PeekCardEdgesView.Look?

  init() {
    layer.cornerCurve = WindowCorners.layerCurve
    layer.shadowOffset = .zero
    layer.shadowRadius = 4
    layer.shadowOpacity = 0
    layer.actions = ["borderColor": NSNull(), "borderWidth": NSNull(), "shadowColor": NSNull(), "backgroundColor": NSNull(),
                     "cornerRadius": NSNull(), "shadowOpacity": NSNull(), "bounds": NSNull(), "position": NSNull()]
  }

  func place(_ frame: CGRect, animation: Animation?) {
    TwinLayerMotion.set(layer, frame: frame, animation: animation)
  }

  func show(_ new: PeekCardEdgesView.Look) {
    guard new != look else { return }
    let old = look
    look = new
    layer.cornerRadius = new.cornerRadius
    if new.filled {
      layer.backgroundColor = new.color
      layer.shadowOpacity = 0
      return
    }
    if AnimationPolicy.app.enabled, let old, !old.filled {
      let shown = layer.presentation() ?? layer
      if old.color != new.color { ease("borderColor", from: shown.borderColor, to: new.color) }
      if old.lineWidth != new.lineWidth { ease("borderWidth", from: shown.borderWidth, to: new.lineWidth) }
      if old.glow != new.glow { ease("shadowColor", from: shown.shadowColor, to: new.glow) }
    }
    layer.borderColor = new.color
    layer.borderWidth = new.lineWidth
    layer.shadowColor = new.glow
    layer.shadowOpacity = new.glow.alpha > 0 || (old?.glow.alpha ?? 0) > 0 ? 1 : 0
  }

  private func ease(_ keyPath: String, from: Any?, to: Any) {
    layer.add(PeekSpring.animation(keyPath, from: from, to: to), forKey: "twin.edges.\(keyPath)")
  }
}
