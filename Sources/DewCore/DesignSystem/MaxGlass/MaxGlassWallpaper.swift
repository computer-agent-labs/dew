#if DEW_MAX_GLASS
import AppKit
import CoreImage
import ImageIO
import QuartzCore
import SwiftUI

/// The twin's wallpaper glass (review fork, `--dew-glass-backdrop=wallpaper`, the default): the main window is opaque,
/// and under everything in it lies the desktop picture, blurred and coloured once the way our glass colours what's
/// behind it, fixed to the screen. The frame's glass (and the sign-in card's and the incognito new page's: glass that
/// sits right on the desktop) is clear, so this picture shows through it under the theme's fill; glass over Dew's own
/// content stays a live backdrop inside the window. WindowServer then composites an opaque window: no backdrop is
/// redone when the page moves (measured: 9.31 W → 5.79 W on a moving page, as an opaque solid frame).
///
/// What it can't show: windows behind Dew, and a moving wallpaper past its first frame. A picture it can't read (a
/// video wallpaper, a folder macOS keeps from it) leaves the window see-through with live glass (`MaxGlass.arm` says
/// `backdrop=live(fallback)`).
@MainActor
public enum MaxGlassWallpaper {
  /// Pixels per point of the rendered picture: it's blurred by ~14 pt, so a half-resolution picture loses nothing.
  static let resolution: CGFloat = 0.5

  /// The desktop picture for `screen`, blurred and coloured for light or dark glass; nil if it can't be read.
  static func picture(for screen: NSScreen, dark: Bool) -> CGImage? {
    let source = MaxGlassDesktop.source(for: screen)
    let url: URL? = if case let .file(file) = source { file } else { nil }
    let modified = url.flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
    let key = Key(screen: screen.displayID, source: "\(source)", modified: modified, size: screen.frame.size, dark: dark)
    if let hit = cache[key] { return hit }
    NSLog("MaxGlass: desktop of screen \(key.screen): \(source)")
    let raw: CGImage
    switch source {
    case let .file(file):
      guard let image = CGImageSourceCreateWithURL(file as CFURL, nil)
        .flatMap({ CGImageSourceCreateImageAtIndex($0, CGImageSourceGetPrimaryImageIndex($0), nil) }) else {
        NSLog("MaxGlass: desktop picture unreadable for screen \(key.screen): \(file.path)")
        return nil
      }
      raw = image
    case let .colour(r, g, b):
      guard let image = flat(CGColor(srgbRed: r, green: g, blue: b, alpha: 1)) else { return nil }
      raw = image
    case let .unreadable(why):
      NSLog("MaxGlass: desktop of screen \(key.screen) can't be read (\(why)); live glass instead")
      return nil
    }
    let options = NSWorkspace.shared.desktopImageOptions(for: screen) ?? [:]
    let space = screen.colorSpace?.cgColorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
    guard let laid = layOut(raw, on: screen.frame.size, options: options, space: space),
          let picture = glaze(laid, dark: dark, space: space) else { return nil }
    if cache.count > 8 { cache.removeAll() }
    cache[key] = picture
    return picture
  }

  /// Whether the main screen's picture can be read (decided once, for the window's opacity).
  public static let isReadable: Bool = NSScreen.main.map { picture(for: $0, dark: false) != nil } ?? false

  private struct Key: Hashable {
    let screen: UInt32
    let source: String
    let modified: Date?
    let size: CGSize
    let dark: Bool
  }

  private static var cache: [Key: CGImage] = [:]
  /// A one-pixel picture of a solid-colour desktop.
  private static func flat(_ colour: CGColor) -> CGImage? {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.setFillColor(colour)
    ctx.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
    return ctx.makeImage()
  }

  /// The colour cubes, per appearance (`MaxGlassColour`'s fit sampled 17 steps a channel).
  private static let cubes: [Bool: Data] = [false: MaxGlassColour.cube(size: 17, dark: false),
                                            true: MaxGlassColour.cube(size: 17, dark: true)]

  /// The picture as the desktop shows it on a screen of `size` points (fill, fit, stretch or centre), at `resolution`.
  private static func layOut(_ image: CGImage, on size: CGSize, options: [NSWorkspace.DesktopImageOptionKey: Any],
                             space: CGColorSpace) -> CGImage? {
    let width = Int(size.width * resolution), height = Int(size.height * resolution)
    guard width > 0, height > 0,
          let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    let canvas = CGRect(x: 0, y: 0, width: width, height: height)
    let fill = (options[.fillColor] as? NSColor)?.cgColor.converted(to: space, intent: .defaultIntent, options: nil)
      ?? CGColor(gray: 0, alpha: 1)
    ctx.setFillColor(fill)
    ctx.fill(canvas)
    ctx.interpolationQuality = .high
    let imageSize = CGSize(width: image.width, height: image.height)
    let scaling = (options[.imageScaling] as? NSNumber).flatMap { NSImageScaling(rawValue: $0.uintValue) } ?? .scaleProportionallyUpOrDown
    let clips = (options[.allowClipping] as? NSNumber)?.boolValue ?? true
    var rect: CGRect
    switch scaling {
    case .scaleAxesIndependently:
      rect = canvas
    case .scaleNone:
      // Centred at its own size: its pixels are the screen's (backing scale), drawn at `resolution` pixels per point.
      let s = resolution / (NSScreen.main?.backingScaleFactor ?? 2)
      rect = CGRect(x: 0, y: 0, width: imageSize.width * s, height: imageSize.height * s)
    default:
      let sx = canvas.width / imageSize.width, sy = canvas.height / imageSize.height
      let s = clips ? max(sx, sy) : min(sx, sy)
      rect = CGRect(x: 0, y: 0, width: imageSize.width * s, height: imageSize.height * s)
    }
    rect.origin = CGPoint(x: (canvas.width - rect.width) / 2, y: (canvas.height - rect.height) / 2)
    ctx.draw(image, in: rect)
    return ctx.makeImage()
  }

  /// Our glass's blur and colour, once, with Core Image, in the screen's own (gamma-encoded) colour space, where the
  /// fit was made: the gaussian, then `MaxGlassColour`'s mapping as a colour cube.
  private static func glaze(_ image: CGImage, dark: Bool, space: CGColorSpace) -> CGImage? {
    let context = CIContext(options: [.workingColorSpace: space, .outputColorSpace: space])
    let input = CIImage(cgImage: image)
    let sigma = (dark ? MaxGlassColour.darkBlur : MaxGlassColour.lightBlur) * resolution
    let blurred = input.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: sigma])
    let coloured = blurred.applyingFilter("CIColorCubeWithColorSpace", parameters: [
      "inputCubeDimension": 17,
      "inputCubeData": cubes[dark]!,
      "inputColorSpace": space,
    ]).cropped(to: input.extent)
    return context.createCGImage(coloured, from: input.extent, format: .RGBA8, colorSpace: space)
  }
}

/// The picture under a window, fixed to the screen: one layer, moved only when the window moves or the screen, the
/// Space, the picture or the appearance changes.
public final class MaxGlassWallpaperView: NSView {
  private let picture = CALayer()
  private var observers: [NSObjectProtocol] = []
  /// Told whether the window lies over the picture; on false the window is see-through and its glass live.
  var onBacked: (@MainActor (Bool) -> Void)?
  private var backed: Bool?
  /// The wallpaper settings file's folder, watched while the window shows: a change in System Settings › Wallpaper
  /// reaches the glass at once.
  private var storeWatch: DispatchSourceFileSystemObject?

  public override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.masksToBounds = true
    picture.contentsGravity = .resize
    picture.minificationFilter = .linear
    picture.magnificationFilter = .linear
    layer?.addSublayer(picture)
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

  public override func hitTest(_ point: NSPoint) -> NSView? { nil }

  public override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    for observer in observers { NotificationCenter.default.removeObserver(observer); NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    observers.removeAll()
    guard let window else { return }
    let center = NotificationCenter.default
    for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didChangeScreenNotification,
                 NSWindow.didChangeBackingPropertiesNotification] {
      observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.place() }
      })
    }
    for name in [NSApplication.didChangeScreenParametersNotification, NSApplication.didBecomeActiveNotification] {
      observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.refresh() }
      })
    }
    for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification] {
      observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.refresh() }
      })
    }
    watchStore()
    refresh()
  }

  /// Refreshes when the wallpaper settings file is written (it's replaced whole, so the folder is watched).
  private func watchStore() {
    storeWatch?.cancel()
    storeWatch = nil
    let folder = MaxGlassDesktop.storeURL.deletingLastPathComponent().path
    let fd = open(folder, O_EVTONLY)
    guard fd >= 0 else { return }
    let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
    source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.refresh() } }
    source.setCancelHandler { close(fd) }
    source.resume()
    storeWatch = source
  }

  public override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    refresh()
  }

  public override func layout() {
    super.layout()
    place()
  }

  private var shownKey: (screen: UInt32, dark: Bool)?

  /// Picks the picture for the window's screen and appearance: with Reduce Transparency a solid colour, as the system's
  /// glass goes solid; for a screen whose picture can't be read, none, and the window goes see-through with live glass.
  private func refresh() {
    guard let window, let screen = window.screen else { return }
    let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    let image = reduce ? nil : MaxGlassWallpaper.picture(for: screen, dark: dark)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    picture.contents = image
    picture.backgroundColor = reduce ? MaxGlassRecipe.reducedFill(dark: dark) : nil
    CATransaction.commit()
    shownKey = (screen.displayID, dark)
    let nowBacked = reduce || image != nil
    if nowBacked != backed {
      // The proof line for this window: what its frame glass ended up as, and why.
      let why = reduce ? "Reduce Transparency" : "\(MaxGlassDesktop.source(for: screen))"
      NSLog("MaxGlass: window %d backdrop=%@ (%@)", window.windowNumber, nowBacked ? "wallpaper" : "live", why)
      backed = nowBacked
      window.isOpaque = nowBacked
      window.backgroundColor = nowBacked ? .windowBackgroundColor : .clear
      let tell = onBacked
      DispatchQueue.main.async { tell?(nowBacked) }   // a SwiftUI state write, after this update
    }
    place()
  }

  /// Puts the picture where the screen is, relative to the window.
  private func place() {
    guard let window, let screen = window.screen else { return }
    if shownKey?.screen != screen.displayID { return refresh() }
    let inWindow = convert(bounds, to: nil)
    let onScreen = window.convertToScreen(inWindow)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    picture.frame = CGRect(x: screen.frame.minX - onScreen.minX, y: screen.frame.minY - onScreen.minY,
                           width: screen.frame.width, height: screen.frame.height)
    CATransaction.commit()
  }
}

private extension NSScreen {
  var displayID: UInt32 { (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0 }
}

/// SwiftUI's side of `MaxGlassWallpaperView`.
public struct MaxGlassWallpaperBackground: NSViewRepresentable {
  /// Told whether the window lies over the picture (false while its screen's picture can't be read).
  let onBacked: @MainActor (Bool) -> Void
  public init(onBacked: @escaping @MainActor (Bool) -> Void) { self.onBacked = onBacked }
  public func makeNSView(context: Context) -> MaxGlassWallpaperView {
    let view = MaxGlassWallpaperView(frame: .zero)
    view.onBacked = onBacked
    return view
  }
  public func updateNSView(_ view: MaxGlassWallpaperView, context: Context) { view.onBacked = onBacked }
}

// MARK: - Where a glass sits

private struct OverDesktopKey: EnvironmentKey { static let defaultValue = false }
private struct WallpaperWindowKey: EnvironmentKey { static let defaultValue = false }

public extension EnvironmentValues {
  /// The glass inside sits right on the desktop (the frame, the sign-in card, the incognito new page) or on the frame's
  /// glass (the sidebar's tiles, rows and update card), not on Dew's own moving content: with wallpaper glass it's
  /// clear, and the window's picture shows through it. Any live backdrop always on screen in the window would bring
  /// WindowServer's cost back, wherever it is and however small (an opaque window with glass
  /// on its frame still drew 7.68 W against 5.75 W).
  var maxGlassOverDesktop: Bool {
    get { self[OverDesktopKey.self] }
    set { self[OverDesktopKey.self] = newValue }
  }

  /// This view's window lies over the desktop picture (a main window with wallpaper glass whose screen's picture reads):
  /// only there is glass over the desktop clear. Mini-windows and panels keep live glass.
  var maxGlassWallpaperWindow: Bool {
    get { self[WallpaperWindowKey.self] }
    set { self[WallpaperWindowKey.self] = newValue }
  }
}

/// The twin's `liquidGlass(in:)` for our own glass: clear over the desktop in a wallpaper window (the picture under it
/// is the glass), else our live backdrop.
struct MaxGlassModifier<S: Shape>: ViewModifier {
  let shape: S
  @Environment(\.maxGlassOverDesktop) private var overDesktop
  @Environment(\.maxGlassWallpaperWindow) private var wallpaperWindow

  func body(content: Content) -> some View {
    if overDesktop && wallpaperWindow {
      content
    } else {
      content.background { MaxGlassBackground(shape: shape) }
    }
  }
}
#endif
