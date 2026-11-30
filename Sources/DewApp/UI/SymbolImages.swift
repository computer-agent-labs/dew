import AppKit
import DewCore

/// SF Symbols as layer contents (`Image(systemName:)` with `.font(.system(size:weight:))` and a foreground style):
/// AppKit's own bitmap of the symbol in the ink, rendered once per symbol, size, weight, colour, appearance and scale.
/// A layer shows one with `apply(to:)`; `image` is for drawing a symbol into something else.
@MainActor
enum SymbolImages {
  struct Rendered {
    let image: CGImage
    let size: CGSize
    let scale: CGFloat
    /// The ink's alpha, which `image`'s alpha carries on top of the glyph's coverage.
    var inkAlpha: CGFloat = 1
    /// A full-colour picture, not a glyph to tint: Dew Agent's mark (`DewMark.drawsMark`). Shown as it is, never as a mask.
    var isPicture = false

    /// Where the symbol's frame goes when it's centred in `container` (points, y down), on a pixel at `scale`: a bitmap
    /// started on a half point is resampled over two pixels at 1x, soft.
    func origin(centredIn container: CGRect, scale: CGFloat) -> CGPoint {
      CGPoint(x: Pixel.round(container.midX - size.width / 2, scale: scale), y: Pixel.round(container.midY - size.height / 2, scale: scale))
    }

    /// Shows the symbol as `layer`'s contents.
    func apply(to layer: CALayer) {
      layer.contents = image
      layer.contentsScale = scale
    }
  }

  private struct Key: Hashable {
    var name: String
    var pointSize: CGFloat
    var weight: CGFloat
    var color: String
    var scale: CGFloat
  }

  private static var cache: [Key: Rendered] = [:]

  private struct InkKey: Hashable {
    var name: String
    var pointSize: CGFloat
    var weight: CGFloat
    var scale: CGFloat
  }

  private static var inkMiddles: [InkKey: CGPoint] = [:]

  /// The middle of `rendered`'s ink (`name` at `pointSize` and `weight`, as `image` drew it), in points from its top
  /// left (y down), for centring a symbol by what it shows rather than by AppKit's image, whose margins are uneven (the
  /// workspace tile's star sat a pixel low by its frame). The bitmap's bytes are read once per symbol, size, weight and
  /// scale, when a workspace icon first asks (`WorkspaceIconImage`), never per draw or layout, and the same in any
  /// colour: the glyph's coverage over 1/8, whatever the ink's alpha (the cutoff scaled by it). The image's own middle
  /// when it has no ink.
  static func inkMiddle(_ name: String, pointSize: CGFloat, weight: NSFont.Weight = .regular, of rendered: Rendered) -> CGPoint {
    let key = InkKey(name: name, pointSize: pointSize, weight: weight.rawValue, scale: rendered.scale)
    if let known = inkMiddles[key] { return known }
    let cutoff = Int((32 * min(1, max(0, rendered.inkAlpha))).rounded())
    let middle = IconGlyph.inkPixels(rendered.image, cutoff: cutoff).map { CGPoint(x: $0.midX / rendered.scale, y: $0.midY / rendered.scale) }
      ?? CGPoint(x: rendered.size.width / 2, y: rendered.size.height / 2)
    inkMiddles[key] = middle
    return middle
  }

  private static var spoken: [String: (isSymbol: Bool, name: String?)] = [:]

  /// Whether `name` is an SF Symbol, and what VoiceOver calls it (its description: "Search", "Forward"); not a symbol
  /// (an emoji, a letter), or one with no description: nil. Looked up once per name.
  static func spokenName(_ name: String) -> (isSymbol: Bool, name: String?) {
    if let known = spoken[name] { return known }
    // Dew's own pin (`DewSymbol.pin`…) is the system's pin turned: VoiceOver says the system symbol's name ("Pin").
    if name.hasPrefix("dew."), DewSymbol(rawValue: name) != nil { return spokenName(String(name.dropFirst(4))) }
    let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
    let found = (isSymbol: image != nil, name: image?.accessibilityDescription.map(titleCased))
    spoken[name] = found
    return found
  }

  /// A symbol's description with each word capitalised: AppKit says "split view horizontally left", "report", "link";
  /// this gives "Split View Horizontally Left", "Report", "Link". A name SwiftUI gave a symbol of
  /// its own ("Paste" for doc.on.clipboard) isn't carried.
  static func titleCased(_ text: String) -> String {
    var out = ""
    var upper = true
    for character in text {
      out += upper ? character.uppercased() : String(character)
      upper = character == " " || character == "-"
    }
    return out
  }

  /// `name` at `pointSize` in `color`, resolved in `appearance`; nil for an unknown symbol.
  static func image(_ name: String, pointSize: CGFloat, weight: NSFont.Weight = .regular, color: NSColor,
                    appearance: NSAppearance, scale: CGFloat) -> Rendered? {
    let launchTally = LaunchTally.begin()
    defer { LaunchTally.end("symbols.image", launchTally) }
    // Dew Agent's icon: the picked app icon's mark in its own colours, never tinted (`DewMark.drawsMark`).
    if DewMark.drawsMark(name) {
      let side = DewMark.side(forPointSize: pointSize)
      guard let mark = DewMarkImage.image(points: side, appearance: appearance, scale: scale) else { return nil }
      return Rendered(image: mark, size: CGSize(width: side, height: side), scale: scale, isPicture: true)
    }
    var resolved = color
    appearance.performAsCurrentDrawingAppearance { resolved = color.usingColorSpace(.extendedSRGB) ?? color }
    let key = Key(name: name, pointSize: pointSize, weight: weight.rawValue,
                  color: "\(resolved.redComponent),\(resolved.greenComponent),\(resolved.blueComponent),\(resolved.alphaComponent)",
                  scale: scale)
    if let cached = cache[key] { return cached }
    // Monochrome: one colour over the whole glyph, its cut-outs left clear (a one-colour palette painted every layer:
    // `questionmark.circle.fill` came out a plain disc with no "?").
    let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight, scale: .medium)
    // An SF Symbol, else one of Dew's own (`DewSymbol`, DewCore's catalog: Dew Agent's sparkle).
    guard let symbol = (NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? DewImage.nsImage(named: name))?
      .withSymbolConfiguration(config) else { return nil }
    symbol.isTemplate = true
    let size = symbol.size
    // The bitmap is whole pixels, the symbol drawn in it at the screen's scale from its bottom left, and its size (what a
    // layer is sized to) is those pixels. Where AppKit's size isn't whole pixels (a fractional point size, as the
    // stoplights' glyph drawn at 12 × its fit), a bitmap made to fill its whole pixels and then shown at the fractional
    // size was resampled twice.
    let pixels = CGSize(width: (size.width * scale).rounded(.up), height: (size.height * scale).rounded(.up))
    let pixelSize = CGSize(width: pixels.width / scale, height: pixels.height / scale)
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(pixels.width), pixelsHigh: Int(pixels.height),
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    rep.size = pixelSize
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    appearance.performAsCurrentDrawingAppearance {
      // The template's coverage at the colour's alpha, then the colour over it (`Tint`).
      Tint.draw(symbol, in: CGRect(origin: .zero, size: size), color: resolved)
    }
    NSGraphicsContext.restoreGraphicsState()
    guard let cg = rep.cgImage else { return nil }
    let rendered = Rendered(image: cg, size: pixelSize, scale: scale, inkAlpha: resolved.alphaComponent)
    cache[key] = rendered
    return rendered
  }
}

/// The app's E2E click targets and UI anchors (UIAnchors.swift's registry, which the specs and Help's guides read): a
/// view registers under its id.
@MainActor
enum ViewAnchors {
  /// Tags `view` under `id` while it's in a window, for E2E tests only (under `--e2e`, not a perf run's
  /// `--e2e-frames=off`).
  ///
  /// A view tagged again from the same place with another id drops the id it had from there: a reused row (a divider
  /// shown for another one, a send button that became Stop) no longer reports its old id. Ids it got from other places
  /// stay (a view can carry two), and so do ids from the same place in the same run-loop turn (a loop giving one view
  /// several ids).
  ///
  /// An id Help's guides may point at (`UIAnchors.catalogue`): tagged under one, the view is tagged in every build, as
  /// `anchor` does.
  ///
  /// A setup button keeps the id in every build as its `focusKey`: a list made again gives the focus to the new view
  /// with the same id.
  static func tag(_ view: NSView, _ id: String, fileID: StaticString = #fileID, line: UInt = #line) {
    (view as? SetupButton)?.focusKey = id
    guard isAnchor(id) ? UIAnchors.enabled : UIAnchors.underE2E else { return }
    place(view, id, site: "\(fileID):\(line)")
  }

  /// The catalogue's ids and its patterns' fixed parts, read once.
  private static let catalogued: (ids: Set<String>, prefixes: [String]) = {
    let entries = UIAnchors.catalogue
    return (Set(entries.filter { !$0.isPattern }.map(\.id)), entries.filter(\.isPattern).map(\.prefix))
  }()

  /// `settings.<key>` for a Settings row titled `title` (`UIAnchors.settingPlaces`' label, or an AI feature's switch
  /// that syncs, `when: feature.syncs`). "Search from any app" carries its keys in its title ("… with ⌥Space"). A row
  /// with no setting of its own that Settings' search jumps to (Default browser, Site Search, App icon, Folders…) is
  /// `preferences.find.<id>`, by the same titles.
  static func settingAnchor(forRowTitle title: String) -> String? {
    if let key = settingTitles[title] { return "settings.\(key)" }
    if title.hasPrefix("Search from anywhere") { return "settings.search-from-any-app" }
    return SettingsSearch.rowAnchor(forTitle: title).map { "preferences.find.\($0)" }
  }

  private static let settingTitles: [String: String] = {
    var byTitle: [String: String] = [:]
    for (key, place) in UIAnchors.settingPlaces where place.category != nil { byTitle[place.label] = key }
    for feature in AIFeature.synced { byTitle[feature.title] = feature.settingKey }
    return byTitle
  }()

  /// `id` is one Help's guides may point at (`UIAnchors.Entry.matches`).
  static func isAnchor(_ id: String) -> Bool {
    catalogued.ids.contains(id) || catalogued.prefixes.contains { id.hasPrefix($0) && id.count > $0.count }
  }

  /// Tags `view` under `id` in every build (`.uiAnchor`: what Help's guides may point at, `UIAnchors.catalogue`); none with
  /// `--ui-anchors=off`. Ids, reuse and places as `tag`'s.
  static func anchor(_ view: NSView, _ id: String, fileID: StaticString = #fileID, line: UInt = #line) {
    guard UIAnchors.enabled else { return }
    place(view, id, site: "\(fileID):\(line)")
  }

  /// `anchor` only while `shown` (`.uiAnchor(_:when:)`: a row's buttons, on the row in front or under the pointer), so a
  /// long list doesn't carry a probe per row; not shown, this place's probe goes.
  static func anchor(_ view: NSView, _ id: String, when shown: Bool, fileID: StaticString = #fileID, line: UInt = #line) {
    let site = "\(fileID):\(line)"
    guard UIAnchors.enabled, shown else {
      for case let probe as Probe in view.subviews where probe.site == site { probe.removeFromSuperview() }
      return
    }
    place(view, id, site: site)
  }

  private static func place(_ view: NSView, _ id: String, site: String) {
    let now = turn
    var has = false
    for case let probe as Probe in view.subviews {
      if probe.id == id {
        has = true
        if probe.site == site { probe.turn = now }
      } else if probe.site == site, probe.turn != now {
        probe.removeFromSuperview()
      }
    }
    // Tagging again under the same id keeps one probe.
    if has { return }
    let probe = Probe(id: id, site: site, turn: now)
    probe.frame = view.bounds
    probe.autoresizingMask = [.width, .height]
    view.addSubview(probe)
  }

  /// Takes every tag off `view` (what it marked isn't shown any more).
  static func untag(_ view: NSView) {
    for probe in view.subviews where probe is Probe { probe.removeFromSuperview() }
  }

  /// Takes the tag `id` off `view`, keeping its others (a row's button that is also a Help anchor).
  static func untag(_ view: NSView, id: String) {
    for case let probe as Probe in view.subviews where probe.id == id { probe.removeFromSuperview() }
  }

  /// The run-loop turn tags are made in: it moves on once the turn that tagged ends.
  private static var currentTurn = 0
  private static var turnEnding = false
  private static var turn: Int {
    if !turnEnding {
      turnEnding = true
      DispatchQueue.main.async {
        currentTurn += 1
        turnEnding = false
      }
    }
    return currentTurn
  }

  private final class Probe: NSView {
    let id: String
    /// Where it was tagged from and in which turn (`tag`).
    let site: String
    var turn: Int
    init(id: String, site: String, turn: Int) {
      self.id = id
      self.site = site
      self.turn = turn
      super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    nonisolated(unsafe) private var sizeObserver: NSObjectProtocol?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window != nil { UIAnchors.register(self, id: id) } else { UIAnchors.unregister(self, id: id) }
    }

    /// Its view's whole bounds, always: an NSScrollView tiles its own subviews and never resizes others by their
    /// autoresizing mask, so a probe on one (the Workspaces sheet's strip, a Settings page's `preferences.<page>.list`)
    /// stayed as wide as the view was when tagged, or zero, and was never found.
    override func viewDidMoveToSuperview() {
      super.viewDidMoveToSuperview()
      if let sizeObserver { NotificationCenter.default.removeObserver(sizeObserver) }
      sizeObserver = nil
      guard let host = superview else { return }
      frame = host.bounds
      host.postsFrameChangedNotifications = true
      sizeObserver = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: host,
                                                            queue: .main) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, let host = self.superview, self.frame != host.bounds else { return }
          self.frame = host.bounds
        }
      }
    }

    deinit {
      if let sizeObserver { NotificationCenter.default.removeObserver(sizeObserver) }
    }
  }
}

extension NSImage {
  /// An SF Symbol by name, else one of Dew's own symbols (`DewSymbol`, DewCore's catalog: the diagonal pin), for code that
  /// takes a symbol's name and draws it itself (menus, Settings' shortcut rows, `IconGlyph`).
  static func symbol(named name: String) -> NSImage? {
    NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? DewImage.nsImage(named: name)
  }
}
