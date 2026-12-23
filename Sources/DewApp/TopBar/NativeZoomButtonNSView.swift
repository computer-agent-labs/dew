import AppKit
import DewCore

/// The stoplights' hovered glyphs (×, −, the full-screen arrows): dark ink over each light, as macOS's own stoplights
/// draw them, so they read on every accent. They were the light's color at 50 % multiplied over it, which a light
/// accent (fig) all but hid.
/// Each is as big in its light as macOS's own (measured on macOS 27) and in its exact middle on every screen.
@MainActor
enum StoplightGlyph {
  static let ink = NSColor.black.withAlphaComponent(0.6)  // color: macOS's own stoplight glyphs

  /// How much of the light's width the glyph's ink takes: in macOS's own 14 pt lights the × is 7 pt wide, the − 8 and the
  /// zoom arrows 6.
  private static func share(_ symbol: String) -> CGFloat {
    switch symbol {
    case "multiply": 1.0 / 2
    case "minus": 4.0 / 7
    default: 3.0 / 7
    }
  }

  private static var cache: [String: CGImage] = [:]

  /// `symbol` in a light `diameter` points across, at `scale` pixels a point: a picture the light's own size, the middle
  /// of the ink on its middle. AppKit draws a small symbol on whole pixels of its own (at 1x the × came out 7 pixels wide
  /// and the − 11), and no whole-pixel place centers an odd width in a 14 pixel light; so the symbol is drawn large, laid
  /// over the middle and averaged down.
  static func image(_ symbol: String, diameter: CGFloat, appearance: NSAppearance, scale: CGFloat) -> CGImage? {
    let key = "\(symbol)|\(diameter)|\(scale)"
    if let image = cache[key] { return image }
    let side = (diameter * scale).rounded(), detail: CGFloat = 4
    // Cut to where the ink is at least half there, so the soft edge of the large drawing doesn't thin the small one's.
    guard side > 0, let large = SymbolImages.image(symbol, pointSize: 48, weight: .heavy, color: ink, appearance: appearance, scale: 2)?.image,
          let bounds = IconGlyph.inkPixels(large, cutoff: 76), let shape = large.cropping(to: bounds),
          let ctx = CGContext(data: nil, width: Int(side * detail), height: Int(side * detail), bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    let fit = side * share(symbol) / max(bounds.width, bounds.height)
    var size = CGSize(width: bounds.width * fit, height: bounds.height * fit)
    // The straight edges of the − and the arrows on pixels, as many each side of the middle. The ×, all slants, keeps its
    // size: a pixel more or less showed, and its edges are soft anyway.
    if symbol != "multiply" {
      size.width = max(1, (size.width / 2).rounded()) * 2
      size.height = max(1, (size.height / 2).rounded()) * 2
    }
    ctx.scaleBy(x: detail, y: detail)
    ctx.interpolationQuality = .high
    ctx.draw(shape, in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
    guard let image = ctx.makeImage().flatMap({ StoplightGlass.averaged($0, by: Int(detail)) }) else { return nil }
    cache[key] = image
    return image
  }
}

final class NativeZoomButtonNSView: TopBarTrackingNSView {
  /// Transparent parent: the button is still hit-tested, hover-tracked and accessible, but never drawn.
  private let veil = NSView()
  private let button = NSWindow.standardWindowButton(.zoomButton, for: [.titled, .closable, .miniaturizable, .resizable])

  override init(frame: NSRect) {
    super.init(frame: frame)
    veil.alphaValue = 0
    addSubview(veil)
    if let button { veil.addSubview(button) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func layout() {
    super.layout()
    veil.frame = bounds
    button?.frame = veil.bounds
  }

  /// The system's button inside, for tests.
  var systemButton: NSButton? { button }

  /// Set while hidden if the button was enabled: it's disabled then, and enabled again when shown.
  private var disabledWhileHidden = false

  /// Hidden behind a modal (`nativeZoomButtonShown`), and disabled too: the button tracks the pointer itself
  /// (`ThemeWidgetView`), and a disabled one opens no window menu even if that tracking still fires. Shown again, it's
  /// enabled again if it was before.
  func setShown(_ shown: Bool) {
    guard isHidden == shown else { return }
    if shown {
      if disabledWhileHidden { button?.isEnabled = true }
      disabledWhileHidden = false
      isHidden = false
    } else {
      if let button, button.isEnabled {
        button.isEnabled = false
        disabledWhileHidden = true
      }
      isHidden = true
    }
  }

  // Hidden behind a modal (`nativeZoomButtonShown`): the hover ends, and shown again under a still pointer it's reported,
  // as a new button's was when it came into the window.
  override func viewDidHide() {
    super.viewDidHide()
    endHover()
  }

  override func viewDidUnhide() {
    super.viewDidUnhide()
    reportHoverUnderPointer()
  }

  // Pointer action: none — the hidden zoom button's hover look
  override func mouseEntered(with event: NSEvent) {
    guard !isHiddenOrHasHiddenAncestor else { return }
    super.mouseEntered(with: event)
  }
}
