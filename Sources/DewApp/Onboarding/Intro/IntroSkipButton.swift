import AppKit
import DewCore

/// The intro's Skip intro, at the bottom right of the screen over the glass: it goes to the welcome, as Escape does
/// (`SignInIntro.skipToWelcome`). It comes in as the screen darkens and is gone before Get started comes
/// (`IntroFrame.skip`). The intro's own art, the same in light and dark: white words (14 pt semibold) and a quieter
/// "esc" 8 pt after them (13 pt medium) on a dark see-through plate, 40 tall as Get started, r8, 40 pt from the
/// screen's edges; the plate darkens under the pointer, and pressed it gives as Get started does. In a window of its
/// own (`window(on:level:)`), so the glass and the card are drawn as they were.
// Design exception P4: the intro's one control before the welcome; the glass and the card are untouched.
@MainActor
final class IntroSkipButton: NSView {
  static let title = "Skip intro"
  private static let height: CGFloat = 40
  private static let sidePadding: CGFloat = 16
  /// From the screen's right and bottom edges.
  private static let inset: CGFloat = 40
  // text-size: intro
  private static let font = NSFont.systemFont(ofSize: 14, weight: .semibold)
  /// Its shortcut, as on Dew's other buttons: plain, after the words.
  private static let key = KeyGlyph.symbol(for: "escape")
  // text-size: intro
  private static let keyFont = NSFont.systemFont(ofSize: 13, weight: .medium)
  private static let keyGap: CGFloat = 8

  private let onPress: () -> Void
  private let fill = StillShapeLayer()
  private let label = StillLayer()
  private let keyLabel = StillLayer()
  private var shown = 0.0
  private var hovering = false
  private var pressed = false
  private var tracking: NSTrackingArea?

  private init(size: CGSize, onPress: @escaping () -> Void) {
    self.onPress = onPress
    super.init(frame: CGRect(origin: .zero, size: size))
    wantsLayer = true
    layer?.addSublayer(fill)
    for words in [label, keyLabel] {
      words.contentsGravity = .center
      layer?.addSublayer(words)
    }
    alphaValue = 0
    setAccessibilityElement(false)
    setAccessibilityRole(.button)
    setAccessibilityLabel(Self.title)
    Pointer.button(self) { [weak self] in self?.takesClicks ?? false }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// The button in its window, out of sight, at the bottom right of `screen`. Never the key window: the card keeps the
  /// keys.
  static func window(on screen: NSScreen, level: NSWindow.Level, onPress: @escaping () -> Void) -> (window: NSWindow, button: IntroSkipButton) {
    let words = NSAttributedString(string: title, attributes: [.font: font]).size().width
    let shortcut = NSAttributedString(string: key, attributes: [.font: keyFont]).size().width
    let size = CGSize(width: ceil(words) + keyGap + ceil(shortcut) + 2 * sidePadding, height: height)
    let frame = NSRect(x: screen.frame.maxX - inset - size.width, y: screen.frame.minY + inset, width: size.width, height: size.height)
    let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = false
    window.isReleasedWhenClosed = false
    window.animationBehavior = .none
    window.collectionBehavior = [.stationary, .ignoresCycle, .fullScreenAuxiliary]
    window.level = level
    window.ignoresMouseEvents = true
    let button = IntroSkipButton(size: size, onPress: onPress)
    window.contentView = button
    window.orderFrontRegardless()
    return (window, button)
  }

  /// It takes clicks once it's half in, and till it's half gone.
  var takesClicks: Bool { shown > 0.5 }

  /// How far in it is (`IntroFrame.skip`), on each frame of the intro.
  func show(_ shown: Double) {
    guard shown != self.shown else { return }
    let took = takesClicks
    self.shown = shown
    alphaValue = CGFloat(shown)
    guard takesClicks != took else { return }
    window?.ignoresMouseEvents = !takesClicks
    setAccessibilityElement(takesClicks)
    // Gone from under the pointer: `Pointer.refresh` sets a key window's cursor only, and this window never is.
    if !takesClicks, hovering { NSCursor.arrow.set() }
  }

  override var isFlipped: Bool { true }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let scale = window?.backingScaleFactor ?? 2
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    fill.frame = bounds
    fill.path = Shapes.continuous(bounds, radius: 8)
    fill.fillColor = Self.plate(hovering: hovering)
    // color: the intro's own art, white on its dark plate, the shortcut quieter
    let words = PreviewInk.text(Self.title, font: Self.font, color: .white, appearance: effectiveAppearance, scale: scale)
    // color: the intro's own art, as above
    let shortcut = PreviewInk.text(Self.key, font: Self.keyFont, color: NSColor.white.withAlphaComponent(0.7), appearance: effectiveAppearance, scale: scale)
    if let words, let shortcut {
      // On one baseline.
      let top = (bounds.height - words.size.height) / 2
      place(words, in: label, at: CGPoint(x: Self.sidePadding, y: top), scale: scale)
      place(shortcut, in: keyLabel, at: CGPoint(x: bounds.width - Self.sidePadding - shortcut.size.width,
                                                y: top + Self.font.ascender - Self.keyFont.ascender), scale: scale)
    }
    CATransaction.commit()
  }

  private func place(_ text: PreviewInk.Drawn, in layer: CALayer, at origin: CGPoint, scale: CGFloat) {
    layer.contents = text.image
    layer.contentsScale = text.scale
    layer.frame = Pixel.origin(CGRect(origin: origin, size: text.size), scale: scale)
  }

  private static func plate(hovering: Bool) -> CGColor {
    // color: the intro's own art, its dark plate on the glass
    NSColor.black.withAlphaComponent(hovering ? 0.65 : 0.5).cgColor
  }

  // MARK: The pointer

  /// The first click presses it, whichever window has the keys.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { takesClicks }

  /// VoiceOver's press is its click.
  override func accessibilityPerformPress() -> Bool {
    guard takesClicks else { return false }
    onPress()
    return true
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: none — the hover look
    let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
    addTrackingArea(area)
    tracking = area
  }

  // Pointer action: none — the hover look
  override func mouseEntered(with event: NSEvent) { hover(true) }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) { hover(false) }

  /// As Get started's: 0.15 s, not gated by Enable animations.
  private func hover(_ on: Bool) {
    guard on != hovering else { return }
    hovering = on
    LayerMotion.replace(fill, "fillColor", to: Self.plate(hovering: on), animation: .easeOut(duration: 0.15), gated: false)
  }

  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) {
    guard takesClicks else { return }
    press(true)
  }

  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    guard pressed else { return }
    press(false)
    if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress() }
  }

  /// Pressed: 85 % and 98.5 %, at once (Get started's).
  private func press(_ down: Bool) {
    pressed = down
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for part in [fill, label, keyLabel] as [CALayer] {
      part.opacity = down ? 0.85 : 1
      part.setAffineTransform(down ? CGAffineTransform(scaleX: 0.985, y: 0.985) : .identity)
    }
    CATransaction.commit()
  }
}
