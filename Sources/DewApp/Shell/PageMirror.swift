import AppKit

/// A Chromium page's picture shown a second time, where the page was: a layer host of its own on the page's compositor
/// context (`CALayerHost`, which Chromium shows the page through in its view, with the context's id), under copies of
/// the layers between the page's view and it (their frames, flips and transforms as they were). Nothing is read back,
/// copied or drawn again: making it is a few layers, and the render server draws what Chromium draws (so it shows the
/// page as it is, wherever the page has gone). Nil for a view with no such host (another engine's, the mock's).
/// A card a page leaves as it slides away shows it so: an extension's popup leaving the right panel
/// (`ExtensionsSystem.movePopup`), and the side page sent to the main pane as the split closes
/// (`BrowserContainerView.mirrorsLeavingPage`).
@MainActor final class PageMirror {
  let layer: CALayer
  /// Its layer's name: a page's box takes out any layer so named when it shows a page again (`removeMirrors`).
  static let layerName = "dew.pageMirror"

  init?(of view: NSView) {
    guard let root = view.layer, let hostClass = NSClassFromString("CALayerHost") as? CALayer.Type,
          let path = Self.path(to: hostClass, from: root), let host = path.last,
          let context = host.value(forKey: "contextId") as? NSNumber, context.uint32Value != 0 else { return nil }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    var top: CALayer?
    var parent: CALayer?
    for original in path {
      let copy = original === host ? hostClass.init() : CALayer()
      if original === host { copy.setValue(context, forKey: "contextId") }
      copy.anchorPoint = original.anchorPoint
      copy.bounds = original.bounds
      copy.position = original === root ? CGPoint(x: original.bounds.width * original.anchorPoint.x,
                                                  y: original.bounds.height * original.anchorPoint.y) : original.position
      copy.isGeometryFlipped = original.isGeometryFlipped
      copy.transform = original.transform
      copy.sublayerTransform = original.sublayerTransform
      copy.masksToBounds = original === root || original.masksToBounds
      copy.contentsScale = original.contentsScale
      if let parent { parent.addSublayer(copy) } else { top = copy }
      parent = copy
    }
    guard let top else { return nil }
    top.name = Self.layerName
    layer = top
  }

  /// Shows the mirror under the page where the page is now (its box or pane), so it's there the moment the page moves
  /// elsewhere, before the card it left draws again.
  func showUnderPage(_ view: NSView) {
    guard let place = view.superview?.layer else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    place.insertSublayer(layer, at: 0)
    CATransaction.commit()
  }

  /// Takes out the mirrors shown in `layer` (a box showing a page again).
  static func removeMirrors(from layer: CALayer?) {
    layer?.sublayers?.filter { $0.name == layerName }.forEach { $0.removeFromSuperlayer() }
  }

  private static func path(to hostClass: AnyClass, from layer: CALayer) -> [CALayer]? {
    if layer.isKind(of: hostClass) { return [layer] }
    for sub in layer.sublayers ?? [] where !sub.isHidden {
      if let path = path(to: hostClass, from: sub) { return [layer] + path }
    }
    return nil
  }
}
