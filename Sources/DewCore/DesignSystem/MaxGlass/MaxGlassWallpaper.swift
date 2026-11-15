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
/// What it can't show: windows behind Dew, and a moving wallpaper past its first frame. A desktop it can't draw exactly
/// leaves the window see-through with live glass; the window's line says `backdrop=live (fallback, …)`.
@MainActor
public enum MaxGlassWallpaper {
  /// Pixels per point of the rendered picture: it's blurred by ~14 pt, so a half-resolution picture loses nothing.
  nonisolated static let resolution: CGFloat = 0.5

  /// The desktop for `screen`, blurred and coloured for light or dark glass in a key window or not (`MaxGlassKeyLook`),
  /// and what it was made from; nil when the desktop can't be drawn exactly (the window then shows live glass).
  ///
  /// Both key looks are kept per screen and appearance, so a window that stops or starts being key only swaps its
  /// layer's contents: the asked one is glazed here, the other right after on a background queue from the same laid-out
  /// desktop. The second picture costs one more half-resolution RGBA8 bitmap per screen and appearance in use: points
  /// × 0.25 × 4 bytes, 1.5 MB on a 1512×982 pt screen, 5.1 MB on a 3008×1692 pt one.
  static func picture(for screen: NSScreen, dark: Bool, key: Bool = true) -> (image: CGImage?, source: MaxGlassDesktop.Source) {
    let source = MaxGlassDesktop.source(for: screen)
    let url: URL? = switch source { case let .file(file), let .swatch(file): file; default: nil }
    let modified = url.flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
    let options = NSWorkspace.shared.desktopImageOptions(for: screen) ?? [:]
    let placement = options.map { "\($0.key.rawValue)=\($0.value)" }.sorted()
    let wanted = Key(screen: screen.displayID, source: "\(source) \(placement)", modified: modified, size: screen.frame.size,
                     dark: dark, key: key)
    if let hit = cache[wanted] { return (hit, source) }
    let space = screen.colorSpace?.cgColorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
    let laid: CGImage?
    switch source {
    case let .file(file):
      laid = CGImageSourceCreateWithURL(file as CFURL, nil)
        .flatMap { CGImageSourceCreateImageAtIndex($0, CGImageSourceGetPrimaryImageIndex($0), nil) }
        .flatMap { layOut($0, on: screen.frame.size, options: options, space: space) }
    case let .swatch(file):
      // A solid colour fills the whole screen, whatever the picture placement says.
      laid = swatchColour(file).flatMap { solid($0, on: screen.frame.size, space: space) }
    case let .colour(r, g, b):
      let generic = NSColorSpace.genericRGB.cgColorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
      laid = CGColor(colorSpace: generic, components: [r, g, b, 1]).flatMap { solid($0, on: screen.frame.size, space: space) }
    case .unreadable:
      return (nil, source)
    }
    guard let laid, let picture = glaze(laid, dark: dark, key: key, space: space) else {
      return (nil, .unreadable("unreadable file: \(source)"))
    }
    store(picture, wanted)
    let other = wanted.otherLook
    if cache[other] == nil, glazing.insert(other).inserted {
      let input = Unchecked(value: (laid, space))
      DispatchQueue.global(qos: .utility).async {
        let made = Unchecked(value: glaze(input.value.0, dark: dark, key: !key, space: input.value.1))
        DispatchQueue.main.async {
          MainActor.assumeIsolated {
            glazing.remove(other)
            if let image = made.value, cache[other] == nil { store(image, other) }
          }
        }
      }
    }
    return (picture, source)
  }

  private struct Key: Hashable, Sendable {
    let screen: UInt32
    let source: String
    let modified: Date?
    let size: CGSize
    let dark: Bool
    let key: Bool
    var otherLook: Key { Key(screen: screen, source: source, modified: modified, size: size, dark: dark, key: !key) }
  }

  /// CGImage and CGColorSpace are immutable and thread-safe; this carries them to and from the background glaze.
  private struct Unchecked<T>: @unchecked Sendable { let value: T }

  private static var cache: [Key: CGImage] = [:]
  /// Second pictures being glazed in the background.
  private static var glazing: Set<Key> = []

  private static func store(_ picture: CGImage, _ key: Key) {
    if cache.count >= 16 { cache.removeAll() }
    cache[key] = picture
  }

  /// A named colour's swatch file's colour (its first pixel).
  private static func swatchColour(_ url: URL) -> CGColor? {
    guard let image = CGImageSourceCreateWithURL(url as CFURL, nil).flatMap({ CGImageSourceCreateImageAtIndex($0, 0, nil) }),
          let space = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    guard let p = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
    return CGColor(colorSpace: space, components: [CGFloat(p[0]) / 255, CGFloat(p[1]) / 255, CGFloat(p[2]) / 255, 1])
  }

  /// A screen-sized canvas of one colour, at `resolution`.
  private static func solid(_ colour: CGColor, on size: CGSize, space: CGColorSpace) -> CGImage? {
    let width = Int(size.width * resolution), height = Int(size.height * resolution)
    guard width > 0, height > 0,
          let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.setFillColor(colour.converted(to: space, intent: .defaultIntent, options: nil) ?? colour)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage()
  }

  /// The colour cubes, per appearance and key look (`MaxGlassColour`'s fit sampled 17 steps a channel): [dark][key].
  nonisolated private static let cubes: [Bool: [Bool: Data]] = [
    false: [true: MaxGlassColour.cube(size: 17, dark: false), false: MaxGlassColour.cube(size: 17, dark: false, key: false)],
    true: [true: MaxGlassColour.cube(size: 17, dark: true), false: MaxGlassColour.cube(size: 17, dark: true, key: false)]]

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
  /// fit was made: the gaussian, then `MaxGlassColour`'s mapping as a colour cube. Any thread.
  nonisolated private static func glaze(_ image: CGImage, dark: Bool, key: Bool, space: CGColorSpace) -> CGImage? {
    let context = CIContext(options: [.workingColorSpace: space, .outputColorSpace: space])
    let input = CIImage(cgImage: image)
    let sigma = (dark ? MaxGlassColour.darkBlur : MaxGlassColour.lightBlur) * resolution
    let blurred = input.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: sigma])
    let coloured = blurred.applyingFilter("CIColorCubeWithColorSpace", parameters: [
      "inputCubeDimension": 17,
      "inputCubeData": cubes[dark]![key]!,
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
  /// The last proof line logged for this window (logged again only when what it shows, or why, changes).
  private var proof: String?
  /// What a main window shows now and why, short: the backdrop toast reads it (the proof line is built from it too).
  public struct Shown: Sendable {
    /// `wallpaper`, `live`, `plain` or `solid`.
    public let shows: String
    /// Why, for the log (a picture's full path).
    public let why: String
    /// Why, for the toast (a picture's file name).
    public let brief: String
  }
  /// Measuring switch `opaquecontent`: the window keeps the system's background colour (opaque to WindowServer) and its
  /// root view says it covers the window, so AppKit has no background to paint behind it as a panel goes.
  public static private(set) var contentOpaque = false
  /// The main window is opaque under the desktop picture: the command bar's host then reports itself opaque, so a close's
  /// redraw stops at it (⌘K's late closes 8 of 36 → 1 of 36).
  public static private(set) var windowOpaque = false

  /// A command panel is about to go (`ModalCenter`): the `panelclear` switch clears the window's colour for the close.
  public static let panelWillClose = Notification.Name("MaxGlassPanelWillClose")
  private var colourBack: DispatchWorkItem?

  /// `panelclear`: the system's window colour (for the page-speed gain) except while a panel closes, when AppKit would
  /// repaint it under the panel and land the close 1-2 frames late. Back once the window is still.
  private func panelClosing() {
    guard let window, backed == true, MaxGlass.tests.contains("panelclear") else { return }
    colourBack?.cancel()
    window.backgroundColor = .clear
    let back = DispatchWorkItem { [weak self, weak window] in
      MainActor.assumeIsolated {
        guard let self, let window, self.backed == true else { return }
        window.backgroundColor = .windowBackgroundColor
      }
    }
    colourBack = back
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: back)
  }

  /// What each main window shows now, by window number.
  public static private(set) var shown: [Int: Shown] = [:]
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

  public override func viewWillMove(toWindow newWindow: NSWindow?) {
    super.viewWillMove(toWindow: newWindow)
    if newWindow == nil {
      storeWatch?.cancel(); storeWatch = nil
      if let window { Self.shown[window.windowNumber] = nil }
    }
  }

  public override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    for observer in observers { NotificationCenter.default.removeObserver(observer); NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    observers.removeAll()
    storeWatch?.cancel()
    storeWatch = nil
    guard let window else { return }
    let center = NotificationCenter.default
    for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didChangeScreenNotification,
                 NSWindow.didChangeBackingPropertiesNotification] {
      observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.place() }
      })
    }
    // What can rebuild AppKit's titlebar (`matchTitlebar`); a live resize only at its end, never per frame.
    for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification,
                 NSWindow.didEndLiveResizeNotification] {
      observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.matchTitlebar() }
      })
    }
    observers.append(center.addObserver(forName: Self.panelWillClose, object: nil, queue: nil) { [weak self] _ in
      MainActor.assumeIsolated { self?.panelClosing() }   // posted on the main thread, before the panel's removal commits
    })
    for name in [NSApplication.didChangeScreenParametersNotification, NSApplication.didBecomeActiveNotification,
                 MaxGlassBackdrop.didChange] {
      observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.refresh() }
      })
    }
    // The key look (`MaxGlassKeyLook`): a window that stops or starts being key swaps to the other cached picture.
    for name in MaxGlassKeyLook.windowNotifications {
      observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.keyStateChanged() }
      })
    }
    observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.keyStateChanged() }
    })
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
    source.setEventHandler { [weak self, weak source] in
      MainActor.assumeIsolated {
        // The folder itself replaced or gone: watch the new one (or none, until the next window move).
        if let events = source?.data, !events.intersection([.rename, .delete]).isEmpty { self?.watchStore() }
        self?.refresh()
      }
    }
    source.setCancelHandler { close(fd) }
    source.resume()
    storeWatch = source
  }

  public override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    // SwiftUI sets the appearance again as the shell changes (a workspace switch): redraw only when light or dark changed.
    let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    if shownKey?.dark != dark { refresh() }
  }

  private func keyStateChanged() {
    if shownKey?.key != MaxGlassKeyLook.of(window) { refresh() }
  }

  public override func layout() {
    super.layout()
    place()
  }

  private var shownKey: (screen: UInt32, dark: Bool, key: Bool)?
  /// The backdrop last drawn (a window off its screen during a switch catches up at its next move).
  private var drawnBackdrop: MaxGlass.Backdrop?

  /// Draws the backdrop showing now (`MaxGlassBackdrop`) for the window's screen and appearance: the desktop picture
  /// (opaque window; live glass instead when the desktop can't be drawn exactly), live glass (see-through window), or the
  /// plain frame (opaque window, Dew's solid frame over it). With Reduce Transparency, a solid colour, as the system's
  /// glass goes solid.
  private func refresh() {
    guard let window, let screen = window.screen else { return }
    if storeWatch == nil { watchStore() }   // its folder was missing or being replaced: try again
    let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    let key = MaxGlassKeyLook.of(window)
    let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    let backdrop = MaxGlassBackdrop.shared.backdrop
    drawnBackdrop = backdrop
    var image: CGImage?
    let shows: String, why: String, brief: String
    if reduce {
      (shows, why, brief) = ("solid", "Reduce Transparency", "Reduce Transparency is on")
    } else {
      switch backdrop {
      case .plain:
        (shows, why, brief) = ("plain", "chosen", "")
      case .live:
        (shows, why, brief) = ("live", "chosen", "")
      case .apple:
        (shows, why, brief) = ("apple", "chosen", "")
      case .wallpaper:
        let drawn = MaxGlassWallpaper.picture(for: screen, dark: dark, key: key)
        image = drawn.image
        let setting = MaxGlassDesktop.setting(for: screen)
        let from = setting.isEmpty ? "" : " [\(setting)]"
        (shows, why, brief) = drawn.image == nil
          ? ("live", "fallback, \(drawn.source)\(from)", "the desktop can't be drawn: \(drawn.source.brief)")
          : ("wallpaper", "\(drawn.source)\(from)", drawn.source.brief)
      }
    }
    // Touch the layer only when what it shows changed: the store watcher fires on every write macOS makes to the
    // wallpaper folder, and an idle window must not commit a frame for each one.
    let contents: CGImage? = MaxGlass.tests.contains("nopicture") ? nil : image
    let fill = reduce ? MaxGlassRecipe.reducedFill(dark: dark) : nil
    if (picture.contents as! CGImage?) !== contents || picture.backgroundColor != fill {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      picture.contents = contents
      picture.backgroundColor = fill
      CATransaction.commit()
    }
    shownKey = (screen.displayID, dark, key)
    // The proof line for this window: what its frame shows, and why (again whenever either changes).
    let line = "backdrop=\(shows) (\(why))"
    Self.shown[window.windowNumber] = Shown(shows: shows, why: why, brief: brief)
    if line != proof {
      proof = line
      MaxGlass.log("window \(window.windowNumber) \(line)")
    }
    if MaxGlass.strict, shows != backdrop.rawValue {
      // A measured run asked for one backdrop and this window draws another: void, loudly (`MaxGlass.strict`).
      MaxGlass.log("VOID window \(window.windowNumber): asked backdrop=\(backdrop.rawValue), drew \(line)")
      fflush(stderr)
      _exit(78)   // not exit(): no teardown while WebKit, Metal and Core Animation threads still run
    }
    let nowBacked = shows != "live" && shows != "apple"   // both see-through
    if nowBacked != backed {
      backed = nowBacked
      let opaque = nowBacked && !MaxGlass.tests.contains("seethrough")
      window.isOpaque = opaque
      Self.windowOpaque = opaque
      // Opaque to WindowServer, but no background colour for AppKit to paint under the content: the desktop layer
      // (or the plain frame) covers the window. With the system's window colour there, AppKit repainted it under a
      // panel as the panel went, in the same layout and commit, and the bar's close came 1-2 frames late
      // (Esc closing ⌘T 101 ms against 87-89, ⌘K 58 against 41-42).
      Self.contentOpaque = opaque && MaxGlass.tests.contains("opaquecontent")
      // The system's window colour: with it WindowServer treats the window as opaque and stops blending it with what's
      // behind, the whole of the desktop picture's saving (measured 2026-11-14: WindowServer GPU on a workspace switch
      // 8/15 ms against 164/258 with a clear colour; Speedometer +1.1 to +1.8 at 60 Hz). `clearbg` takes it away again.
      window.backgroundColor = !opaque ? .clear
        : MaxGlass.tests.contains("clearbg") ? .clear
        : MaxGlass.tests.contains("solidbg") ? NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        : MaxGlass.tests.contains("alpha999") ? NSColor.windowBackgroundColor.withAlphaComponent(0.999)
        : .windowBackgroundColor
      // `opaquelayer`: the desktop layer itself says it's opaque, the window's colour stays clear.
      let opaqueLayer = opaque && MaxGlass.tests.contains("opaquelayer")
      layer?.isOpaque = opaqueLayer
      layer?.backgroundColor = opaqueLayer ? CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1) : nil
      picture.isOpaque = opaqueLayer
      let tell = onBacked
      DispatchQueue.main.async { tell?(nowBacked) }   // a SwiftUI state write, after this update
    }
    matchTitlebar()
    place()
  }

  /// AppKit's titlebar backdrops turned off by `matchTitlebar`, to turn back on when the window goes see-through.
  private let titlebarOff = NSHashTable<CALayer>.weakObjects()

  /// AppKit puts a backdrop layer in the window's titlebar (`NSTitlebarView`, the window's full width, 32 pt, sampled at
  /// full scale) with no filter: it shows exactly what lies under it. Over the desktop picture, in the opaque window, it's
  /// a copy of Dew's own top bar, redone whenever anything under it changes (a census, 2026-11-15: the one
  /// backdrop always on in that window). It's turned off there and back on when the window goes see-through
  /// (`keeptitlebar` keeps it, for the A/B). Checked on what can rebuild the titlebar (this refresh: opacity, key,
  /// Space, screen, appearance; full screen; a live resize's end), never per frame. A titlebar backdrop with a filter
  /// of its own is left alone.
  private func matchTitlebar() {
    guard let window, let frameView = window.contentView?.superview else { return }
    let off = backed == true && window.isOpaque && !MaxGlass.tests.contains("keeptitlebar")
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    if off {
      for view in Self.titlebarViews(in: frameView) {
        guard let layer = view.layer else { continue }
        for backdrop in Self.ownBackdrops(of: layer, view: view) where (backdrop.filters ?? []).isEmpty
          && (backdrop.value(forKey: "enabled") as? Bool) != false {
          backdrop.setValue(false, forKey: "enabled")
          titlebarOff.add(backdrop)
        }
      }
    } else {
      for backdrop in titlebarOff.allObjects { backdrop.setValue(true, forKey: "enabled") }
      titlebarOff.removeAllObjects()
    }
  }

  private static func titlebarViews(in view: NSView) -> [NSView] {
    if NSStringFromClass(type(of: view)) == "NSTitlebarView" { return [view] }
    return view.subviews.flatMap { titlebarViews(in: $0) }
  }

  /// The backdrop layers in `layer`'s tree that `view` draws itself (not its subviews').
  private static func ownBackdrops(of layer: CALayer, view: NSView) -> [CALayer] {
    var found: [CALayer] = []
    for sublayer in layer.sublayers ?? [] {
      if let other = sublayer.delegate as? NSView, other !== view { continue }
      if sublayer.responds(to: NSSelectorFromString("setWindowServerAware:")) { found.append(sublayer) }
      found += ownBackdrops(of: sublayer, view: view)
    }
    return found
  }

  /// Puts the picture where the screen is, relative to the window.
  private func place() {
    guard let window, let screen = window.screen else { return }
    if shownKey?.screen != screen.displayID || drawnBackdrop != MaxGlassBackdrop.shared.backdrop { return refresh() }
    if storeWatch == nil { watchStore() }
    let inWindow = convert(bounds, to: nil)
    let onScreen = window.convertToScreen(inWindow)
    let frame = CGRect(x: screen.frame.minX - onScreen.minX, y: screen.frame.minY - onScreen.minY,
                       width: screen.frame.width, height: screen.frame.height)
    guard picture.frame != frame else { return }   // a layout pass that didn't move the window changes nothing
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    picture.frame = frame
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
private struct ParkedKey: EnvironmentKey { static let defaultValue = false }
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

  /// The glass inside is parked off the window (the hidden floating sidebar, past the window's left edge, until it slides
  /// in again): its backdrop is turned off a moment after (`MaxGlassView.parked`), and on again in the same update that
  /// shows it. Measured: the floating sidebar's 267×974 pt backdrop stayed on, wholly outside the
  /// window, for as long as the sidebar stayed hidden.
  var maxGlassParked: Bool {
    get { self[ParkedKey.self] }
    set { self[ParkedKey.self] = newValue }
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
    if MaxGlassBackdrop.shared.backdrop == .apple {
      // Apple's own, as in the release (⌃⌥⌘G).
      if #available(macOS 26, *) { content.glassEffect(.regular, in: shape) } else { content }
    } else if overDesktop && wallpaperWindow && !MaxGlass.tests.contains("liveframe") {
      content
    } else {
      content.background { MaxGlassBackground(shape: shape) }
    }
  }
}
#endif
