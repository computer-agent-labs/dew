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
  private static let colors = [NSColor(srgbRed: 0.12, green: 0.44, blue: 0.85, alpha: 1), NSColor(srgbRed: 0.95, green: 0.69, blue: 0.20, alpha: 1),
                               NSColor(srgbRed: 0.17, green: 0.71, blue: 0.45, alpha: 1), NSColor(srgbRed: 0.91, green: 0.25, blue: 0.18, alpha: 1)]
  private var stripes: [CALayer] = []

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
    if gradient.frame != bounds || gradient.contents == nil {
      gradient.frame = bounds
      gradient.contents = Self.image(size: bounds.size, scale: window?.backingScaleFactor ?? 2)
      gradient.contentsScale = window?.backingScaleFactor ?? 2
    }
    for (index, stripe) in stripes.enumerated() {
      stripe.frame = CGRect(x: CGFloat(index) * 120, y: 0, width: 30, height: bounds.height)
    }
  }

  /// Top left to bottom right in points, in sRGB.
  private static func image(size: CGSize, scale: CGFloat) -> CGImage? {
    guard size.width > 0, size.height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
          let gradient = CGGradient(colorsSpace: space, colors: colors.map(\.cgColor) as CFArray, locations: [0, 1.0 / 3, 2.0 / 3, 1]),
          let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.scaleBy(x: scale, y: scale)
    // Bitmap y runs up: the top left is (0, height).
    context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: size.height), end: CGPoint(x: size.width, y: 0),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    return context.makeImage()
  }
}
