import AppKit
import DewCore

/// A top bar button (ButtonStyles.swift's `TopBarButtonStyle`, in AppKit): an SF Symbol at 16 pt in the band's icon ink
/// (secondary, or primary on a band the secondary ink doesn't read on: `ToolbarInk.strong`), 28 pt tall, at most 35 pt
/// wide (its glyph plus 5 pt each side), clipped to a 5 pt corner. Hovered, the glyph grows to 1.2× on SwiftUI's
/// `interactiveSpring()`; disabled, it's at half opacity.
@MainActor
final class TwinTopBarButton: NSView {
  var action: (() -> Void)?
  var isEnabled = true { didSet { updateLook(animated: false) } }
  /// The band's ink (nil: off the band, the secondary ink).
  var ink: ToolbarInk? { didSet { if ink != oldValue { updateLook(animated: false) } } }
  var symbol: String { didSet { if symbol != oldValue { updateImage() } } }

  private let glyph = CALayer()
  private var glyphSize = CGSize(width: 16, height: 16)
  private var hovering = false
  private var tracking: NSTrackingArea?

  init(symbol: String, identifier: String, action: (() -> Void)? = nil) {
    self.symbol = symbol
    self.action = action
    super.init(frame: NSRect(x: 0, y: 0, width: Metrics.topBarButtonMaxWidth, height: Metrics.topBarButtonHeight))
    wantsLayer = true
    layer?.cornerRadius = Metrics.topBarButtonCornerRadius
    layer?.cornerCurve = .continuous
    layer?.masksToBounds = true
    glyph.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(glyph)
    setAccessibilityIdentifier(identifier)
    setAccessibilityRole(.button)
    updateImage()
    E2EViewFramesTwin.tag(self, identifier)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// Its width: the glyph's plus 5 pt on each side, at most 35 pt.
  override var intrinsicContentSize: NSSize {
    let width = min(Metrics.topBarButtonMaxWidth, glyphSize.width + 10)
    return NSSize(width: width, height: Metrics.topBarButtonHeight)
  }

  private func updateImage() {
    updateLook(animated: false)
    invalidateIntrinsicContentSize()
    needsLayout = true
  }

  /// The glyph, drawn in the ink resolved in this view's appearance (a layer's contents don't follow it by themselves).
  private func updateLook(animated: Bool) {
    let ink: NSColor = self.ink?.strong == true ? .labelColor : .secondaryLabelColor
    if let image = TwinSymbols.image(symbol, pointSize: Metrics.topBarSymbolSize, color: ink, appearance: effectiveAppearance,
                                     scale: window?.backingScaleFactor ?? 2) {
      glyph.contents = image.image
      glyph.contentsScale = image.scale
      glyphSize = image.size
    }
    alphaValue = isEnabled ? 1 : StandardButtonMetrics.disabledOpacity
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateLook(animated: false)
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    updateLook(animated: false)
  }

  override func layout() {
    super.layout()
    // Centred; it scales about its centre.
    glyph.bounds = CGRect(origin: .zero, size: glyphSize)
    glyph.position = CGPoint(x: bounds.midX, y: bounds.midY)
  }

  // MARK: Hover and click

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  override func mouseEntered(with event: NSEvent) { setHovering(true) }
  override func mouseExited(with event: NSEvent) { setHovering(false) }

  private func setHovering(_ on: Bool) {
    let grown = on && isEnabled
    guard grown != hovering else { return }
    hovering = grown
    let scale: CGFloat = grown ? 1.2 : 1
    TwinLayerMotion.set(glyph, "transform.scale", to: scale, animation: AnimationPolicy.app(.interactiveSpring()))
  }

  override func mouseDown(with event: NSEvent) {}

  override func mouseUp(with event: NSEvent) {
    guard isEnabled, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
    action?()
  }

  override func accessibilityPerformPress() -> Bool {
    guard isEnabled else { return false }
    action?()
    return true
  }
}

/// `StandardButtonStyle.disabledOpacity`, without SwiftUI.
enum StandardButtonMetrics {
  static let disabledOpacity: CGFloat = 0.5
}
