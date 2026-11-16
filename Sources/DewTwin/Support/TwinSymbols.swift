import AppKit
import DewCore

/// SF Symbols as layer contents (SwiftUI's `Image(systemName:)` with `.font(.system(size:weight:))` and a foreground
/// style): rendered once per symbol, size, weight, colour, appearance and scale.
@MainActor
enum TwinSymbols {
  struct Rendered {
    let image: CGImage
    let size: CGSize
    let scale: CGFloat
  }

  private struct Key: Hashable {
    var name: String
    var pointSize: CGFloat
    var weight: CGFloat
    var color: String
    var scale: CGFloat
  }

  private static var cache: [Key: Rendered] = [:]

  private static var spoken: [String: (isSymbol: Bool, name: String?)] = [:]

  /// Whether `name` is an SF Symbol, and what VoiceOver calls it (SwiftUI's `Image(systemName:)` reads as its description:
  /// "Search", "Forward"); not a symbol (an emoji, a letter), or one with no description: nil. Looked up once per name.
  static func spokenName(_ name: String) -> (isSymbol: Bool, name: String?) {
    if let known = spoken[name] { return known }
    let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
    let found = (isSymbol: image != nil, name: image?.accessibilityDescription.map(titleCased))
    spoken[name] = found
    return found
  }

  /// A symbol's description with each word capitalised, as SwiftUI's `Image(systemName:)` speaks it: AppKit says "split
  /// view horizontally left", "report", "link", SwiftUI "Split View Horizontally Left", "Report", "Link" (axdump at
  /// 16011266d). A name SwiftUI has of its own ("Paste" for doc.on.clipboard) still differs.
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
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("symbols.image", launchTally) }
    var resolved = color
    appearance.performAsCurrentDrawingAppearance { resolved = color.usingColorSpace(.extendedSRGB) ?? color }
    let key = Key(name: name, pointSize: pointSize, weight: weight.rawValue,
                  color: "\(resolved.redComponent),\(resolved.greenComponent),\(resolved.blueComponent),\(resolved.alphaComponent)",
                  scale: scale)
    if let cached = cache[key] { return cached }
    // Monochrome, as SwiftUI's `foregroundColor` draws a symbol: one colour over the whole glyph, its cut-outs left clear
    // (a one-colour palette painted every layer: `questionmark.circle.fill` came out a plain disc with no "?").
    let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight, scale: .medium)
    // An SF Symbol, else one of Dew's own (`DewSymbol`, DewCore's catalog: Dew Agent's sparkle).
    guard let symbol = (NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? DewImage.nsImage(named: name))?
      .withSymbolConfiguration(config) else {
      return nil
    }
    symbol.isTemplate = true
    let size = symbol.size
    let pixels = CGSize(width: (size.width * scale).rounded(.up), height: (size.height * scale).rounded(.up))
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(pixels.width), pixelsHigh: Int(pixels.height),
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    rep.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    appearance.performAsCurrentDrawingAppearance {
      // The template's coverage at the colour's alpha, then the colour over it (`TwinTint`).
      TwinTint.draw(symbol, in: CGRect(origin: .zero, size: size), color: resolved)
    }
    NSGraphicsContext.restoreGraphicsState()
    guard let cg = rep.cgImage else { return nil }
    let rendered = Rendered(image: cg, size: size, scale: scale)
    cache[key] = rendered
    return rendered
  }
}

/// The twin's E2E click targets and UI anchors (UIAnchors.swift's registry, which the specs and Help's guides read): an
/// AppKit view registers under the same id SwiftUI's `.e2eFrame(_:)` or `.uiAnchor(_:)` gives today's control.
@MainActor
enum E2EViewFramesTwin {
  /// Tags `view` under `id` while it's in a window, for E2E tests only (`.e2eFrame`: under `--e2e`, not a perf run's
  /// `--e2e-frames=off`).
  ///
  /// A view tagged again from the same place with another id drops the id it had from there, as today's `.e2eFrame`
  /// unregisters a reused view's old id (`updateNSView`): a reused row (a divider shown for another one, a send button
  /// that became Stop) no longer reports its old id. Ids it got from other places stay (a view can carry two), and so do
  /// ids from the same place in the same run-loop turn (a loop giving one view several ids).
  ///
  /// An id Help's guides may point at (`UIAnchors.catalogue`) is a `.uiAnchor` in today's app (UIAnchorCatalogueTests
  /// checks the two sets are the same): tagged under one, the view is tagged in every build, as `anchor` does.
  static func tag(_ view: NSView, _ id: String, fileID: StaticString = #fileID, line: UInt = #line) {
    guard isAnchor(id) ? UIAnchors.enabled : UIAnchors.underE2E else { return }
    place(view, id, site: "\(fileID):\(line)")
  }

  /// The catalogue's ids and its patterns' fixed parts, read once.
  private static let catalogued: (ids: Set<String>, prefixes: [String]) = {
    let entries = UIAnchors.catalogue
    return (Set(entries.filter { !$0.isPattern }.map(\.id)), entries.filter(\.isPattern).map(\.prefix))
  }()

  /// `settings.<key>` for a Settings row titled `title`: today's `.uiAnchor("settings.<key>")` on that row
  /// (`UIAnchors.settingPlaces`' label, or an AI feature's switch that syncs, `when: feature.syncs`). "Search from any
  /// app" carries its keys in its title ("… with ⌥Space").
  static func settingAnchor(forRowTitle title: String) -> String? {
    if let key = settingTitles[title] { return "settings.\(key)" }
    return title.hasPrefix("Search from any app") ? "settings.search-from-any-app" : nil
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
