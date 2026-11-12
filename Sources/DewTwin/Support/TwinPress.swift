import AppKit
import DewCore

/// A button's press bounce (DesignSystem/ButtonStyles.swift's `BouncyButtonStyle`): held down, the view shrinks to
/// `scale` about its centre on an interactive spring; let go (or the pointer dragged off it), it springs back
/// (response 0.2, damping 0.3) past its size and settles.
@MainActor
final class TwinPress {
  let scale: CGFloat
  private(set) var isPressed = false

  init(scale: CGFloat) {
    self.scale = scale
  }

  /// `BouncyButtonStyle.tab`, `.workspace`.
  static var tab: TwinPress { TwinPress(scale: 0.98) }
  static var workspace: TwinPress { TwinPress(scale: 0.9) }

  func down(_ view: NSView) { set(true, view) }
  func up(_ view: NSView) { set(false, view) }

  /// While held: pressed only with the pointer on the view (SwiftUI's `isPressed`).
  func dragged(_ event: NSEvent, in view: NSView) {
    guard isPressed || event.type == .leftMouseDragged else { return }
    set(view.bounds.contains(view.convert(event.locationInWindow, from: nil)), view)
  }

  private func set(_ pressed: Bool, _ view: NSView) {
    guard pressed != isPressed, let layer = view.layer else { return }
    isPressed = pressed
    let s = pressed ? scale : 0.9999
    // About the view's centre, whatever its layer's anchor.
    let dx = view.bounds.width * (0.5 - layer.anchorPoint.x), dy = view.bounds.height * (0.5 - layer.anchorPoint.y)
    var t = CATransform3DMakeTranslation(dx, dy, 0)
    t = CATransform3DScale(t, s, s, 1)
    t = CATransform3DTranslate(t, -dx, -dy, 0)
    let animation = AnimationPolicy.app(pressed ? .interactiveSpring() : .spring(response: 0.2, dampingFraction: 0.3))
    TwinLayerMotion.replace(layer, "transform", to: NSValue(caTransform3D: t), animation: animation)
  }
}
