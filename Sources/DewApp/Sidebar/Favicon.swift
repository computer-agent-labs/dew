import AppKit
import DewCore

/// A page's favicon (`TabFaviconView`, on a layer): the engine's favicon, else the page's favicon URL's, else Google's
/// S2 service for the site (`FaviconLoader.rowIcon`; a favorite's tile asks its site's own `/favicon.ico` and Set Up's
/// bundled icon before Google's); a private page asks no server. While it's still looked for,
/// `app.fill` at 10 % (`FaviconPlaceholder`); with none (one of Dew's pages, or a site without one), the Dew mark of
/// the picked app icon (`DewMarkImage`) in the surface's Light or Dark look. Clipped to a 3.2 pt continuous corner. A
/// see-through black or white icon on a surface of its own lightness sits on a faint plate 1.5 pt bigger
/// (`FaviconPlate`: white at 80 % under a dark icon, black at 70 % under a light one).
@MainActor
final class Favicon: NSView {
  /// Enabled to an assistive app (`NSView`'s own answer reads as dimmed); it's never disabled.
  override func isAccessibilityEnabled() -> Bool { true }
  private let app: AppState
  var tab: BrowserTab? {
    didSet {
      guard tab !== oldValue else { return }
      peekBadge?.tab = tab
      observe()
    }
  }
  /// A page's row: a Peek waiting with its page shows on its icon's corner (`PeekBadge`).
  var showsPeekBadge = false {
    didSet {
      guard showsPeekBadge != oldValue else { return }
      if showsPeekBadge {
        let badge = PeekBadge()
        badge.tab = tab
        addSubview(badge)
        peekBadge = badge
      } else {
        peekBadge?.removeFromSuperview()
        peekBadge = nil
      }
      needsLayout = true
    }
  }
  private var peekBadge: PeekBadge?
  /// The Peek badge on the icon's bottom-right corner instead (`PeekBadge.place(onCornerOf:bottom:)`).
  var peekBadgeAtBottom = false { didSet { if peekBadgeAtBottom != oldValue { needsLayout = true } } }
  /// In a page row of the list: that page's fields as the list's feed last took them, once per display frame at most
  /// (`RowShownFields`), read instead of the page's own. Nil elsewhere and with `DEW_ROW_UPDATES_EACH=1`: it reads its
  /// page.
  private(set) var feed: RowShownFields?
  /// A page row's favicon (`SidebarRowRenderCounters` counts its renders).
  var countsRenders = false
  var size: CGFloat = 15 { didSet { if size != oldValue { needsLayout = true } } }
  /// Off (a swipe preview's draw-only row while its preview is off screen): it reads its page as it's given it and
  /// doesn't observe it; turned on, it reads again now and observes from the next turn, as a page handed over does.
  var observes = true {
    didSet {
      guard observes != oldValue else { return }
      if observes {
        observe()
      } else {
        observeLater.cancel()
        observation?.cancel()
        observation = nil
      }
    }
  }
  var cornerRadius: CGFloat = 3.2 { didSet { if cornerRadius != oldValue { needsLayout = true } } }
  /// The open page's row, or the tab shown (`TabFaviconView.lit`): an agent thread's icon takes the label's color.
  var lit = false { didSet { if lit != oldValue { observe() } } }
  /// A swipe preview's row: its workspace's accent, for an agent thread's icon at work; nil: the window's.
  var ownAccent: NSColor? { didSet { if ownAccent != oldValue { observe() } } }
  private let imageLayer = StillLayer()
  private let plate = StillLayer()
  private var observation: StateObservation?
  /// `.saturation(x)` on the icon (`TabRowIcon`'s 1.1 shown, 0.2 faded; 1 is none), drawn into its picture by Core Image
  /// once per picture instead of a filter on the layer: a layer filter sent every commit with the row in it through Core
  /// Image, at rest too (a panel opening hitched 7 times with the row filters, once without). A change eases as a
  /// cross-fade between the two pictures, the same colors as the filter's eased value: saturation is a straight mix of
  /// the picture and its gray.
  private(set) var saturation: CGFloat = 1
  private var saturationMotion: Animation?

  /// In the title pill (an image there): its menu, the pill's context menu. Elsewhere it's no element (a row's favicon
  /// is part of the row's button).
  override func accessibilityPerformShowMenu() -> Bool { TitlePill.showMenu(from: self) }
  override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
    selector == #selector(accessibilityPerformShowMenu) ? TitlePill.pill(of: self) != nil : super.isAccessibilitySelectorAllowed(selector)
  }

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

  /// `tab` and the feed its fields come from, set together (one observation).
  func show(_ tab: BrowserTab?, feed: RowShownFields?) {
    let feed = feed.flatMap { $0.tabID == tab?.id ? $0 : nil }
    guard tab !== self.tab || feed !== self.feed else { return }
    self.feed = feed
    if tab !== self.tab { self.tab = tab } else { observe() }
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
    /// Still looked for (`FaviconLoader.RowIcon.loading`): the quiet placeholder, not the Dew mark.
    var loading = false
    /// The picked app icon, whose Dew mark shows when there's no icon (read only then).
    var markPick: String?
    /// Catch the Raccoon: a raccoon has this page's tab and left trash where its icon was (`TabFaviconView`'s
    /// `takenByRaccoon`, a look only): the first of its bits (`RaccoonTrash`), at the size less 3 pt.
    var trash: String?
    /// An agent thread's chat: Dew Agent's mark: the picked app icon's, in its own colors.
    var thread: AgentThreadIconLook?
    var accent: NSColor?

    init() {}

    @MainActor init(_ tab: BrowserTab?, _ feed: RowShownFields?, _ app: AppState, lit: Bool = false, ownAccent: NSColor? = nil) {
      guard let tab else { return }
      if tab.liveState.takenByRaccoon {
        trash = RaccoonTrash.bits(for: tab.id).first ?? "🍌"
        return
      }
      if BrowserTab.isInternal(tab.url), DewPage.page(tab.url) == .agentThread {
        thread = AgentThreadIconLook(tab.workspace?.library?.agentThread(tab: tab.id), lit: lit)
        accent = ownAccent ?? app.palette.accent
        return
      }
      // A page row's: its fields as the feed took them (observed there, not on the page).
      let fed = feed.flatMap { $0.tabID == tab.id ? $0 : nil }
      let icon: FaviconLoader.RowIcon
      if let fed {
        icon = FaviconLoader.shared.rowIcon(engineImage: fed.faviconImage, faviconURL: fed.faviconURL, pageURL: fed.url,
                                            isPrivate: fed.isPrivate, preferOffline: fed.isLiveLoading)
      } else {
        icon = FaviconLoader.shared.rowIcon(engineImage: tab.liveState.faviconImage, faviconURL: tab.faviconURL, pageURL: tab.url,
                                            isPrivate: tab.isPrivatePage,
                                            preferOffline: tab.liveState.hasBrowser && tab.liveState.isInitialLoadActive,
                                            favorite: tab.isFavorite)
      }
      switch icon {
      case .image(let picture): image = picture
      case .loading: loading = true
      case .none: markPick = DewMarkImage.pick
      }
    }
  }

  private var shown = Shown()

  private func observe() {
    observation?.cancel()
    observation = nil
    shown = Shown(tab, feed, app, lit: lit, ownAccent: ownAccent)
    needsLayout = true
    guard observes else {
      observeLater.cancel()
      return
    }
    // Its observation on the next turn: a reused row hands it its page inside the table's layout (`ObserveLater`).
    observeLater.start { [weak self] in
      guard let self else { return }
      self.observation = StateObservation(value: { [weak self] in
        self.map { Shown($0.tab, $0.feed, $0.app, lit: $0.lit, ownAccent: $0.ownAccent) } ?? Shown()
      }, changed: { [weak self] _ in
        guard let self else { return }
        self.shown = Shown(self.tab, self.feed, self.app, lit: self.lit, ownAccent: self.ownAccent)
        self.needsLayout = true
      })
      let now = Shown(self.tab, self.feed, self.app, lit: self.lit, ownAccent: self.ownAccent)
      if now != self.shown {
        self.shown = now
        self.needsLayout = true
      }
    }
    needsLayout = true
  }

  private let observeLater = ObserveLater()
  /// An agent thread's icon as last drawn, and what from.
  private var threadPicture: (key: String, image: CGImage?)?

  override func layout() {
    let launchTally = LaunchTally.begin()
    defer { LaunchTally.end("favicon.layout", launchTally) }
    super.layout()
    if countsRenders, let tab { SidebarRowRenderCounters.note(.favicon, tab.id) }
    let scale = window?.backingScaleFactor ?? 2
    let box = CGRect(x: (bounds.width - size) / 2, y: (bounds.height - size) / 2, width: size, height: size)
    let shown = self.shown
    // Each layer property is set only when it's new: a layout with nothing new (the row laid out again around it) sends
    // the commit no picture or color of its.
    var plateColor: CGColor?
    if let thread = shown.thread {
      // Drawn again only when something it's drawn from changed: a layout with nothing new sends no picture.
      let key = "\(thread.outside) \(thread.agentName) \(thread.mark) \(thread.working) \(thread.lit) \(size) \(scale) \(effectiveAppearance.name.rawValue) \(shown.accent?.description ?? "")"
      if threadPicture?.key != key {
        threadPicture = (key, AppExtras.sidebar?.threadIcon(thread, size: size, accent: shown.accent ?? .accentMain,
                                                             appearance: effectiveAppearance, scale: scale))
      }
      setContents(threadPicture?.image)
      if imageLayer.contentsScale != scale { imageLayer.contentsScale = scale }
      placeImage(box, cornerRadius: 0, opacity: 1, gravity: .resize)
    } else if let trash = shown.trash {
      // `Text(bit).font(.system(size: size - 3)).frame(width: size, height: size)`.
      let drawn = IconGlyph.draw(.symbol(trash), .init(color: nil, fontSize: size - 3, size: size, height: size), cache: nil,
                                     offline: true, appearance: effectiveAppearance, scale: scale)
      // Faded with the row's icon, at its saturation.
      let key = "trash \(trash) \(size) \(effectiveAppearance.name.rawValue)"
      setContents(saturation == 1 ? drawn?.image : saturated(nil, key: key, scale: scale, make: { drawn?.image }))
      if imageLayer.contentsScale != scale { imageLayer.contentsScale = scale }
      let frame = drawn.map { $0.frame.offsetBy(dx: box.minX, dy: box.minY) } ?? box
      placeImage(frame, cornerRadius: 0, opacity: 1, gravity: .resize)
    } else if let image = shown.image {
      plateColor = FaviconInk.of(image)?.plate(onDark: ColorMath.isDark(effectiveAppearance))?.cgColor
      setContents(saturation == 1 ? layerContents(of: image, scale: scale) : saturated(image, key: "image", scale: scale))
      if imageLayer.contentsScale != scale { imageLayer.contentsScale = scale }
      placeImage(box, cornerRadius: cornerRadius, opacity: 1, gravity: .resize)
    } else if shown.loading {
      let symbol = SymbolImages.image("app.fill", pointSize: size, color: .textPrimary, appearance: effectiveAppearance, scale: scale)
      // Gray: no saturation to change.
      setContents(symbol?.image)
      placeImage(box, cornerRadius: 0, opacity: 0.1, gravity: .resize)
    } else {
      // The Dew mark: its own art, no corner and no plate (`DewMarkImage(size:)`).
      let appearance = effectiveAppearance
      let pick = shown.markPick ?? DewMarkImage.pick
      let mark = DewMarkImage.image(points: size, icon: pick, appearance: appearance, scale: scale)
      if saturation == 1 {
        setContents(mark)
      } else {
        let key = "mark \(pick) \(size) \(appearance.name.rawValue)"
        setContents(saturated(nil, key: key, scale: scale, make: { mark }))
      }
      if imageLayer.contentsScale != scale { imageLayer.contentsScale = scale }
      placeImage(box, cornerRadius: 0, opacity: 1, gravity: .resize)
    }
    if let plateColor {
      let frame = box.insetBy(dx: -1.5, dy: -1.5)
      if plate.frame != frame { plate.frame = frame }
      if plate.cornerRadius != cornerRadius + 1.5 { plate.cornerRadius = cornerRadius + 1.5 }
      if plate.backgroundColor != plateColor { plate.backgroundColor = plateColor }
    }
    if plate.isHidden != (plateColor == nil) { plate.isHidden = plateColor == nil }
    peekBadge?.place(onCornerOf: box, bottom: peekBadgeAtBottom)
  }

  private func placeImage(_ frame: CGRect, cornerRadius: CGFloat, opacity: Float, gravity: CALayerContentsGravity) {
    if imageLayer.frame != frame { imageLayer.frame = frame }
    if imageLayer.cornerRadius != cornerRadius { imageLayer.cornerRadius = cornerRadius }
    if imageLayer.opacity != opacity { imageLayer.opacity = opacity }
    if imageLayer.contentsGravity != gravity { imageLayer.contentsGravity = gravity }
  }

  /// The icon's layer contents at `scale`, kept for the same image: `layerContents(forContentsScale:)` may hand back a new
  /// object each time, and new contents are prepared and copied again in the commit.
  private var layerContentsCache: (image: NSImage, scale: CGFloat, contents: Any?)?

  private func layerContents(of image: NSImage, scale: CGFloat) -> Any? {
    if let cache = layerContentsCache, cache.image === image, cache.scale == scale { return cache.contents }
    let contents = image.layerContents(forContentsScale: scale)
    layerContentsCache = (image, scale, contents)
    return contents
  }

  /// The picture in (only when it's a different one), eased as a cross-fade when the saturation just changed on an
  /// animation.
  private func setContents(_ contents: Any?) {
    let motion = saturationMotion
    saturationMotion = nil
    guard (imageLayer.contents as AnyObject?) !== (contents as AnyObject?) else { return }
    guard let motion, imageLayer.contents != nil, let contents else {
      imageLayer.contents = contents
      return
    }
    LayerMotion.replace(imageLayer, "contents", to: contents, animation: motion)
  }

  /// `source` (or `make()`'s picture) at `saturation`, as SwiftUI's `.saturation` shows it: shared across favicons and
  /// recycled rows via `FaviconSaturationCache`.
  private func saturated(_ source: NSImage?, key: String, scale: CGFloat, make: (() -> CGImage?)? = nil) -> CGImage? {
    if let source {
      return FaviconSaturationCache.shared.saturated(source, slotPixels: size * scale, saturation: saturation)
    }
    return FaviconSaturationCache.shared.saturated(key: key, scale: scale, saturation: saturation) { make?() }
  }
}
