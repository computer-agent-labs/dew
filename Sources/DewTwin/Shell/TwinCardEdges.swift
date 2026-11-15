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
///
/// No glow, no shadow: its opacity goes to 0 at once, or once a fading glow is out, as today's (the outline sits over the
/// whole page, and a shadow there is drawn again on every page frame). The glow's shape is given as a path (the ring the
/// border draws), so the render server never works it out from the layer's pixels in a pass of its own.
@MainActor
final class TwinCardEdges {
  let layer = TwinStillLayer()
  private var look: PeekCardEdgesView.Look?
  /// Bumped on every change of glow: a fade's end only takes the shadow away if no later change came (today's).
  private var glowGeneration = 0
  /// The typing look's own springs.
  private static let lookKeys = ["borderColor", "borderWidth", "shadowColor", "shadowPath"].map { "twin.edges.\($0)" }

  init() {
    layer.cornerCurve = WindowCorners.layerCurve
    layer.shadowOffset = .zero
    layer.shadowRadius = 4
    layer.shadowOpacity = 0
    layer.actions = ["borderColor": NSNull(), "borderWidth": NSNull(), "shadowColor": NSNull(), "backgroundColor": NSNull(),
                     "cornerRadius": NSNull(), "shadowOpacity": NSNull(), "bounds": NSNull(), "position": NSNull(),
                     "shadowPath": NSNull()]
  }

  func place(_ frame: CGRect, animation: Animation?) {
    TwinLayerMotion.set(layer, frame: frame, animation: animation)
    // The glow's ring follows the size on the same curve (an outline only: the fill casts none).
    guard let look, !look.filled else { return }
    TwinLayerMotion.replace(layer, "shadowPath", to: Self.ring(in: layer.bounds, lineWidth: look.lineWidth, radius: look.cornerRadius),
                            animation: layer.shadowOpacity > 0 ? animation : nil)
  }

  func show(_ new: PeekCardEdgesView.Look) {
    let animates = AnimationPolicy.app.enabled
    // Animations turned off while something moves: where it ends, at once (today's).
    if !animates, layer.animationKeys()?.isEmpty == false {
      for key in Self.lookKeys { layer.removeAnimation(forKey: key) }
      glowGeneration &+= 1
      if let look, !look.filled, look.glow.alpha == 0 { layer.shadowOpacity = 0 }
    }
    guard new != look else { return }
    let old = look
    look = new
    layer.cornerRadius = new.cornerRadius
    if new.filled {
      layer.backgroundColor = new.color
      layer.shadowOpacity = 0
      return
    }
    let ring = Self.ring(in: layer.bounds, lineWidth: new.lineWidth, radius: new.cornerRadius)
    var glowFades = false
    let typingLookChanges = old.map { $0.lineWidth != new.lineWidth || ($0.glow.alpha > 0) != (new.glow.alpha > 0) } ?? false
    let eases = animates && (!typingLookChanges || Self.personJustActed)
    if !eases, layer.animationKeys()?.isEmpty == false {
      for key in Self.lookKeys { layer.removeAnimation(forKey: key) }
    }
    if eases, let old, !old.filled {
      let shown = layer.presentation() ?? layer
      if old.color != new.color { ease("borderColor", from: shown.borderColor, to: new.color) }
      if old.lineWidth != new.lineWidth {
        ease("borderWidth", from: shown.borderWidth, to: new.lineWidth)
        // The glow's ring widens or narrows with the border.
        if let from = shown.shadowPath { ease("shadowPath", from: from, to: ring) }
      }
      if old.glow != new.glow {
        ease("shadowColor", from: shown.shadowColor, to: new.glow)
        glowFades = old.glow.alpha > 0
      }
    }
    if old?.glow != new.glow { glowGeneration &+= 1 }
    layer.borderColor = new.color
    layer.borderWidth = new.lineWidth
    PeekCardEdgesView.lastOutlineWidth = new.lineWidth
    layer.shadowColor = new.glow
    layer.shadowPath = ring
    // No glow: no shadow pass at all, once a fading one is out.
    layer.shadowOpacity = new.glow.alpha > 0 || glowFades ? 1 : 0
    if glowFades, new.glow.alpha == 0 {
      let duration = PeekSpring.animation("shadowColor", from: nil, to: new.glow).duration
      let generation = glowGeneration
      Task { @MainActor [weak self] in
        try? await Task.sleep(for: .seconds(duration))
        guard let self, self.glowGeneration == generation else { return }
        self.layer.shadowOpacity = 0
      }
    }
  }

  /// The ring the layer's border draws: `lineWidth` wide, inside the bounds, its outer edge on the corner radius.
  private static func ring(in bounds: CGRect, lineWidth: CGFloat, radius: CGFloat) -> CGPath {
    let half = lineWidth / 2
    let rect = bounds.insetBy(dx: half, dy: half)
    guard rect.width > 0, rect.height > 0, lineWidth > 0 else { return CGMutablePath() }
    return TwinShapes.roundedRect(rect, radius: max(0, radius - half)).copy(strokingWithWidth: lineWidth, lineCap: .butt,
                                                                            lineJoin: .miter, miterLimit: 10)
  }

  /// `DEW_SHELL_TYPING_SPRING_ALWAYS=1`: the spring on every change, for measuring (today's switch).
  private static let springAlways = ProcessInfo.processInfo.environment["DEW_SHELL_TYPING_SPRING_ALWAYS"] != nil
  private static var personJustActed: Bool {
    springAlways || ProcessInfo.processInfo.systemUptime - PageComebacks.lastInputAt < PeekCardEdgesView.lookSpringAfterInput
  }

  private func ease(_ keyPath: String, from: Any?, to: Any) {
    layer.add(PeekSpring.animation(keyPath, from: from, to: to), forKey: "twin.edges.\(keyPath)")
    // Today's E2E count (KeyboardTypingSuites: a focus moved by the page's script starts none).
    if keyPath == "borderWidth" { PeekCardEdgesView.lookSpringsStarted += 1 }
  }
}
