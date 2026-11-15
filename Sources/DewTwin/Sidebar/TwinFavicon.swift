import AppKit
import DewCore

/// A page's favicon (TabRowView.swift's `TabFaviconView`, on a layer): the engine's favicon, else the page's favicon URL's,
/// else Google's S2 service for the site (`FaviconLoader.rowIcon`); a private page asks no server. While it's still looked
/// for, `app.fill` at 10 % (`FaviconPlaceholder`); with none (one of Dew's pages, or a site without one), the Dew mark of
/// the picked app icon (`DewMarkImage`, `TwinDewMark`) in the surface's Light or Dark look. Clipped to a 3.2 pt continuous corner. A
/// see-through black or white icon on a surface of its own lightness sits on a faint plate 1.5 pt bigger
/// (`FaviconPlate`: white at 80 % under a dark icon, black at 70 % under a light one).
@MainActor
final class TwinFavicon: NSView {
  private let app: AppState
  var tab: BrowserTab? { didSet { if tab !== oldValue { observe() } } }
  var size: CGFloat = 15 { didSet { if size != oldValue { needsLayout = true } } }
  var cornerRadius: CGFloat = 3.2 { didSet { if cornerRadius != oldValue { needsLayout = true } } }
  private let imageLayer = TwinStillLayer()
  private let plate = TwinStillLayer()
  private var observation: TwinObservation?
  /// `.saturation(x)` on the icon (`TabRowIcon`'s 1.1 shown, 0.2 faded; 1 is none), drawn into its picture by Core Image
  /// once per picture instead of a filter on the layer: a layer filter sent every commit with the row in it through Core
  /// Image, at rest too (a panel opening hitched 7 times with the row filters, once without). A change eases as a
  /// cross-fade between the two pictures, the same colours as the filter's eased value: saturation is a straight mix of
  /// the picture and its grey.
  private(set) var saturation: CGFloat = 1
  private var saturationMotion: Animation?
  /// The last picture saturated, so a layout pass with nothing new runs no Core Image.
  private var saturatedCache: (key: String, source: AnyObject?, saturation: CGFloat, result: CGImage?)?

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    imageLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "opacity": NSNull()]
    imageLayer.cornerCurve = .continuous
    imageLayer.masksToBounds = true
    imageLayer.contentsGravity = .resizeAspectFill
    plate.cornerCurve = .continuous
    plate.isHidden = true
    layer?.addSublayer(plate)
    layer?.addSublayer(imageLayer)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override var intrinsicContentSize: NSSize { NSSize(width: size, height: size) }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true  // the plate is for the surface's lightness
  }

  func setSaturation(_ value: CGFloat, animation: Animation?) {
    guard value != saturation else { return }
    saturation = value
    saturationMotion = animation
    needsLayout = true
  }

  /// What it shows, read in its observation: `layout()` reads only this.
  private struct Shown: Equatable {
    /// The page's icon (the engine's, else the loader's), once there is one.
    var image: NSImage?
    /// A Dew page (`BrowserTab.isInternal`): Dew's logo in the accent.
    var isInternal = false
    var accent = NSColor.clear

    init() {}

    @MainActor init(_ tab: BrowserTab?, _ app: AppState) {
      guard let tab else { return }
      image = FaviconLoader.shared.rowImage(engineImage: tab.liveState.faviconImage, faviconURL: tab.faviconURL, pageURL: tab.url,
                                            isPrivate: tab.isPrivatePage)
      if image == nil {
        isInternal = BrowserTab.isInternal(tab.url)
        if isInternal { accent = app.palette.accent }
      }
    }
  }

  private var shown = Shown()

  private func observe() {
    observation?.cancel()
    observation = nil
    shown = Shown(tab, app)
    // Its observation on the next turn: a reused row hands it its page inside the table's layout (`TwinObserveLater`).
    observeLater.start { [weak self] in
      guard let self else { return }
      self.observation = TwinObservation(value: { [weak self] in self.map { Shown($0.tab, $0.app) } ?? Shown() }, changed: { [weak self] _ in
        guard let self else { return }
        self.shown = Shown(self.tab, self.app)
        self.needsLayout = true
      })
      let now = Shown(self.tab, self.app)
      if now != self.shown {
        self.shown = now
        self.needsLayout = true
      }
    }
    needsLayout = true
  }

  private let observeLater = TwinObserveLater()

  override func layout() {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("favicon.layout", launchTally) }
    super.layout()
    let scale = window?.backingScaleFactor ?? 2
    let box = CGRect(x: (bounds.width - size) / 2, y: (bounds.height - size) / 2, width: size, height: size)
    plate.isHidden = true
    let shown = self.shown
    if let image = shown.image {
      if let color = TwinFaviconInk.of(image)?.plate(onDark: ColorMath.isDark(effectiveAppearance)) {
        plate.isHidden = false
        plate.frame = box.insetBy(dx: -1.5, dy: -1.5)
        plate.cornerRadius = cornerRadius + 1.5
        plate.backgroundColor = color.cgColor
      }
      let contents: Any?
      if saturation == 1 {
        contents = image.layerContents(forContentsScale: scale)
      } else {
        contents = saturated(image, key: "image", scale: scale)
      }
      setContents(contents)
      imageLayer.contentsScale = scale
      imageLayer.frame = box
      imageLayer.cornerRadius = cornerRadius
      imageLayer.opacity = 1
      imageLayer.contentsGravity = .resize
    } else if shown.isInternal {
      let logo = DewImage.nsImage(named: DewSymbol.dewLogoFill.rawValue)
      let accent = shown.accent
      var contents: CGImage?
      if let logo {
        if saturation == 1 {
          contents = tinted(logo, accent)
        } else {
          let key = "logo \(accent) \(effectiveAppearance.name.rawValue)"
          contents = saturated(nil, key: key, scale: scale, make: { self.tinted(logo, accent) })
        }
      }
      setContents(contents)
      imageLayer.frame = box.insetBy(dx: 0.5, dy: 0.5)
      imageLayer.cornerRadius = 0
      imageLayer.opacity = 1
      imageLayer.contentsGravity = .resizeAspect
    } else {
      let symbol = TwinSymbols.image("app.fill", pointSize: size, color: .labelColor, appearance: effectiveAppearance, scale: scale)
      // Grey: no saturation to change.
      setContents(symbol?.image)
      imageLayer.frame = box
      imageLayer.cornerRadius = 0
      imageLayer.opacity = 0.1
      imageLayer.contentsGravity = .resize
    }
  }

  /// The picture in, eased as a cross-fade when the saturation just changed on an animation.
  private func setContents(_ contents: Any?) {
    let motion = saturationMotion
    saturationMotion = nil
    guard let motion, imageLayer.contents != nil, let contents else {
      imageLayer.contents = contents
      return
    }
    TwinLayerMotion.replace(imageLayer, "contents", to: contents, animation: motion)
  }

  /// `source` (or `make()`'s picture) at `saturation`, as CIColorControls draws it: from the cache when it's the same
  /// picture and saturation.
  private func saturated(_ source: NSImage?, key: String, scale: CGFloat, make: (() -> CGImage?)? = nil) -> CGImage? {
    if let cache = saturatedCache, cache.key == key, cache.source === source, cache.saturation == saturation { return cache.result }
    var picture: CGImage?
    if let source {
      var rect = CGRect(x: 0, y: 0, width: size * scale, height: size * scale)
      picture = source.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    } else {
      picture = make?()
    }
    let pixels = max(1, Int((size * scale).rounded()))
    let result = picture.flatMap { Self.saturate($0, by: saturation, pixels: pixels) }
    saturatedCache = (key, source, saturation, result)
    return result
  }

  /// CIColorControls' saturation, on the CPU (no Core Image at launch: its setup was most of the first layout's card
  /// shadow): each pixel mixed with its grey (Rec. 709 luma) in linear light, by `amount`, clamped, back to sRGB.
  private static func saturate(_ picture: CGImage, by amount: CGFloat, pixels side: Int) -> CGImage? {
    // At the icon's own pixels: an engine favicon can be 256 pixels for a 30-pixel slot.
    let width = min(picture.width, side), height = min(picture.height, side)
    guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    return pixels.withUnsafeMutableBytes { bytes -> CGImage? in
      guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
      context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
      let s = Float(amount)
      let p = bytes.bindMemory(to: UInt8.self)
      for i in stride(from: 0, to: width * height * 4, by: 4) {
        let a = Float(p[i + 3]) / 255
        guard a > 0 else { continue }
        let r = linear(min(1, Float(p[i]) / 255 / a)), g = linear(min(1, Float(p[i + 1]) / 255 / a))
        let b = linear(min(1, Float(p[i + 2]) / 255 / a))
        let luma = 0.2125 * r + 0.7154 * g + 0.0721 * b
        p[i] = UInt8((encoded(max(0, min(1, luma + s * (r - luma)))) * a * 255).rounded())
        p[i + 1] = UInt8((encoded(max(0, min(1, luma + s * (g - luma)))) * a * 255).rounded())
        p[i + 2] = UInt8((encoded(max(0, min(1, luma + s * (b - luma)))) * a * 255).rounded())
      }
      return context.makeImage()
    }
  }

  private static func linear(_ v: Float) -> Float { v > 0.04045 ? powf((v + 0.055) / 1.055, 2.4) : v / 12.92 }
  private static func encoded(_ v: Float) -> Float { v > 0.0031308 ? 1.055 * powf(v, 1 / 2.4) - 0.055 : v * 12.92 }

  private func tinted(_ image: NSImage, _ color: NSColor) -> CGImage? {
    let size = NSSize(width: self.size, height: self.size)
    let scale = window?.backingScaleFactor ?? 2
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    rep.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    effectiveAppearance.performAsCurrentDrawingAppearance {
      TwinTint.draw(image, in: NSRect(origin: .zero, size: size), color: color)
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.cgImage
  }
}

/// `FaviconLoader.RowIcon` and `rowIcon` (the Dew mark's API, which the AppKit app's rows call), over this era's
/// `rowImage`, which is all its FaviconLoader has: an icon, or none (nothing marks one still looked for).
extension FaviconLoader {
  enum RowIcon: Equatable { case image(NSImage), loading, none }

  func rowIcon(engineImage: NSImage?, faviconURL: URL?, pageURL: URL?, isPrivate: Bool) -> RowIcon {
    if let image = rowImage(engineImage: engineImage, faviconURL: faviconURL, pageURL: pageURL, isPrivate: isPrivate) { return .image(image) }
    return RowIcon.none
  }
}
