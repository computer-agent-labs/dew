import AppKit
import DewCore

/// `ContentNavigationButton` (Content/Components/ContentNavigationButton.swift, in AppKit), the one
/// button the content area's pages and bars use: an optional symbol (20 × 15, 4 pt before the title) and a 12 pt medium
/// title on one line, 8 pt in (6 in a modal or bar, 10 bloated), in 7 pt continuous corners, centred across its width when
/// it fills its space.
/// - main / main-alt: the accent (the side's), the title in the background colour.
/// - cancel: secondary on the background (a step lighter in a modal); cancel on a colour: secondary on that colour a step
///   lighter.
/// - plain filled: the title in the background colour on the colour (secondary at 30 %).
/// Hovered, a step lighter (secondary at 50 %). Pressed, it shrinks to 98 % on an interactive spring and springs back
/// (response 0.2, damping 0.3) when let go (`ContentBouncyPrimitiveButtonStyle`); a click acts 0.15 s after it's let go
/// (a click before then moves it on).
@MainActor
final class TwinContentNavigationButton: NSView {
  /// The first click into a window that isn't key (or with Dew behind) presses it, as on today's.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  enum Style {
    case main, mainAlt, cancel
    /// `cancel` on a surface of this colour rather than the frame's.
    case cancelOn(NSColor)
    case plainFilled(NSColor)
  }

  private let app: AppState
  var style: Style { didSet { needsLayout = true } }
  private let icon: String?
  private let inModal: Bool
  private let bloated: Bool
  private let label = TwinLabel(labelWithString: "")
  private let glyph = TwinStillLayer()
  var action: (() -> Void)?
  private var hovering = false
  private var tracking: NSTrackingArea?
  private let press = TwinPress(scale: 0.98)
  private var pending: DispatchWorkItem?
  /// The palette's colours it's drawn in, read outside layout (port rule 1); a change lays it out again (it followed the
  /// palette only when something else laid it out).
  private var colours = Colours(accent: .clear, accentAlt: .clear, background: .clear)
  private var observation: TwinObservation?

  private struct Colours: Equatable {
    var accent: NSColor
    var accentAlt: NSColor
    var background: NSColor
  }

  init(app: AppState, title: String, icon: String? = nil, style: Style, inModal: Bool = false, bloated: Bool = false) {
    self.app = app
    self.style = style
    self.icon = icon
    self.inModal = inModal
    self.bloated = bloated
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = 7
    layer?.cornerCurve = .continuous
    label.font = .systemFont(ofSize: 12, weight: .medium)
    label.lineBreakMode = .byTruncatingTail
    label.stringValue = title
    addSubview(label)
    glyph.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(glyph)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityLabel(title)
    TwinPointer.button(self)
    observation = TwinObservation(value: { [weak self] in self?.readColours() }, changed: { [weak self] _ in
      guard let self else { return }
      self.colours = self.readColours()
      self.needsLayout = true
    })
    colours = readColours()
  }

  private func readColours() -> Colours {
    Colours(accent: app.palette.accent, accentAlt: app.palette.accentAlt, background: app.palette.background)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// A button to VoiceOver, named by its words: its title isn't a text of its own (today's `Button`).
  override func accessibilityChildren() -> [Any]? { TwinAccessibility.withoutTexts(super.accessibilityChildren() ?? []) }

  override var isFlipped: Bool { true }

  private var padding: CGFloat { bloated ? 10 : inModal ? 6 : 8 }

  /// Its size not filling its space (the label's intrinsic size carries 2 pt of padding each side).
  override var fittingSize: NSSize {
    let s = label.intrinsicContentSize
    let iconWidth: CGFloat = icon == nil ? 0 : 20 + 4
    let height = max(ceil(s.height), icon == nil ? 0 : 15)
    return NSSize(width: iconWidth + ceil(s.width - 4) + padding * 2, height: height + padding * 2)
  }

  private func colors(appearance: NSAppearance) -> (background: NSColor, text: NSColor) {
    let palette = colours
    let hover: HighlightAmount? = hovering ? .low : nil
    switch style {
    case .main: return (palette.accent.highlighted(hover), palette.background)
    case .mainAlt: return (palette.accentAlt.highlighted(hover), palette.background)
    case .cancel:
      return (inModal ? palette.background.highlighted(.low).highlighted(hover) : palette.background, .secondaryLabelColor)
    case .cancelOn(let color): return (color.highlighted(.low).highlighted(hover), .secondaryLabelColor)
    case .plainFilled(let color):
      let fill = color == .secondaryLabelColor ? color.withAlphaComponent(hovering ? 0.5 : 0.3) : color.highlighted(hover)
      return (fill, palette.background)
    }
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let c = colors(appearance: appearance)
    layer?.backgroundColor = c.background.cgColor(in: appearance)
    label.textColor = c.text
    let s = label.intrinsicContentSize
    let textWidth = min(s.width, max(0, bounds.width - padding * 2 + 4))
    var iconWidth: CGFloat = 0
    if let icon, let drawn = TwinSymbols.image(icon, pointSize: 12, color: c.text, appearance: appearance, scale: window?.backingScaleFactor ?? 2) {
      iconWidth = 20 + 4
      glyph.isHidden = false
      drawn.apply(to: glyph)
      glyph.contentsGravity = .center
      let x = ((bounds.width - iconWidth - (textWidth - 4)) / 2).rounded()
      glyph.frame = CGRect(x: x, y: ((bounds.height - 15) / 2).rounded(), width: 20, height: 15)
    } else {
      glyph.isHidden = true
    }
    let x = ((bounds.width - iconWidth - (textWidth - 4)) / 2).rounded() + iconWidth - 2
    label.frame = CGRect(x: x, y: (bounds.height - s.height) / 2, width: textWidth, height: s.height)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: none — the hover look
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  // Pointer action: none — the hover look
  override func mouseEntered(with event: NSEvent) { hovering = true; needsLayout = true }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) { hovering = false; needsLayout = true }

  // Pressed while held, wherever the pointer goes (`onLongPressGesture(maximumDistance: .infinity)`); a click is a let-go
  // on it.
  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) { press.down(self) }
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    press.up(self)
    guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
    trigger()
  }

  private func trigger() {
    pending?.cancel()
    let work = DispatchWorkItem { [weak self] in
      self?.pending = nil
      self?.action?()
    }
    pending = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
  }

  override func accessibilityPerformPress() -> Bool { action?(); return true }
}
