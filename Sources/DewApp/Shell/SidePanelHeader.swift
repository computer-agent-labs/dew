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

  /// The middle of `title`'s capitals (its first line's), down from the same top as `titleTop`: the line a Back, an icon
  /// or words beside it centre on (design rule S6: one line through the middle of the words also cuts through the middle
  /// of what sits beside them).
  static func centreLine(of title: NSTextField, titleTop: CGFloat) -> CGFloat {
    titleTop + title.firstBaselineOffsetFromTop - (title.font ?? titleFont).capHeight / 2
  }

  /// The top for a control whose own middle sits `middle` down from its top, so that middle is on `line`, on a pixel.
  static func top(middle: CGFloat, on line: CGFloat, scale: CGFloat) -> CGFloat {
    Pixel.round(line - middle, scale: scale)
  }

  // Design exception K25: Ask Dew keeps Close in the former Back slot on the left, across from the chat actions.
  static func chatCloseFrame(in inner: CGRect, on line: CGFloat, scale: CGFloat) -> CGRect {
    let side = DewCloseButton.side
    return CGRect(x: inner.minX + 15, y: top(middle: side / 2, on: line, scale: scale), width: side, height: side)
  }

  /// Keep the existing icon row height for Downloads and Extensions.
  static func allChatsButton() -> BasicButton { BasicButton(workspaceGlyph: SpecialWorkspaceGlyphChoice.shared.agents, side: 22) }
  static func gearButton() -> BasicButton { BasicButton(symbol: "gearshape", pointSize: 15, weight: .medium) }
  static let listIconsHeight = max(BasicButton(symbol: "bubble.left.and.bubble.right", pointSize: 15, weight: .medium).fittingSize.height, gearButton().fittingSize.height)
}

/// "‹ Back" (`.buttonStyle(.basic)`): the chevron and the word at the body size, 3 pt apart. `chevronOnly`: the chevron
/// alone, centred in a square as tall as the panel header's icon buttons (`SidePanelHeader.listIconsHeight`), so its
/// target is no smaller than theirs; still "Back" to VoiceOver, and to the pointer with `setTip`.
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
  let chevronOnly: Bool
  private var tip: ToolTip?

  init(chevronOnly: Bool = false) {
    self.chevronOnly = chevronOnly
    super.init(frame: .zero)
    wantsLayer = true
    layer?.opacity = 0.7
    chevron.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(chevron)
    if !chevronOnly {
      DewType.track(label, 13)
      addSubview(label)
    }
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
    let g = glyph?.size ?? .zero
    if chevronOnly {
      let side = max(SidePanelHeader.listIconsHeight, g.width, g.height)
      return NSSize(width: side, height: side)
    }
    let ls = label.intrinsicContentSize
    return NSSize(width: g.width + 3 + ls.width - 4, height: max(ls.height, g.height))
  }

  /// "Back" in Dew's tooltip, as an icon-only control has one (design rule I5).
  func setTip(_ app: AppState, _ text: String) {
    tip = ToolTip(on: self, app: app, text: { text })
  }

  /// Where the chevron goes in a frame of `size`: at the start with the word, else centred on a pixel.
  private func chevronFrame(_ g: SymbolImages.Rendered, in size: NSSize) -> CGRect {
    guard chevronOnly else { return CGRect(x: 0, y: (size.height - g.size.height) / 2, width: g.size.width, height: g.size.height) }
    return CGRect(origin: g.origin(centredIn: CGRect(origin: .zero, size: size), scale: g.scale), size: g.size)
  }

  /// How far in from its frame's leading edge the chevron starts: a header puts the chevron, not the frame, 15 pt in.
  var chevronInset: CGFloat {
    guard let g = glyph else { return 0 }
    return chevronFrame(g, in: fittingSize).minX
  }

  /// The middle it centres on a title by, down from its top at `fittingSize`: its words' capitals', or with the chevron
  /// alone the chevron's ink's.
  var visualMiddle: CGFloat {
    guard chevronOnly else { return capitalsMiddle }
    guard let g = glyph else { return fittingSize.height / 2 }
    let key = "\(g.size.height)|\(g.scale)"
    if let known = Self.chevronInkMiddles[key] { return chevronFrame(g, in: fittingSize).minY + known }
    let middle = WorkspaceRowTitle.inkMiddle(g)
    Self.chevronInkMiddles[key] = middle
    return chevronFrame(g, in: fittingSize).minY + middle
  }

  private static var chevronInkMiddles: [String: CGFloat] = [:]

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
      chevron.frame = chevronFrame(g, in: bounds.size)
    }
    guard !chevronOnly else { return }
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
