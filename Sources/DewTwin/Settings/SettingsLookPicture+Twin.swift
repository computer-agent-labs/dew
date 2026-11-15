import AppKit
import DewCore
import QuartzCore

/// Settings › General › Theme's picture of one look, as a still (Modals/Views/SettingsLookPicture.swift's
/// `SettingsLookPicture`, in AppKit and Core Animation).
///
/// Each card's picture is the setup's small live copy of the app (`TwinSetupLookThumbnail`): a whole `TwinPreviewWindow`
/// (title bar, workspaces, applets, title, page) built at full size and scaled down, two of them for System. The page is
/// made again on each opening of Settings, so five cards built six of those every time. Here each window of a picture is
/// drawn once into an image (per look, appearance, width, screen scale, the Custom theme and the Locked section, which
/// changes the example's list) and shown as that image, one layer per window; a change of any of those draws it again.
/// Nothing in the picture moves or follows the pointer (the card's hover is its background, outside the picture), so
/// the still looks the same. Each window's shadow stays live round its image (black 10 %, r3, 1 down, on the window's
/// r6 continuous shape), as the live copy draws it; System's dark window, with its shadow, shows right of the sidebar's
/// middle (35 %), as live.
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
  /// One layer per window of the still, back to front: its shadow and its image.
  private var faces: [(holder: CALayer, shadow: CALayer, image: CALayer)] = []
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

  /// The key for what the card shows now: its appearance, the screen's scale, Custom's theme, the Locked section.
  private var key: SettingsLookPictures.Key {
    SettingsLookPictures.Key(look: look, width: width, dark: ColorMath.isDark(effectiveAppearance),
                             scale: window?.backingScaleFactor ?? 2, custom: look == .custom ? customTheme : nil,
                             lockedSection: LockedSection.isEnabled)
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
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    while faces.count < stills.count {
      let holder = TwinSetupLayers.quiet(TwinStillLayer())
      let shadow = TwinSetupLayers.quiet(TwinStillLayer())
      shadow.shadowColor = NSColor.black.cgColor
      shadow.shadowOpacity = 0.1
      shadow.shadowRadius = 3
      shadow.shadowOffset = CGSize(width: 0, height: 1)
      let image = TwinSetupLayers.quiet(TwinStillLayer())
      image.contentsGravity = .resize
      holder.addSublayer(shadow)
      holder.addSublayer(image)
      layer?.addSublayer(holder)
      faces.append((holder, shadow, image))
    }
    while faces.count > stills.count { faces.removeLast().holder.removeFromSuperlayer() }
    for (face, still) in zip(faces, stills) {
      face.holder.isHidden = false
      face.image.contents = still
      face.image.contentsScale = key.scale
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
    let shape = TwinShapes.continuous(bounds, radius: 6 * width / 130)
    for face in faces {
      face.holder.frame = bounds
      face.shadow.frame = bounds
      face.shadow.shadowPath = shape
      face.image.frame = bounds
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
    /// `SetupPreviewSpec.example` lists New Page in another place with the Locked section on.
    var lockedSection: Bool
  }

  /// Each look's windows (`faces`), drawn without their shadow.
  private static var cache: [Key: [CGImage]] = [:]
  /// Pictures drawn, and their main-thread time (tests, the perf harness).
  static private(set) var draws = 0
  static private(set) var drawMs = 0.0

  static func stills(for key: Key) -> [CGImage]? { cache[key] }

  /// How many pictures are drawn for this appearance (tests).
  static func drawnCount(dark: Bool) -> Int { cache.keys.filter { $0.dark == dark }.count }

  /// The windows `look` shows, back to front, each as the one-window look that draws it: one, or two for System (Light,
  /// then Dark over the sidebar's right half). Today's `SetupLookThumbnail.faces`.
  static func faces(_ look: ColorSchemeSetting) -> [ColorSchemeSetting] {
    look == .system ? [.light, .dark] : [look]
  }

  /// Draws `key`'s windows into the cache, each without its shadow (the card draws that). A window is the setup's live
  /// one-window thumbnail, put in `host` for this turn only (so it has the window's scale and draws in the key's
  /// appearance), laid out, drawn into an image clipped to its r6 shape (its own shadow left out), and taken out before
  /// the turn's transaction commits, so it never reaches the screen. `live`, the card's live copy of a one-window look,
  /// is drawn as it is instead of a new one.
  static func drawStills(_ key: Key, app: AppState, on host: NSView, live: TwinSetupLookThumbnail?) {
    guard cache[key] == nil else { return }
    // The Custom theme changed between the key and this draw: the card's next pass makes the new key and draws that.
    if let custom = key.custom, custom != app.palette.customTheme { return }
    let t0 = CACurrentMediaTime()
    let size = CGSize(width: key.width, height: key.width * 69 / 130)
    let appearance = NSAppearance(named: key.dark ? .darkAqua : .aqua)
    var images: [CGImage] = []
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    for face in faces(key.look) {
      let thumbnail: TwinSetupLookThumbnail
      let made: Bool
      // The live copy only once it has its tile's size: one not laid out yet (0 × 0 before the window's first layout)
      // would cache a blank still till the key changes.
      if let live, live.look == face, key.look != .system, live.superview === host, live.bounds.size == size {
        thumbnail = live
        made = false
      } else {
        thumbnail = TwinSetupLookThumbnail(app: app, look: face, spec: .example,
                                           magicTint: TwinSetupLookThumbnail.defaultMagicTint, width: key.width)
        thumbnail.appearance = appearance
        thumbnail.frame = CGRect(origin: .zero, size: size)
        host.addSubview(thumbnail)
        made = true
      }
      let image = picture(of: thumbnail, size: size, scale: key.scale)
      if made { thumbnail.removeFromSuperview() }
      guard let image else { return }
      images.append(image)
    }
    // A Custom theme being edited makes a new key on each change: keep the latest picture of each card only.
    cache = cache.filter { $0.key.look != key.look || $0.key.dark != key.dark || $0.key.width != key.width || $0.key.scale != key.scale }
    cache[key] = images
    draws += 1
    drawMs += (CACurrentMediaTime() - t0) * 1000
  }

  /// `view` (flipped, `size` points) laid out and drawn into an sRGB image at `scale`, clipped to the window's r6
  /// continuous shape: `render(in:)` draws contents, sublayers, transforms and shadows (the setup's stage copy and
  /// Archived workspaces' rest picture draw the same way), and the clip leaves the window's own shadow out.
  private static func picture(of view: NSView, size: CGSize, scale: CGFloat) -> CGImage? {
    view.layoutSubtreeIfNeeded()
    view.displayIfNeeded()
    let width = Int((size.width * scale).rounded()), height = Int((size.height * scale).rounded())
    guard let layer = view.layer, width > 0, height > 0,
          let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.scaleBy(x: scale, y: scale)
    // The thumbnail is flipped: it draws top-down.
    context.translateBy(x: 0, y: size.height)
    context.scaleBy(x: 1, y: -1)
    context.addPath(TwinShapes.continuous(CGRect(origin: .zero, size: size), radius: 6 * size.width / 130))
    context.clip()
    layer.render(in: context)
    return context.makeImage()
  }

  /// Drops every picture (tests).
  static func reset() { cache.removeAll() }
}
