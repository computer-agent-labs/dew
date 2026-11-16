import AppKit
import DewCore

/// A new page's backdrop in its card (NewPageBackgroundView.swift's `NewPageBackgroundView` + `NewPageBackdropView`, on
/// Core Animation): today's gradient (`NewPageLook`), 33 samples along its ray so it mixes in sRGB like CSS, linear along
/// its angle or radial in its ellipse, the last colour carrying on past the end. While it shows, the palette takes its
/// colours from it (`showsWallpaper`, `apply(wallpaper:)`); it's looked at again every minute, so one left on screen past
/// midnight moves on to the next day's. An incognito new page is `TwinIncognitoNewPage`'s.
@MainActor
final class TwinNewPage: NSView {
  private let app: AppState
  private let gradient = TwinStillGradientLayer()
  /// What it draws: read when it appears, on a theme change and each minute, never in layout or drawing (port rule 1).
  private var look: NewPageBackdrop.Look
  private var timer: Timer?
  private var observation: TwinObservation?

  init(app: AppState) {
    self.app = app
    look = NewPageLook.look(app.palette)
    super.init(frame: .zero)
    wantsLayer = true
    layer?.masksToBounds = true
    layer?.cornerCurve = .continuous
    gradient.actions = ["bounds": NSNull(), "position": NSNull(), "colors": NSNull(), "locations": NSNull(),
                        "startPoint": NSNull(), "endPoint": NSNull(), "type": NSNull()]
    layer?.addSublayer(gradient)
    setAccessibilityIdentifier("content.newPageBackground")
    E2EViewFramesTwin.tag(self, "content.newPageBackground")
    observation = TwinObservation(read: { [weak self] in
      guard let self else { return }
      _ = self.app.palette.setting
      _ = self.app.palette.systemIsDark
      _ = self.app.palette.customTheme
    }, changed: { [weak self] _ in self?.refresh() })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// Shown (`onAppear`) or gone (`onDisappear`): the palette's wallpaper follows. Gone also when its card leaves the window
  /// or is hidden above it (the side card's new page while a split closes): it only heard its own `isHidden` and
  /// `removeFromSuperview`, so the wallpaper look stayed on and every page after it showed the light Magic look.
  private var shown = false

  private func updateShown() {
    let visible = window != nil && !isHiddenOrHasHiddenAncestor
    guard visible != shown else { return }
    shown = visible
    if visible { appeared() } else { disappeared() }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    updateShown()
  }

  override func viewDidHide() {
    super.viewDidHide()
    updateShown()
  }

  override func viewDidUnhide() {
    super.viewDidUnhide()
    updateShown()
  }

  override var isHidden: Bool {
    didSet { if isHidden != oldValue { updateShown() } }
  }

  override func removeFromSuperview() {
    if shown {
      shown = false
      disappeared()
    }
    super.removeFromSuperview()
  }

  /// What a New Page appearing writes to the palette (`NewPageBackgroundView.onAppear`: its look's wallpaper colours, then
  /// `showsWallpaper`). Also ahead of it, from the page card's update (`TwinPageCard.updatePage`), so the palette changes in
  /// the update flush and not in the root's layout. A colour already fed in changes nothing (`Palette.recompute` compares
  /// its inputs), and `showsWallpaper` is set only when off, so writing again as it appears wakes no reader.
  /// - Returns: whether it turned `showsWallpaper` on.
  @discardableResult
  static func writePalette(_ app: AppState) -> Bool {
    let look = NewPageLook.look(app.palette)
    app.palette.apply(wallpaper: look.wallpaperColors)
    guard !app.palette.showsWallpaper else { return false }
    app.palette.showsWallpaper = true
    return true
  }

  private func appeared() {
    look = NewPageLook.look(app.palette)
    Self.writePalette(app)
    timer?.invalidate()
    timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.refresh() }
    }
    needsLayout = true
  }

  private func disappeared() {
    timer?.invalidate()
    timer = nil
    app.palette.showsWallpaper = false
  }

  private func refresh() {
    guard window != nil, !isHidden else { return }
    let look = NewPageLook.look(app.palette)
    guard look != self.look else { return }
    self.look = look
    app.palette.apply(wallpaper: look.wallpaperColors)
    needsLayout = true
  }

  /// The corner the card's clip has, and the frame, moved with the card (`TwinLayerMotion`).
  func place(_ frame: CGRect, cornerRadius: CGFloat, animation: Animation?) {
    layer?.cornerRadius = cornerRadius
    TwinLayerMotion.set(self, frame: frame, animation: animation)
    TwinLayerMotion.set(gradient, frame: CGRect(origin: .zero, size: frame.size), animation: animation)
    draw(in: frame.size)
  }

  override func layout() {
    super.layout()
    draw(in: bounds.size)
  }

  private func draw(in size: CGSize) {
    guard size.width > 0, size.height > 0 else { return }
    let look = self.look
    let count = 33
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    gradient.colors = (0..<count).map { index -> CGColor in
      let c = look.color(at: Double(index) / Double(count - 1))
      return CGColor(colorSpace: space, components: [CGFloat(c.r), CGFloat(c.g), CGFloat(c.b), CGFloat(c.a)]) ?? CGColor(gray: 0, alpha: 1)
    }
    gradient.locations = (0..<count).map { NSNumber(value: Double($0) / Double(count - 1)) }
    switch look.shape {
    case .linear(let degrees):
      let (ray, length) = NewPageBackdrop.Look.ray(degrees: degrees, in: size)
      let half = CGVector(dx: ray.dx * length / 2, dy: ray.dy * length / 2)
      gradient.type = .axial
      gradient.startPoint = CGPoint(x: (size.width / 2 - half.dx) / size.width, y: (size.height / 2 - half.dy) / size.height)
      gradient.endPoint = CGPoint(x: (size.width / 2 + half.dx) / size.width, y: (size.height / 2 + half.dy) / size.height)
    case let .radial(center, radii):
      // The ellipse's radii as fractions of the view, as the Canvas squashes a circle of radius rx.
      gradient.type = .radial
      gradient.startPoint = center
      gradient.endPoint = CGPoint(x: center.x + radii.width, y: center.y + radii.height)
    }
  }
}
