import AppKit
import DewCore

/// The right panel's header, as Ask Dew's and Downloads' share it: the title's font, its two rows, and the icon buttons'
/// height beside the title (`DewAgentBackButton` for ‹ Back).
@MainActor
enum SidePanelHeader {
  /// The right panel's header title (Ask Dew's list, Downloads): 17 pt bold, at the person's Text size.
  static var titleFont: NSFont { DewType.font(17, weight: .bold) }
  /// A header title label in `titleFont`, again at each Text size.
  static func trackTitle(_ label: NSControl) { DewType.track(label, 17, weight: .bold) }

  /// The header's two rows, a ZStack's two children, the shorter centred on the taller: the title's (`titleTop` down,
  /// then its line and 5 pt) and the buttons' (5 pt over Back, on its baseline; an icon button beside the title sits 3 pt
  /// into the room under it). The header's height, and the buttons' row's and the title's tops, from the header's top.
  /// `icons`: the tallest icon button beside the title (0 with none).
  static func headerRows(titleTop: CGFloat, titleLine: CGFloat, back: CGFloat, icons: CGFloat)
    -> (height: CGFloat, buttonsTop: CGFloat, titleTop: CGFloat) {
    let titleRow = titleTop + titleLine + 5
    let buttonsRow = 5 + max(back, icons - 3) + 3
    let height = max(titleRow, buttonsRow)
    return (height, (height - buttonsRow) / 2 + 5, (height - titleRow) / 2 + titleTop)
  }

  /// Ask Dew's list's own icon buttons beside the title, All chats and the gear: made here so another right panel's header
  /// (Downloads) can take their height and put its Back where that one's is.
  static func allChatsButton() -> BasicButton { BasicButton(symbol: "bubble.left.and.bubble.right", pointSize: 15, weight: .medium) }
  static func gearButton() -> BasicButton { BasicButton(symbol: "gearshape", pointSize: 15, weight: .medium) }
  static let listIconsHeight = max(allChatsButton().fittingSize.height, gearButton().fittingSize.height)
}

/// "‹ Back" (`.buttonStyle(.basic)`): the chevron and the word at the body size, 3 pt apart.
@MainActor
final class DewAgentBackButton: NSView {
  /// To VoiceOver as a button: enabled, its words its name, not elements of their own.
  override func isAccessibilityEnabled() -> Bool { true }
  override func accessibilityChildren() -> [Any]? { AccessibilityFixes.withoutTexts(super.accessibilityChildren() ?? []) }
  override func accessibilityPerformPress() -> Bool { action?(); return true }
  private let chevron = StillLayer()
  private let label = Label(labelWithString: "Back")
  var action: (() -> Void)?
  private var hovering = false
  private var tracking: NSTrackingArea?

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.opacity = 0.7
    chevron.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(chevron)
    DewType.track(label, 13)
    addSubview(label)
    setAccessibilityRole(.button)
    Pointer.button(self)
    setAccessibilityElement(true)
    setAccessibilityLabel("Back")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  /// The first click into a window that isn't key goes back (`BasicButton`'s note).
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  private var glyph: SymbolImages.Rendered? {
    SymbolImages.image("chevron.left", pointSize: DewType.icon(13), color: .labelColor, appearance: effectiveAppearance, scale: window?.backingScaleFactor ?? 2)
  }

  override var fittingSize: NSSize {
    let ls = label.intrinsicContentSize
    let g = glyph?.size ?? .zero
    return NSSize(width: g.width + 3 + ls.width - 4, height: max(ls.height, g.height))
  }

  /// The middle of its words' capitals from its top, as laid out: a title beside it centres on the same line.
  var capitalsMiddle: CGFloat {
    let baseline = (fittingSize.height - label.intrinsicContentSize.height) / 2 + label.firstBaselineOffsetFromTop
    return baseline - (label.font?.capHeight ?? 0) / 2
  }

  // Its chevron is drawn for the appearance in `layout()`: a light/dark switch draws it again.
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  override func layout() {
    super.layout()
    if let g = glyph {
      chevron.contents = g.image
      chevron.contentsScale = g.scale
      chevron.frame = CGRect(x: 0, y: (bounds.height - g.size.height) / 2, width: g.size.width, height: g.size.height)
    }
    label.textColor = .labelColor
    let ls = label.intrinsicContentSize
    label.frame = CGRect(x: chevron.frame.maxX + 3 - 2, y: (bounds.height - ls.height) / 2, width: ls.width, height: ls.height)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: none — the hover look
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  private func fade(_ value: CGFloat) { LayerMotion.set(layer!, "opacity", to: value, animation: AnimationPolicy.app(.interactiveSpring())) }
  // Pointer action: none — the hover look
  override func mouseEntered(with event: NSEvent) { guard !isInLeavingSideCard else { return }; hovering = true; fade(0.9) }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) { hovering = false; fade(0.7) }
  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) { fade(1) }
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    fade(hovering ? 0.9 : 0.7)
    if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
  }
}
