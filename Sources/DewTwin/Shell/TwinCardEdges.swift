import AppKit
import DewCore
import QuartzCore

/// A page card's faint fill or its outline and typing glow (PaneCardViews.swift's `PeekCardEdgesView`, the same layer
/// properties), as a layer the card moves with its own animation: today's view sizes its layer in `layout()`, which
/// SwiftUI runs on every frame of a slide; the twin's slides run on the render server, so every layer of the card carries
/// the slide's animation itself (`TwinLayerMotion`). A change of colour, width or glow (typing starts or stops) eases
/// over on the Peek's spring, as today's; the typing look itself (the width, the glow coming or going) only when the
/// person pressed a key, clicked or scrolled in the last second, else at once (`PeekCardEdgesView.lookSpringAfterInput`: a
/// page moving the focus by script, like Speedometer, would keep a spring redrawing the window).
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
    let typingLookChanges = old.map { $0.lineWidth != new.lineWidth || ($0.glow.alpha > 0) != (new.glow.alpha > 0) } ?? false
    let eases = AnimationPolicy.app.enabled && (!typingLookChanges || Self.personJustActed)
    if !eases, layer.animationKeys()?.isEmpty == false {
      for key in ["borderColor", "borderWidth", "shadowColor"] { layer.removeAnimation(forKey: "twin.edges.\(key)") }
    }
    if eases, let old, !old.filled {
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

  /// `DEW_SHELL_TYPING_SPRING_ALWAYS=1`: the spring on every change, for measuring (today's switch).
  private static let springAlways = ProcessInfo.processInfo.environment["DEW_SHELL_TYPING_SPRING_ALWAYS"] != nil
  private static var personJustActed: Bool {
    springAlways || ProcessInfo.processInfo.systemUptime - PageComebacks.lastInputAt < PeekCardEdgesView.lookSpringAfterInput
  }

  private func ease(_ keyPath: String, from: Any?, to: Any) {
    layer.add(PeekSpring.animation(keyPath, from: from, to: to), forKey: "twin.edges.\(keyPath)")
  }
}
