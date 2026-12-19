import AppKit
import DewCore

/// The number a tile's shortcut takes, shown while its modifier is held (Rows/WorkspaceViews.swift's
/// `ShortcutNumberBadge`: ⌘ for workspaces, ⌥ for favorites): the numbered circle (14 pt, primary) on a light disc (a
/// 15 pt circle in the background color a step lighter), 1 pt in from its tile's bottom-right corner. It comes and goes
/// at once (its transition runs with no animation around it).
@MainActor
final class NumberBadge: NSView {
  private let disc = StillLayer()
  private let digit = StillLayer()
  private(set) var number = 0
  private var size: CGSize = .zero

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    for l in [disc, digit] {
      l.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
      layer?.addSublayer(l)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  /// Shows `number` in the bottom-right corner of `corner` (its superview's coordinates), 1 pt in.
  // color: no theme here: callers without a palette keep the neutral badge default.
  func show(_ number: Int, inCornerOf corner: CGRect, background: NSColor = .background2) {
    self.number = number
    let appearance = superview?.effectiveAppearance ?? effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    let back = SymbolImages.image("circle.fill", pointSize: 15, color: background, appearance: appearance, scale: scale)
    let front = SymbolImages.image("\(number).circle.fill", pointSize: 14, color: .textPrimary, appearance: appearance, scale: scale)
    let size = CGSize(width: max(back?.size.width ?? 0, front?.size.width ?? 0), height: max(back?.size.height ?? 0, front?.size.height ?? 0))
    frame = CGRect(x: corner.maxX - 1 - size.width, y: corner.maxY - 1 - size.height, width: size.width, height: size.height)
    for (l, image) in [(disc, back), (digit, front)] {
      guard let image else { l.contents = nil; continue }
      l.contents = image.image
      l.contentsScale = image.scale
      l.bounds = CGRect(origin: .zero, size: image.size)
      l.position = CGPoint(x: size.width / 2, y: size.height / 2)
    }
  }
}

/// A page whose Peek waits with it while the window shows another page (`PeekParking`, `TabLiveState.peekFace`): the Peek's
/// own icon on a small squircle tile (design rule R4), on the corner of the page's icon in its row
/// (`Favicon.showsPeekBadge`) or of its favorite's tile. Not while the Peek is drawn over its page: it's in sight then.
/// With Keep Peek open off, a Peek closes as its page is left, so none waits (one parked before it went off still does). The engine's icon, else its address's, else the site's from
/// Google (a private page's from none); the Dew mark when there's none. Takes no clicks.
@MainActor
final class PeekBadge: NSView {
  /// Where it sits: on a page row's icon, or on a favorite's tile.
  enum Place { case row, tile }
  var spot: Place = .row { didSet { if spot != oldValue { needsLayout = true } } }

  /// The tile's side and the icon's on it, for `spot`.
  var plateSize: CGFloat { spot == .tile ? 17 : 13 }
  private var iconSize: CGFloat { spot == .tile ? 12 : 9 }

  var tab: BrowserTab? { didSet { if tab !== oldValue { observe() } } }
  private let plate = StillLayer()
  private let icon = StillLayer()
  private var observation: StateObservation?
  private struct Shown: Equatable {
    var open = false
    var image: NSImage?
    var loading = false
  }
  private var shown = Shown()

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    for l in [plate, icon] {
      l.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "opacity": NSNull(), "backgroundColor": NSNull(),
                   "borderColor": NSNull(), "shadowColor": NSNull(), "cornerRadius": NSNull()]
      l.cornerCurve = .continuous
      layer?.addSublayer(l)
    }
    icon.masksToBounds = true
    isHidden = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  /// Its page's Peek waits with it (it shows).
  var isOpen: Bool { shown.open }

  /// Pages shown with a badge whose Peek isn't parked: a capture's look only (the badge shots' favorite). Set before the
  /// page's `peekFace`, which the badge then reads.
  static var shownForShots: Set<UUID> = []

  /// What its page's row adds to its spoken name while a Peek is open over it ("Peek open: example.com"); nil with none.
  static func spokenName(of tab: BrowserTab) -> String? {
    guard let face = tab.liveState.peekFace else { return nil }
    return face.url.flatMap { $0.host(percentEncoded: false) }.map { "Peek open: \($0)" } ?? "Peek open"
  }

  private static func read(_ tab: BrowserTab?) -> Shown {
    guard let tab, let face = tab.liveState.peekFace,
          PeekParking.isParked(tab.id) || shownForShots.contains(tab.id) else { return Shown() }
    var shown = Shown(open: true)
    switch FaviconLoader.shared.rowIcon(engineImage: face.image, faviconURL: face.faviconURL, pageURL: face.url,
                                        isPrivate: tab.isPrivatePage, preferOffline: false) {
    case .image(let picture): shown.image = picture
    case .loading: shown.loading = true
    case .none: break
    }
    return shown
  }

  private func observe() {
    observation?.cancel()
    shown = Self.read(tab)
    isHidden = !shown.open
    needsLayout = true
    observation = StateObservation(value: { [weak self] in Self.read(self?.tab) }, changed: { [weak self] _ in
      guard let self else { return }
      self.shown = Self.read(self.tab)
      self.isHidden = !self.shown.open
      self.needsLayout = true
    })
  }

  /// Placed across `corner`'s top-right corner (the superview's coordinates), a quarter of it outside. `bottom`: its
  /// bottom-right one (where a mark of its own already takes the top right: an icon-only pinned pill's pin).
  func place(onCornerOf corner: CGRect, bottom: Bool = false) {
    let d = plateSize
    let y = bottom ? corner.maxY - d * 0.75 : corner.minY - d * 0.25
    frame = CGRect(x: corner.maxX - d * 0.75, y: y, width: d, height: d).integral
  }

  override func layout() {
    super.layout()
    guard shown.open else { return }
    let appearance = effectiveAppearance
    let dark = ColorMath.isDark(appearance)
    let scale = window?.backingScaleFactor ?? 2
    let size = iconSize
    let box = CGRect(x: (bounds.width - size) / 2, y: (bounds.height - size) / 2, width: size, height: size)
    plate.frame = bounds
    plate.contentsScale = scale
    // A small tile, as Dew's other marks sit on (design rule R4: a squircle, never a circle), lifted a little.
    // color: an app icon's own tile under its picture, the same on every theme
    plate.backgroundColor = (dark ? NSColor(white: 0.22, alpha: 1) : NSColor.white).cgColor
    plate.cornerRadius = 3.2 + (bounds.width - size) / 2
    plate.borderWidth = 0.5
    // color: the icon tile's own edge, the same on every theme
    plate.borderColor = (dark ? NSColor.white.withAlphaComponent(0.14) : NSColor.black.withAlphaComponent(0.12)).cgColor
    plate.shadowColor = NSColor.black.cgColor
    plate.shadowOpacity = dark ? 0.4 : 0.16
    plate.shadowRadius = 1.2
    plate.shadowOffset = CGSize(width: 0, height: -0.5)
    plate.shadowPath = CGPath(roundedRect: plate.bounds, cornerWidth: plate.cornerRadius, cornerHeight: plate.cornerRadius, transform: nil)
    icon.frame = box
    icon.contentsScale = scale
    if let image = shown.image {
      icon.contents = image.layerContents(forContentsScale: scale)
      icon.cornerRadius = size >= 12 ? 3.2 : 2
      icon.opacity = 1
    } else if shown.loading {
      icon.contents = SymbolImages.image("app.fill", pointSize: size, color: .textPrimary, appearance: appearance, scale: scale)?.image
      icon.cornerRadius = 0
      icon.opacity = 0.1
    } else {
      // The Dew mark, as a row with no icon shows (design rule I3).
      icon.contents = DewMarkImage.image(points: size, icon: DewMarkImage.pick, appearance: appearance, scale: scale)
      icon.cornerRadius = 0
      icon.opacity = 1
    }
  }
}
