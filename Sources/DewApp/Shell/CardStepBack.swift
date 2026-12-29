import AppKit
import DewCore

/// With two pages open, the card a dragged page would take steps back while the page is over it: a little smaller and
/// fainter, its shadow and its row in the top bar with it, over the empty place it leaves. Nothing covers it, and only
/// layers move: no page is laid out until the drop. Reduce Motion: fainter only.
@MainActor
final class CardStepBack {
  static let scale: CGFloat = 0.96
  static let opacity: CGFloat = 0.5
  static let spring = Animation.spring(response: 0.3, dampingFraction: 0.86)

  /// The place under the card, in the shell under its views.
  let place = SidePlace()
  private(set) var isBack = false
  private var moved: [NSView] = []

  /// The card a dragged page would take now, with the split screen open.
  static func card(_ app: AppState) -> PageSlide.Place? {
    guard case .splitScreen(let toSide)? = app.sidebar.tabDrag?.hoveredTarget, app.rightPanel.showing, !app.rightPanel.showHover else { return nil }
    return toSide ? .side : .main
  }

  /// Steps `views` back about the middle of `card` (in `shell`'s coordinates), or lets them come back.
  func set(_ back: Bool, card: CGRect, views: [NSView], in shell: NSView, cornerRadius: CGFloat, animated: Bool = true) {
    guard back != isBack else { return }
    isBack = back
    if back { moved = views }
    let motion = animated ? AnimationPolicy.app(Self.spring) : nil
    let scale = back && !Motion.reduceMotion ? Self.scale : 1
    for view in moved {
      guard let layer = view.layer else { continue }
      let middle = view.convertToLayer(view.convert(CGPoint(x: card.midX, y: card.midY), from: shell))
      let dx = middle.x - view.bounds.width * layer.anchorPoint.x, dy = middle.y - view.bounds.height * layer.anchorPoint.y
      var t = CATransform3DMakeTranslation(dx, dy, 0)
      t = CATransform3DScale(t, scale, scale, 1)
      t = CATransform3DTranslate(t, -dx, -dy, 0)
      LayerMotion.replace(layer, "transform", to: NSValue(caTransform3D: t), animation: motion)
      LayerMotion.set(layer, "opacity", to: back ? Self.opacity : 1, animation: motion)
    }
    place.show(back ? card : nil, cornerRadius: cornerRadius, taken: !animated)
  }
}
