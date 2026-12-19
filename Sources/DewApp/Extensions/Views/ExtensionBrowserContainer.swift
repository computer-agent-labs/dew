import AppKit
import DewCore

/// Layer-clipped (Chromium's compositor layers are rounded too), with a choice of rounded corners.
final class ExtensionBrowserContainer: NSView {
  var cornerRadius: CGFloat = 8 { didSet { if cornerRadius != oldValue { needsLayout = true } } }
  var roundsTopCorners = true { didSet { if roundsTopCorners != oldValue { needsLayout = true } } }
  /// The page this container was last given.
  private(set) weak var shown: NSView?

  /// The container each page last went into.
  @MainActor private static let owners = NSMapTable<NSView, ExtensionBrowserContainer>.weakToWeakObjects()
  @MainActor static func owner(of view: NSView) -> ExtensionBrowserContainer? { owners.object(forKey: view) }

  /// Show `handle`'s page here (filling it) and own it.
  func take(_ handle: any BrowserHandle, focus: Bool) {
    PageMirror.removeMirrors(from: layer)
    let view = handle.view
    // Another page the container showed (a side panel's page changing with the page in front) goes, and is no longer
    // this container's.
    subviews.filter { $0 !== view }.forEach {
      release($0)
      $0.removeFromSuperview()
    }
    view.removeFromSuperview()
    view.frame = bounds
    view.autoresizingMask = [.width, .height]
    addSubview(view)
    shown = view
    Self.owners.setObject(self, forKey: view)
    handle.setVisible(true)
    if focus { handle.focusContent() }
  }

  /// Taken down: its views go, and it no longer owns the page it showed.
  func tearDown() {
    subviews.forEach { $0.removeFromSuperview() }
    if let shown { release(shown) }
    shown = nil
  }

  private func release(_ page: NSView) {
    if Self.owner(of: page) === self { Self.owners.removeObject(forKey: page) }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    needsLayout = true
  }

  override func layout() {
    super.layout()
    guard let layer else { return }
    layer.cornerRadius = cornerRadius
    layer.cornerCurve = .continuous
    // Corners are named in the layer's own coordinates: its bottom is max Y when it renders flipped.
    let flipped = layer.contentsAreFlipped()
    let bottom: CACornerMask = flipped ? [.layerMinXMaxYCorner, .layerMaxXMaxYCorner] : [.layerMinXMinYCorner, .layerMaxXMinYCorner]
    let top: CACornerMask = flipped ? [.layerMinXMinYCorner, .layerMaxXMinYCorner] : [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
    layer.maskedCorners = roundsTopCorners ? bottom.union(top) : bottom
  }
}
