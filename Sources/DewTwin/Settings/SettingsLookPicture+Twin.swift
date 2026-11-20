import AppKit
import DewCore
import QuartzCore

/// Settings › General › Theme's picture of one look, as a still (Modals/Views/SettingsLookPicture.swift's
/// `SettingsLookPicture`, in AppKit and Core Animation).
///
/// Each card's picture is the setup's small live copy of the app (`TwinSetupLookThumbnail`): a whole `TwinPreviewWindow`
/// (title bar, workspaces, applets, title, page) built at full size and scaled down, two of them for System. The page is
/// made again on each opening of Settings, so five cards built six of those every time. Here the app in each window of a
/// picture (`TwinPreviewWindow`, cut to the picture's rect) is drawn once into an image at the picture's pixel scale
/// (per look, appearance, width, screen scale and the Custom theme) and shown as that image, one layer per window; a
/// change of any of those draws it again. The Locked section isn't in the key: it only moves New Page in the example's
/// list, which the picture leaves out (`items = []`). Each window's frame (its fill: white 96.5 % / 15 % or the Custom
/// theme's gradient and grain, the look's tint over it), its r6 continuous corners, its 1 pt edge and its shadow (black
/// 10 %, r3, 1 down) stay live round the image, as `TwinSetupThumbWindow` draws them; System's dark window, with its
/// shadow, shows right of the sidebar's middle (35 %), as live. Nothing in the picture moves or follows the pointer (the
/// card's hover is its background, outside the picture), so the still looks the same.
///
/// A picture not drawn yet shows the live copy for that pass and is drawn just after (the next turn of the run loop,
/// today's `.task(id:)`), so the first opening looks as today. `DEW_SETTINGS_LIVE_PREVIEWS=1` keeps the live copy always
/// (today's path). Not an accessibility element, either way (the card is the button; today's `.accessibilityHidden`).
@MainActor
final class TwinSettingsLookPicture: NSView {
  private let app: AppState
  let look: ColorSchemeSetting
  let width: CGFloat
  /// The live copy, while it shows (no still for the key yet, or the switch on).
  private var live: TwinSetupLookThumbnail?
  /// One window of the still, back to front: its shadow, its frame (fill, grain, tint) with the app's image, cut to its
  /// corners, and its edge.
  private struct FaceLayers {
    let holder: CALayer
    let shadow: CALayer
    let clip: CALayer
    let base: CALayer
    let gradient: CAGradientLayer
    let grain: CALayer
    let tint: CALayer
    let image: CALayer
    let edge: CAShapeLayer
  }
  private var faces: [FaceLayers] = []
  private let splitMask = TwinSetupLayers.quiet(TwinStillLayer())
  /// The key the stills show, nil while the live copy does.
  private var shownKey: SettingsLookPictures.Key?
  /// The key a draw is due for (the next turn), and the draw.
  private var drawDue: (key: SettingsLookPictures.Key, work: DispatchWorkItem)?
  /// The Custom theme as `observation` last read it (Custom's card only; the key and the draw read this, never the palette).
  private var customTheme: CustomTheme
  private var observation: TwinObservation?

  init(app: AppState, look: ColorSchemeSetting, width: CGFloat) {
    self.app = app
    self.look = look
    self.width = width
    customTheme = app.palette.customTheme
    super.init(frame: .zero)
    wantsLayer = true
    splitMask.backgroundColor = NSColor.black.cgColor
    setAccessibilityElement(false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func accessibilityChildren() -> [Any]? { [] }
  override var intrinsicContentSize: NSSize { NSSize(width: width, height: width * 69 / 130) }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard window != nil else {
      observation?.cancel()
      observation = nil
      cancelDraw()
      return
    }
    // Custom's theme (its colours, gradient, grain, appearance), value-compared: a new one is a new key.
    if look == .custom, observation == nil {
      observation = TwinObservation(value: { [weak app] in app?.palette.customTheme ?? .default },
                                    changed: { [weak self, weak app] _ in
                                      guard let self, let app else { return }
                                      self.customTheme = app.palette.customTheme
                                      self.refresh()
                                    })
    }
    customTheme = app.palette.customTheme
    refresh()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    refresh()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    refresh()
  }

  override func layout() {
    super.layout()
    live?.frame = bounds
    placeFaces()
  }

  /// The key for what the card shows now: its appearance, the screen's scale, Custom's theme.
  private var key: SettingsLookPictures.Key {
    SettingsLookPictures.Key(look: look, width: width, dark: ColorMath.isDark(effectiveAppearance),
                             scale: window?.backingScaleFactor ?? 2, custom: look == .custom ? customTheme : nil)
  }

  /// Today's `body`: the live copy with the switch on; else the key's stills when drawn, or the live copy and a draw.
  private func refresh() {
    guard window != nil else { return }
    if SettingsLookPictures.live {
      cancelDraw()
      showLive()
      return
    }
    let key = self.key
    if let stills = SettingsLookPictures.stills(for: key) {
      cancelDraw()
      showStills(stills, key: key)
      return
    }
    showLive()
    // `.task(id: key)`: a new key drops the draw due for the old one.
    if drawDue?.key == key { return }
    cancelDraw()
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.drawDue = nil
      guard self.window != nil, self.key == key else { return }
      SettingsLookPictures.drawStills(key, app: self.app, on: self, live: self.live)
      self.refresh()
    }
    drawDue = (key, work)
    DispatchQueue.main.async(execute: work)
  }

  private func cancelDraw() {
    drawDue?.work.cancel()
    drawDue = nil
  }

  private func showLive() {
    shownKey = nil
    for face in faces { face.holder.isHidden = true }
    if live == nil {
      let thumbnail = TwinSetupLookThumbnail(app: app, look: look, spec: .example,
                                             magicTint: TwinSetupLookThumbnail.defaultMagicTint, width: width)
      thumbnail.frame = bounds
      addSubview(thumbnail)
      live = thumbnail
    }
  }

  private func showStills(_ stills: [CGImage], key: SettingsLookPictures.Key) {
    // The live copy goes (its windows' layers and observations with it).
    live?.removeFromSuperview()
    live = nil
    guard shownKey != key || faces.count != stills.count else {
      for face in faces { face.holder.isHidden = false }
      return
    }
    shownKey = key
    let windows = SettingsLookPictures.faces(key)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    while faces.count < stills.count {
      let face = FaceLayers(holder: TwinSetupLayers.quiet(TwinStillLayer()), shadow: TwinSetupLayers.quiet(TwinStillLayer()),
                            clip: TwinSetupLayers.quiet(TwinStillLayer()), base: TwinSetupLayers.quiet(TwinStillLayer()),
                            gradient: TwinSetupLayers.quiet(TwinStillGradientLayer()), grain: TwinSetupLayers.quiet(TwinStillLayer()),
                            tint: TwinSetupLayers.quiet(TwinStillLayer()), image: TwinSetupLayers.quiet(TwinStillLayer()),
                            edge: TwinSetupLayers.quiet(TwinStillShapeLayer()))
      face.shadow.shadowColor = NSColor.black.cgColor
      face.shadow.shadowOpacity = 0.1
      face.shadow.shadowRadius = 3
      face.clip.masksToBounds = true
      face.clip.cornerCurve = .continuous
      face.gradient.startPoint = CGPoint(x: 0, y: 0)
      face.gradient.endPoint = CGPoint(x: 1, y: 1)
      face.image.contentsGravity = .resize
      face.edge.fillColor = nil
      face.edge.lineWidth = 1
      for part in [face.base, face.gradient, face.grain, face.tint, face.image] { face.clip.addSublayer(part) }
      for part in [face.shadow, face.clip, face.edge] { face.holder.addSublayer(part) }
      layer?.addSublayer(face.holder)
      // 1 pt down on screen, now it's in the view's tree.
      face.shadow.shadowOffset = TwinShadow.offset(down: 1, for: face.shadow)
      faces.append(face)
    }
    while faces.count > stills.count { faces.removeLast().holder.removeFromSuperlayer() }
    let size = SettingsLookPictures.pictureSize(width: width)
    for (index, face) in faces.enumerated() {
      let shown = windows.indices.contains(index) ? windows[index] : SettingsLookPictures.Face(dark: key.dark)
      face.holder.isHidden = false
      face.image.contents = stills[index]
      face.image.contentsScale = key.scale
      // The frame, live (`TwinSetupThumbWindow.show`): white 96.5 % / 15 %, or the Custom theme's gradient and grain.
      if let theme = shown.custom {
        face.base.isHidden = true
        face.gradient.isHidden = false
        let colors = (theme.frameGradient(dark: shown.dark) ?? [theme.frameColor(dark: shown.dark)]).map { NSColor.theme($0).cgColor }
        face.gradient.colors = colors.count > 1 ? colors : colors + colors
        face.grain.isHidden = theme.grain <= 0
        face.grain.contents = theme.grain > 0 ? SettingsLookPictures.tiledGrain(size: size, scale: key.scale) : nil
        face.grain.contentsScale = key.scale
        face.grain.opacity = Float(theme.grainOpacity)
      } else {
        face.base.isHidden = false
        face.gradient.isHidden = true
        face.grain.isHidden = true
        face.grain.contents = nil
        face.base.backgroundColor = NSColor(white: shown.dark ? 0.15 : 0.965, alpha: 1).cgColor
      }
      face.tint.isHidden = shown.tint == nil
      if let tint = shown.tint {
        face.tint.backgroundColor = tint.cgColor(in: NSAppearance(named: shown.dark ? .darkAqua : .aqua) ?? effectiveAppearance)
      }
      face.edge.strokeColor = (shown.dark ? NSColor.white.withAlphaComponent(0.14) : NSColor.black.withAlphaComponent(0.1)).cgColor
    }
    // System: the dark window (and its shadow) right of the sidebar's middle, over the light one.
    for (index, face) in faces.enumerated() { face.holder.mask = (look == .system && index == 1) ? splitMask : nil }
    CATransaction.commit()
    placeFaces()
  }

  private func placeFaces() {
    guard !faces.isEmpty else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    let radius = 6 * width / 130
    let shape = TwinShapes.continuous(bounds, radius: radius)
    let edge = TwinSetupLayers.border(bounds, radius: radius, lineWidth: 1)
    for face in faces {
      face.holder.frame = bounds
      face.shadow.frame = bounds
      face.shadow.shadowPath = shape
      face.clip.frame = bounds
      face.clip.cornerRadius = radius
      for part in [face.base, face.gradient, face.grain, face.tint, face.image] { part.frame = face.clip.bounds }
      face.edge.frame = bounds
      face.edge.path = edge
    }
    splitMask.frame = CGRect(x: bounds.width * 0.35, y: 0, width: bounds.width * 0.65, height: bounds.height)
    CATransaction.commit()
  }
}

/// The drawn pictures of Settings' theme cards (`TwinSettingsLookPicture`; today's `SettingsLookPictures`, the same
/// switch, key and counters the E2E reads).
@MainActor enum SettingsLookPictures {
  /// `DEW_SETTINGS_LIVE_PREVIEWS=1`: the live copy, as before. Tests flip `liveForTests` to compare both in one run.
  static let liveFromEnvironment = ProcessInfo.processInfo.environment["DEW_SETTINGS_LIVE_PREVIEWS"] == "1"
  static var liveForTests = false
  static var live: Bool { liveFromEnvironment || liveForTests }

  struct Key: Hashable {
    var look: ColorSchemeSetting
    var width: CGFloat
    var dark: Bool
    var scale: CGFloat
    /// Custom's theme (its colours, gradient, grain, appearance); nil for the other looks.
    var custom: CustomTheme?
  }

  /// One window of a picture: its appearance, Magic's tint, Custom's theme (its frame). Today's `SetupLookThumbnail.Face`.
  struct Face: Hashable {
    var dark: Bool
    var tint: NSColor?
    var custom: CustomTheme?
  }

  /// Each look's windows' app (`faces`, `TwinPreviewWindow`); their frame, edge and shadow are drawn live.
  private static var cache: [Key: [CGImage]] = [:]
  /// Pictures drawn, and their main-thread time (tests, the perf harness).
  static private(set) var draws = 0
  static private(set) var drawMs = 0.0

  static func stills(for key: Key) -> [CGImage]? { cache[key] }

  /// How many pictures are drawn for this appearance (tests).
  static func drawnCount(dark: Bool) -> Int { cache.keys.filter { $0.dark == dark }.count }

  /// A picture `width` wide (the setup's tiles: 130 × 69).
  static func pictureSize(width: CGFloat) -> CGSize { CGSize(width: width, height: width * 69 / 130) }

  /// The app's scale in a picture `width` wide (`TwinSetupThumbWindow`'s; today's `SetupLookThumbnail.appScale`).
  static func appScale(width: CGFloat) -> CGFloat { 0.29 * width / 130 }

  /// The windows `key`'s look shows, back to front: one, or two for System (Light, then Dark over the sidebar's right
  /// half), as `TwinSetupLookThumbnail.layout` shows them. Today's `SetupLookThumbnail.faces`.
  static func faces(_ key: Key) -> [Face] {
    switch key.look {
    case .magic:
      return [Face(dark: key.dark, tint: TwinSetupLookThumbnail.defaultMagicTint.opacity(key.dark ? 0.3 : 0.26))]
    case .custom:
      // The Custom theme's own frame (its gradient and grain) round the little app, in its appearance.
      let theme = key.custom ?? .default
      return [Face(dark: theme.appearance == .auto ? key.dark : theme.appearance == .dark, custom: theme)]
    case .light: return [Face(dark: false)]
    case .dark: return [Face(dark: true)]
    case .system: return [Face(dark: false), Face(dark: true)]
    }
  }

  /// The example the app in `face` shows: `TwinSetupThumbWindow.show`'s spec (the look's tint on the frame; no
  /// highlights, overlay, toast, rows or veil).
  static func appSpec(_ face: Face) -> SetupPreviewSpec {
    var spec = SetupPreviewSpec.example
    spec.frameTint = face.tint.map { SetupPreviewColor($0) }
    spec.highlights = []
    spec.overlay = nil
    spec.toast = nil
    spec.items = []
    spec.pageVeil = 0
    return spec
  }

  /// Draws `key`'s windows' app into the cache (the card draws their frame, edge and shadow). Each is the setup's
  /// `TwinPreviewWindow` at full size at the picture's scale (`appScale`), put in `host` for this turn only (so it has
  /// the window's scale and draws in the face's appearance), laid out, drawn at the picture's pixel scale into an image
  /// the picture's size (cut to its rect, as today's `.clipped()`), and taken out before the turn's transaction commits,
  /// so it never reaches the screen. Its words and icons are its own, drawn at their small size as the live copy draws
  /// them (`TwinPreviewWindow`'s ink scale), not drawn large and shrunk. `live`, the card's live copy of a one-window
  /// look, lends its app as it is instead of a new one, once it has the tile's size.
  static func drawStills(_ key: Key, app: AppState, on host: NSView, live: TwinSetupLookThumbnail?) {
    guard cache[key] == nil else { return }
    // The Custom theme changed between the key and this draw: the card's next pass makes the new key and draws that.
    if let custom = key.custom, custom != app.palette.customTheme { return }
    let t0 = CACurrentMediaTime()
    let size = pictureSize(width: key.width)
    let scale = appScale(width: key.width)
    var images: [CGImage] = []
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    let shownFaces = faces(key)
    // The live copy only once it has its tile's size: one not laid out yet (0 × 0 before the window's first layout)
    // would cache a blank still till the key changes. System's lends both its windows (light,
    // then dark), as they come in its tree: a fresh one drew blank there (29.7 % of the System still off its live
    // copy, the two frames without their app).
    var lent: [TwinPreviewWindow] = []
    if let live, live.look == key.look, live.superview === host, live.bounds.size == size {
      lent = appViews(in: live)
      if lent.count != shownFaces.count || lent.contains(where: { $0.bounds.width <= 0 }) { lent = [] }
    }
    for (index, face) in shownFaces.enumerated() {
      let preview: TwinPreviewWindow
      let made: Bool
      if !lent.isEmpty {
        preview = lent[index]
        made = false
      } else {
        preview = TwinPreviewWindow(app: app, spec: appSpec(face))
        preview.appearance = NSAppearance(named: face.dark ? .darkAqua : .aqua)
        preview.scale = scale
        let window = SetupPreviewSpec.windowSize
        preview.frame = CGRect(x: 0, y: 0, width: window.width * scale, height: window.height * scale)
        host.addSubview(preview)
        made = true
      }
      let image = picture(of: preview, size: size, scale: key.scale)
      if made { preview.removeFromSuperview() }
      guard let image else { return }
      images.append(image)
    }
    // A Custom theme being edited makes a new key on each change: keep the latest picture of each card only.
    cache = cache.filter { $0.key.look != key.look || $0.key.dark != key.dark || $0.key.width != key.width || $0.key.scale != key.scale }
    cache[key] = images
    draws += 1
    drawMs += (CACurrentMediaTime() - t0) * 1000
  }

  /// The apps in a live copy (each window's `TwinPreviewWindow`), back to front.
  private static func appViews(in view: NSView) -> [TwinPreviewWindow] {
    var found: [TwinPreviewWindow] = []
    for child in view.subviews {
      if let app = child as? TwinPreviewWindow { found.append(app) } else { found += appViews(in: child) }
    }
    return found
  }

  /// Draws every layer under `layer` that waits for its display (a canvas made this turn draws only at the commit, and
  /// `render(in:)` takes what a layer holds now).
  private static func displayTree(_ layer: CALayer) {
    layer.displayIfNeeded()
    for sublayer in layer.sublayers ?? [] { displayTree(sublayer) }
  }

  /// `view` (flipped) laid out and drawn from its top left into an sRGB image `size` points at `scale`, so it is cut to
  /// that rect: `render(in:)` draws contents, sublayers, transforms and shadows (the setup's stage copy and Archived
  /// workspaces' rest picture draw the same way). Where the app draws nothing the image is clear, so the live frame
  /// shows through as it does round the live app.
  private static func picture(of view: NSView, size: CGSize, scale: CGFloat) -> CGImage? {
    view.layoutSubtreeIfNeeded()
    view.displayIfNeeded()
    if let layer = view.layer { displayTree(layer) }
    let width = Int((size.width * scale).rounded()), height = Int((size.height * scale).rounded())
    guard let layer = view.layer, width > 0, height > 0,
          let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.scaleBy(x: scale, y: scale)
    // The app is flipped: it draws top-down.
    context.translateBy(x: 0, y: size.height)
    context.scaleBy(x: 1, y: -1)
    layer.render(in: context)
    return context.makeImage()
  }

  /// The Custom theme's grain over `size` at `scale` (`TwinSetupThumbWindow`'s, whose copy is private): the tile repeated,
  /// one tile pixel to one screen pixel at 2× (today's `Image(decorative: tile, scale: 2)` tiled), nearest-neighbour so
  /// the specks stay crisp.
  static func tiledGrain(size: CGSize, scale: CGFloat) -> CGImage? {
    guard let tile = TwinThemeGrain.tile, size.width > 0, size.height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: Int(ceil(size.width * scale)), height: Int(ceil(size.height * scale)),
                                  bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.interpolationQuality = .none
    let side = CGFloat(tile.width) / 2 * scale
    context.draw(tile, in: CGRect(x: 0, y: 0, width: side, height: side), byTiling: true)
    return context.makeImage()
  }

  /// Drops every picture (tests).
  static func reset() { cache.removeAll() }
}
