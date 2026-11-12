import AppKit
import DewCore

/// A page's favicon (TabRowView.swift's `TabFaviconView`, on a layer): the engine's favicon, else the page's favicon URL's,
/// else Google's S2 service for the site (`FaviconLoader.rowImage`); a private page asks no server. An internal page
/// shows the Dew logo in the accent; no icon at all, `app.fill` at 10 %. Clipped to a 3.2 pt continuous corner.
///
/// Not built yet: the faint plate behind a see-through black or white icon (`FaviconPlate`).
@MainActor
final class TwinFavicon: NSView {
  private let app: AppState
  var tab: BrowserTab? { didSet { if tab !== oldValue { observe() } } }
  var size: CGFloat = 15 { didSet { needsLayout = true } }
  var cornerRadius: CGFloat = 3.2 { didSet { needsLayout = true } }
  private let imageLayer = CALayer()
  private var observation: TwinObservation?

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    imageLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "opacity": NSNull()]
    imageLayer.cornerCurve = .continuous
    imageLayer.masksToBounds = true
    imageLayer.contentsGravity = .resizeAspectFill
    layer?.addSublayer(imageLayer)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override var intrinsicContentSize: NSSize { NSSize(width: size, height: size) }

  private func observe() {
    observation?.cancel()
    observation = TwinObservation(read: { [weak self] in _ = self?.image }, changed: { [weak self] _ in self?.needsLayout = true })
    needsLayout = true
  }

  private var image: NSImage? {
    guard let tab else { return nil }
    return FaviconLoader.shared.rowImage(engineImage: tab.liveState.faviconImage, faviconURL: tab.faviconURL, pageURL: tab.url,
                                         isPrivate: tab.isPrivatePage)
  }

  override func layout() {
    super.layout()
    let scale = window?.backingScaleFactor ?? 2
    let box = CGRect(x: (bounds.width - size) / 2, y: (bounds.height - size) / 2, width: size, height: size)
    if let image = image {
      imageLayer.contents = image.layerContents(forContentsScale: scale)
      imageLayer.contentsScale = scale
      imageLayer.frame = box
      imageLayer.cornerRadius = cornerRadius
      imageLayer.opacity = 1
      imageLayer.contentsGravity = .resize
    } else if let tab, BrowserTab.isInternal(tab.url) {
      let logo = DewImage.nsImage(named: DewSymbol.dewLogoFill.rawValue)
      imageLayer.contents = logo.map { tinted($0, app.palette.accent) }
      imageLayer.frame = box.insetBy(dx: 0.5, dy: 0.5)
      imageLayer.cornerRadius = 0
      imageLayer.opacity = 1
      imageLayer.contentsGravity = .resizeAspect
    } else {
      let symbol = TwinSymbols.image("app.fill", pointSize: size, color: .labelColor, appearance: effectiveAppearance, scale: scale)
      imageLayer.contents = symbol?.image
      imageLayer.frame = box
      imageLayer.cornerRadius = 0
      imageLayer.opacity = 0.1
      imageLayer.contentsGravity = .resize
    }
  }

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
      image.draw(in: NSRect(origin: .zero, size: size))
      color.set()
      NSRect(origin: .zero, size: size).fill(using: .sourceAtop)
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.cgImage
  }
}
