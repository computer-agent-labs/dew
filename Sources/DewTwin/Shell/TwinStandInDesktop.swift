import AppKit
import DewCore

/// The fixed stand-in for the desktop under the glass frame in snapshots and tests (DevTools/UIScenarios+SwiftUI.swift's
/// `StandInDesktopView`, on Core Animation): a diagonal blue → yellow → green → red gradient, top left to bottom right,
/// with 30 pt white stripes at 55 % every 120 pt from the left edge. Inside the window, under the glass, only while
/// `AppState.showsStandInDesktop`.
@MainActor
final class TwinStandInDesktop: NSView {
  /// Drawn by Core Graphics in points, as SwiftUI's `LinearGradient` is: its lines of one colour square to the diagonal on
  /// the screen. A `CAGradientLayer` squares them in its unit space, which on a wide window turned the bottom-left corner
  /// green where today's is yellow.
  private let gradient = TwinStillLayer()
  /// The four stops, sRGB components (today's `StandInDesktopView`).
  private static let stops: [[Double]] = [[0.12, 0.44, 0.85], [0.95, 0.69, 0.20], [0.17, 0.71, 0.45], [0.91, 0.25, 0.18]]
  private var stripes: [CALayer] = []
  /// The main window's root (RootView's, which ignores the safe area) reaches up through the title bar; the mini-window's
  /// and the setup snapshots' are laid over their own bounds (not measured there).
  var reachesTitleBar = false { didSet { if reachesTitleBar != oldValue { needsLayout = true } } }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    gradient.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull()]
    layer?.addSublayer(gradient)
    layer?.masksToBounds = true
    for _ in 0..<40 {
      let stripe = TwinStillLayer()
      stripe.backgroundColor = NSColor.white.withAlphaComponent(0.55).cgColor
      stripe.actions = ["bounds": NSNull(), "position": NSNull()]
      layer?.addSublayer(stripe)
      stripes.append(stripe)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func layout() {
    super.layout()
    // Today's view sits in RootView's root, which ignores the safe area: its box reaches the title bar's height above the
    // window's top (seen in today's layer tree: the gradient layer at (0, -24, 1200, 704) in a 1200 x 680
    // window), so the gradient runs corner to corner of that taller box and the window shows it from 24 pt down (
    // laid over the window alone, the diagonal's colours landed up to 16 levels off).
    let reach = reachesTitleBar ? titleBarReach : 0
    let box = CGRect(x: 0, y: -reach, width: bounds.width, height: bounds.height + reach)
    if gradient.frame != box || gradient.contents == nil {
      gradient.frame = box
      gradient.contents = Self.image(size: box.size, scale: window?.backingScaleFactor ?? 2)
      gradient.contentsScale = window?.backingScaleFactor ?? 2
    }
    for (index, stripe) in stripes.enumerated() {
      stripe.frame = CGRect(x: CGFloat(index) * 120, y: 0, width: 30, height: bounds.height)
    }
  }

  /// The title bar's height (the safe area today's root extends into), 0 outside a window. `contentLayoutRect` is in the
  /// window's own space (y up), as the content view's bounds are under a full-size one.
  private var titleBarReach: CGFloat {
    guard let window, let content = window.contentView else { return 0 }
    return max(0, content.bounds.height - window.contentLayoutRect.maxY).rounded()
  }

  /// Top left to bottom right in points. SwiftUI's `LinearGradient` blends its stops in Oklab, not in sRGB: blended in
  /// sRGB the twin's colours drifted from today's along the diagonal, by up to 8 levels at the window's side margins
  /// (ui/liquid glass's margin check). So the stops are blended in Oklab here
  /// and handed to Core Graphics as sRGB stops close enough that its straight lines between them don't show.
  private static let oklabStops: (colors: [CGColor], locations: [CGFloat]) = {
    func toLinear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    func toSRGB(_ c: Double) -> Double { let c = min(max(c, 0), 1); return c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055 }
    func lab(_ c: [Double]) -> [Double] {
      let r = toLinear(c[0]), g = toLinear(c[1]), b = toLinear(c[2])
      let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
      let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
      let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
      return [0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s, 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
              0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s]
    }
    func srgb(_ o: [Double]) -> [Double] {
      let l = pow(o[0] + 0.3963377774 * o[1] + 0.2158037573 * o[2], 3)
      let m = pow(o[0] - 0.1055613458 * o[1] - 0.0638541728 * o[2], 3)
      let s = pow(o[0] - 0.0894841775 * o[1] - 1.2914855480 * o[2], 3)
      return [toSRGB(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s), toSRGB(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
              toSRGB(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s)]
    }
    let steps = 32
    var colors: [CGColor] = [], locations: [CGFloat] = []
    for segment in 0..<(stops.count - 1) {
      let a = lab(stops[segment]), b = lab(stops[segment + 1])
      for step in (segment == 0 ? 0 : 1)...steps {
        let f = Double(step) / Double(steps)
        let c = srgb((0..<3).map { a[$0] + (b[$0] - a[$0]) * f })
        colors.append(CGColor(srgbRed: c[0], green: c[1], blue: c[2], alpha: 1))
        locations.append(CGFloat((Double(segment) + f) / Double(stops.count - 1)))
      }
    }
    return (colors, locations)
  }()

  private static func image(size: CGSize, scale: CGFloat) -> CGImage? {
    guard size.width > 0, size.height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
          let gradient = CGGradient(colorsSpace: space, colors: oklabStops.colors as CFArray, locations: oklabStops.locations),
          let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.scaleBy(x: scale, y: scale)
    // Bitmap y runs up: the top left is (0, height).
    context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: size.height), end: CGPoint(x: size.width, y: 0),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    return context.makeImage()
  }
}
