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

/// The twin's E2E click targets (E2EViewFrames.swift's registry, which the specs read): an AppKit view registers under
/// the same id SwiftUI's `.e2eFrame(_:)` gives today's control.
@MainActor
enum E2EViewFramesTwin {
  /// Tags `view` under `id` while it's in a window (under `--e2e` only).
  ///
  /// A view tagged again from the same place with another id drops the id it had from there, as today's `.e2eFrame`
  /// unregisters a reused view's old id (`updateNSView`): a reused row (a divider shown for another one, a send button
  /// that became Stop) no longer reports its old id. Ids it got from other places stay (a view can carry two), and so do
  /// ids from the same place in the same run-loop turn (a loop giving one view several ids).
  static func tag(_ view: NSView, _ id: String, fileID: StaticString = #fileID, line: UInt = #line) {
    guard E2EViewFrames.enabled else { return }
    let site = "\(fileID):\(line)"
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
      if window != nil { E2EViewFrames.register(self, id: id) } else { E2EViewFrames.unregister(self, id: id) }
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
