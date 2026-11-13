import AppKit
import DewCore

/// One of the bar's glass keycaps (CommandBar/LazySearchRowViews.swift's `BarKeycap`) on Core Animation: a little
/// mechanical key made of glass. The key (an SF Symbol at 10 pt semibold, or its name at 11 pt rounded medium, a single
/// character upper-cased, "\t" as "tab"), primary at 85 % emphasized else secondary, 5 pt each side, at least 20 × 18; its
/// top a r5 continuous rect of white from 95 % to 55 % top to bottom (17 % to 6 % dark), a tint through the glass (45 %,
/// 55 % dark), a 0.5 pt rim of primary at 8 % (10 % dark) and the page rows' emboss; under it the key's side, 2 pt
/// taller, a r5.5 rect of black at 14 % (40 % dark). Pressed, the top travels the 2 pt down onto its side and loses its
/// emboss; nothing around it moves. 85 % opaque unless emphasized. Pressing springs (response 0.22, damping 0.82).
@MainActor
final class TwinBarKeycap {
  /// How tall the key's side shows under its top: the travel a press takes up.
  static let travel: CGFloat = 2

  let layer = TwinStillLayer()
  private let side = TwinStillShapeLayer()
  private let top = TwinStillLayer()
  private let glass = TwinStillGradientLayer()
  private let tintFill = TwinStillShapeLayer()
  private let rim = TwinStillShapeLayer()
  private let emboss = TwinEmboss()
  private let glyph = TwinStillLayer()
  /// The key's layout size: its top and the side showing under it.
  private(set) var size = CGSize.zero
  private var shownPressed: Bool?

  init() {
    layer.addSublayer(side)
    layer.addSublayer(top)
    for sub in [emboss.shadow, glass, tintFill, rim, emboss.light, glyph] as [CALayer] { top.addSublayer(sub) }
    glass.cornerRadius = 5
    glass.cornerCurve = .continuous
    glass.masksToBounds = true
    glass.startPoint = CGPoint(x: 0.5, y: 0)
    glass.endPoint = CGPoint(x: 0.5, y: 1)
    rim.fillColor = nil
    rim.lineWidth = 0.5
    tintFill.opacity = 0
  }

  /// `BarKeycap.symbol`: the SF Symbol a token shows, nil for a word or a character.
  static func symbol(_ token: String) -> String? {
    switch token {
    case "command", "⌘": return "command"
    case "option", "⌥": return "option"
    case "shift", "⇧": return "shift"
    case "control", "⌃": return "control"
    case "\r", "return": return "return"
    case "\u{7F}", "delete": return "delete.left"
    case "→", "\u{F703}": return "arrow.right"
    case "←", "\u{F702}": return "arrow.left"
    case "↑", "\u{F700}": return "arrow.up"
    case "↓", "\u{F701}": return "arrow.down"
    case "function": return "globe"
    default: return nil
    }
  }

  private struct TextKey: Hashable {
    var text: String
    var ink: String
    var scale: CGFloat
  }

  private static var texts: [TextKey: (image: CGImage, size: CGSize)] = [:]

  /// A word or character key: 11 pt rounded medium.
  private static func text(_ token: String, ink: NSColor, appearance: NSAppearance, scale: CGFloat) -> (image: CGImage, size: CGSize)? {
    let string = token == "\t" ? "tab" : token.count == 1 ? token.uppercased() : token
    guard !string.isEmpty else { return nil }
    let rgba = ink.rgba(for: appearance)
    let key = TextKey(text: string, ink: "\(rgba)", scale: scale)
    if let cached = texts[key] { return cached }
    let base = NSFont.systemFont(ofSize: 11, weight: .medium)
    let font = NSFont(descriptor: base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor, size: 11) ?? base
    let attributed = NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: ink])
    let measured = attributed.size()
    let size = CGSize(width: ceil(measured.width), height: ceil(measured.height))
    guard let image = TwinRaster.draw(size: size, scale: scale, appearance: appearance, { attributed.draw(at: .zero) }) else { return nil }
    texts[key] = (image, size)
    return (image, size)
  }

  /// Draws the key and sizes `layer` (its bounds; the caller places it). A change of `pressed` springs.
  func update(_ token: String, emphasized: Bool, pressed: Bool, tint: NSColor?, appearance: NSAppearance, scale: CGFloat) {
    let dark = ColorMath.isDark(appearance)
    let ink: NSColor = emphasized ? NSColor.labelColor.opacity(0.85) : .secondaryLabelColor
    var content = CGSize.zero
    if let name = Self.symbol(token),
       let image = TwinSymbols.image(name, pointSize: 10, weight: .semibold, color: ink, appearance: appearance, scale: scale) {
      glyph.contents = image.image
      glyph.contentsScale = image.scale
      content = image.size
    } else if let drawn = Self.text(token, ink: ink, appearance: appearance, scale: scale) {
      glyph.contents = drawn.image
      glyph.contentsScale = scale
      content = drawn.size
    } else {
      glyph.contents = nil
    }
    // `.padding(.horizontal, 5).frame(minWidth: 20, minHeight: 18)`.
    let box = CGSize(width: max(20, content.width + 10), height: max(18, content.height))
    size = CGSize(width: box.width, height: box.height + Self.travel)
    layer.bounds = CGRect(origin: .zero, size: size)
    // The side, the whole key's size.
    side.frame = layer.bounds
    side.path = TwinShapes.continuous(layer.bounds, radius: 5.5)
    side.fillColor = NSColor.black.withAlphaComponent(dark ? 0.4 : 0.14).cgColor
    // The top, on it (moved by its transform when pressed).
    top.bounds = CGRect(origin: .zero, size: box)
    top.position = CGPoint(x: box.width / 2, y: box.height / 2)
    let topRect = top.bounds
    glass.frame = topRect
    glass.colors = [NSColor.white.withAlphaComponent(dark ? 0.17 : 0.95).cgColor, NSColor.white.withAlphaComponent(dark ? 0.06 : 0.55).cgColor]
    tintFill.frame = topRect
    tintFill.path = TwinShapes.continuous(topRect, radius: 5)
    // Tinted: the colour through the glass (kept while it fades out).
    if let tint { tintFill.fillColor = tint.opacity(dark ? 0.55 : 0.45).cgColor(in: appearance) }
    rim.frame = topRect
    rim.path = TwinShapes.continuous(topRect.insetBy(dx: 0.25, dy: 0.25), radius: 4.75)
    rim.strokeColor = NSColor.labelColor.opacity(dark ? 0.1 : 0.08).cgColor(in: appearance)
    emboss.update(rect: topRect, cornerRadius: 5, dark: dark, isOn: true)
    glyph.frame = CGRect(x: (box.width - content.width) / 2, y: (box.height - content.height) / 2, width: content.width, height: content.height)
    // `.animationWrapper(.spring(response: 0.22, dampingFraction: 0.82), value: pressed)`.
    let animation: Animation? = shownPressed.map { $0 != pressed } == true ? AnimationPolicy.app(.spring(response: 0.22, dampingFraction: 0.82)) : nil
    shownPressed = pressed
    TwinLayerMotion.set(top, "transform.translation.y", to: pressed ? Self.travel : 0, animation: animation)
    TwinLayerMotion.set(tintFill, "opacity", to: tint != nil ? 1 : 0, animation: animation)
    TwinLayerMotion.set(emboss.shadow, "opacity", to: pressed ? 0 : 1, animation: animation)
    TwinLayerMotion.set(emboss.light, "opacity", to: pressed ? 0 : 1, animation: animation)
    TwinLayerMotion.set(layer, "opacity", to: emphasized ? 1 : 0.85, animation: animation)
  }
}

/// A row of the bar's keycaps (`BarKeys`): 4 pt apart, each its own size (`fixedSize`). A key in `pressed` is down and
/// takes `tint`.
@MainActor
final class TwinBarKeys {
  let layer = TwinStillLayer()
  private var keys: [TwinBarKeycap] = []
  private(set) var size = CGSize.zero

  func update(_ tokens: [String], emphasized: Bool, pressed: Set<String> = [], tint: NSColor? = nil, appearance: NSAppearance, scale: CGFloat) {
    while keys.count < tokens.count {
      let key = TwinBarKeycap()
      layer.addSublayer(key.layer)
      keys.append(key)
    }
    while keys.count > tokens.count { keys.removeLast().layer.removeFromSuperlayer() }
    for (key, token) in zip(keys, tokens) {
      let down = pressed.contains(token)
      key.update(token, emphasized: emphasized, pressed: down, tint: down ? tint : nil, appearance: appearance, scale: scale)
    }
    let height = keys.map { $0.size.height }.max() ?? 0
    var x: CGFloat = 0
    for key in keys {
      // Centred in the row (HStack's centre alignment).
      key.layer.position = CGPoint(x: x + key.size.width / 2, y: height / 2)
      x += key.size.width + 4
    }
    size = CGSize(width: max(0, x - 4), height: height)
    layer.bounds = CGRect(origin: .zero, size: size)
  }

  /// Places the row with its top left at `origin`, in its superlayer's (top-down) coordinates.
  func place(at origin: CGPoint) {
    layer.position = CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2)
  }
}

extension TwinLazySearch {
  /// A field chip (`ModifierChip`, `DuplicateChip` and their `ChipKeyLabel`): its key as a glass keycap, then its word
  /// (body medium, kerned 0.3, primary while down, else secondary) 7 pt after it; 8 pt each side and 4 above and below, on
  /// primary at 6 % hovered (r7; the modifier chips' hover on fastSnap). Held or locked the key is down and tinted; it
  /// never changes size. As it locks the key shakes (1.2, −1, 0.7, −0.4, 0 pt, 30 ms each, linear; not with Reduce Motion)
  /// and the trackpad ticks (`NSHapticFeedbackManager`, `.levelChange`). A click runs `action`; held, the chip shrinks to
  /// 98 % (`.modifier`), with the pointing hand.
  final class FieldKeyChip: NSView {
    var action: (() -> Void)?
    private let keys = TwinBarKeys()
    private let word = TwinLabel(labelWithString: "")
    private let hoverFill = TwinStillLayer()
    private let press = TwinPress(scale: 0.98)
    /// The modifier chips animate their hover (`.animationWrapper(.fastSnap, value: hovered)`); Duplicate's is instant.
    private let animatesHover: Bool
    private var hovered = false
    private var tracking: NSTrackingArea?
    private var pointer: TwinPointer?
    private var shownLocked: Bool?
    private var shaking = false

    init(animatesHover: Bool) {
      self.animatesHover = animatesHover
      super.init(frame: .zero)
      wantsLayer = true
      hoverFill.cornerRadius = 7
      hoverFill.cornerCurve = .continuous
      layer?.addSublayer(hoverFill)
      layer?.addSublayer(keys.layer)
      word.lineBreakMode = .byClipping
      addSubview(word)
      pointer = TwinPointer(on: self)
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override var fittingSize: NSSize {
      let w = word.intrinsicContentSize
      return NSSize(width: 8 + keys.size.width + 7 + (w.width - 4) + 8, height: 4 + max(keys.size.height, w.height) + 4)
    }

    func show(token: String, word text: String, down: Bool, tint: NSColor?, locked: Bool, appearance: NSAppearance, scale: CGFloat) {
      keys.update([token], emphasized: down, pressed: down ? [token] : [], tint: tint, appearance: appearance, scale: scale)
      word.attributedStringValue = NSAttributedString(string: text, attributes: [
        .font: NSFont.systemFont(ofSize: 13, weight: .medium), .kern: 0.3,
        .foregroundColor: down ? NSColor.labelColor : NSColor.secondaryLabelColor,
      ])
      setAccessibilityLabel(text)
      hoverFill.backgroundColor = NSColor.labelColor.opacity(hovered ? 0.06 : 0).cgColor(in: appearance)
      // `onChange(of: locked)`: only a change to locked, never the first showing.
      if let shown = shownLocked, !shown, locked { lockFeedback() }
      shownLocked = locked
      needsLayout = true
    }

    /// Felt on a Force Touch trackpad, seen on the key.
    private func lockFeedback() {
      NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
      guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
      // `withAnimation(.linear(duration: 0.03)) { shake = x }` five times, 30 ms apart (not gated by Allow Animations).
      let shake = CAKeyframeAnimation(keyPath: "transform.translation.x")
      shake.values = [0, 1.2, -1.0, 0.7, -0.4, 0]
      shake.keyTimes = [0, 0.2, 0.4, 0.6, 0.8, 1]
      shake.duration = 0.15
      keys.layer.add(shake, forKey: "twin.lockShake")
    }

    override func layout() {
      super.layout()
      hoverFill.frame = bounds
      let w = word.intrinsicContentSize
      keys.place(at: CGPoint(x: 8, y: (bounds.height - keys.size.height) / 2))
      word.frame = CGRect(x: 8 + keys.size.width + 7 - 2, y: (bounds.height - w.height) / 2, width: w.width, height: w.height)
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    private func setHovered(_ on: Bool) {
      guard on != hovered else { return }
      hovered = on
      TwinLayerMotion.replace(hoverFill, "backgroundColor", to: NSColor.labelColor.opacity(on ? 0.06 : 0).cgColor(in: effectiveAppearance),
                              animation: animatesHover ? AnimationPolicy.app(.fastSnap) : nil)
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window == nil { setHovered(false) }  // `cmdHover`'s `onDisappear`
    }
    override var isHidden: Bool { didSet { if isHidden { setHovered(false) } } }
    override func mouseDown(with event: NSEvent) { press.down(self) }
    override func mouseDragged(with event: NSEvent) { press.dragged(event, in: self) }
    override func mouseUp(with event: NSEvent) {
      press.up(self)
      if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
    }
    override func accessibilityPerformPress() -> Bool { action?(); return true }
  }

  /// A mode in the field (`ModeChip`: Site Search, Commands, History, Agents, Ask Dew, an agent, an app, an extension's
  /// keyword): its icon (13 pt medium in 16 pt, r3 for an image) and name (15 pt medium, primary) 6 apart, 8 pt each side,
  /// 28 pt tall, on its tint at 22 % (32 % dark), r8 continuous, embossed. Hovered, it grows 16 pt to the right and an ✕
  /// (9 pt bold, secondary) slides in from 6 to 16 pt past the name, fading in, on a spring (response 0.26, damping
  /// 0.86; none with Reduce Motion). A click leaves the mode; "Leave <name>" ⌫ in its tooltip; the pointing hand.
  final class ModeChipView: NSView {
    private let remove: () -> Void
    /// The chip's width changed on its hover: the bar lays the header out again on `motion`.
    var resized: ((_ motion: Animation?) -> Void)?
    private let fill = TwinStillLayer()
    private let emboss = TwinEmboss()
    private let icon = TwinStillLayer()
    private let label = TwinLabel(labelWithString: "")
    private let xmark = TwinStillLayer()
    private var iconSize = CGSize.zero
    private var hasIcon = false
    private(set) var hovering = false
    private var tip: TwinToolTip?
    private var pointer: TwinPointer?
    private var tracking: NSTrackingArea?
    private var pendingMotion: Animation?
    private var name = ""

    init(app: AppState?, remove: @escaping () -> Void) {
      self.remove = remove
      super.init(frame: .zero)
      wantsLayer = true
      fill.cornerRadius = 8
      fill.cornerCurve = .continuous
      layer?.addSublayer(emboss.shadow)
      layer?.addSublayer(fill)
      layer?.addSublayer(emboss.light)
      layer?.addSublayer(icon)
      label.font = .systemFont(ofSize: 15, weight: .medium)
      label.textColor = .labelColor
      label.lineBreakMode = .byClipping
      addSubview(label)
      xmark.opacity = 0
      layer?.addSublayer(xmark)
      pointer = TwinPointer(on: self)
      tip = TwinToolTip(on: self, app: app, layer: .modal) { [weak self] in
        guard let self, !self.name.isEmpty else { return [] }
        return [DewToolTip("Leave \(self.name)", shortcut: ["\u{7F}"])]
      }
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
      setAccessibilityIdentifier("lazySearch.modeChip")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private var contentWidth: CGFloat {
      (hasIcon ? 16 + 6 : 0) + max(0, label.intrinsicContentSize.width - 4)
    }

    override var fittingSize: NSSize { NSSize(width: 8 + contentWidth + (hovering ? 16 : 0) + 8, height: 28) }

    func show(name: String, icon spec: IconSpec?, tint: NSColor, cache: CommandImageCache?, offline: Bool, appearance: NSAppearance, scale: CGFloat) {
      self.name = name
      label.stringValue = name
      setAccessibilityLabel(name)
      let dark = ColorMath.isDark(appearance)
      fill.backgroundColor = tint.opacity(dark ? 0.32 : 0.22).cgColor(in: appearance)
      hasIcon = false
      if let spec, let drawn = TwinIconGlyph.draw(spec, .init(color: .labelColor, fontSize: 13, weight: .medium, size: 16, height: 16, imageCornerRadius: 3),
                                                   cache: cache, offline: offline, appearance: appearance, scale: scale) {
        hasIcon = true
        icon.isHidden = false
        icon.contents = drawn.image
        icon.contentsScale = scale
        iconSize = drawn.frame.size
        icon.bounds = CGRect(origin: .zero, size: drawn.frame.size)
        iconOrigin = drawn.frame.origin
      } else {
        icon.isHidden = true
      }
      if let image = TwinSymbols.image("xmark", pointSize: 9, weight: .bold, color: .secondaryLabelColor, appearance: appearance, scale: scale) {
        xmark.contents = image.image
        xmark.contentsScale = image.scale
        xmark.bounds = CGRect(origin: .zero, size: image.size)
      }
      needsLayout = true
    }

    private var iconOrigin = CGPoint.zero

    override func layout() {
      super.layout()
      let motion = pendingMotion
      pendingMotion = nil
      let dark = ColorMath.isDark(effectiveAppearance)
      TwinLayerMotion.set(fill, frame: bounds, animation: motion, gated: false)
      emboss.update(rect: bounds, cornerRadius: 8, dark: dark, isOn: true)
      var x: CGFloat = 8
      if hasIcon {
        icon.frame = CGRect(origin: CGPoint(x: x + iconOrigin.x, y: (bounds.height - 16) / 2 + iconOrigin.y), size: iconSize)
        x += 16 + 6
      }
      let ls = label.intrinsicContentSize
      label.frame = CGRect(x: x - 2, y: (bounds.height - ls.height) / 2, width: ls.width, height: ls.height)
      // The ✕'s trailing edge on the content's, offset 16 hovered (6 at rest).
      let contentEnd = 8 + contentWidth
      let xs = xmark.bounds.size
      let xFrame = CGRect(x: contentEnd + (hovering ? 16 : 6) - xs.width, y: (bounds.height - xs.height) / 2, width: xs.width, height: xs.height)
      TwinLayerMotion.set(xmark, frame: xFrame, animation: motion, gated: false)
      TwinLayerMotion.set(xmark, "opacity", to: hovering ? 1 : 0, animation: motion, gated: false)
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    private func setHovering(_ on: Bool) {
      guard on != hovering else { return }
      hovering = on
      // `withAnimation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.86))`: not gated by Allow Animations.
      let motion: Animation? = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.86)
      pendingMotion = motion
      needsLayout = true
      resized?(motion)
    }

    override func mouseEntered(with event: NSEvent) { setHovering(true) }
    override func mouseExited(with event: NSEvent) { setHovering(false) }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
      if bounds.contains(convert(event.locationInWindow, from: nil)) { remove() }
    }
    override func accessibilityPerformPress() -> Bool { remove(); return true }
  }

  /// The ✕ on the highlighted page row under the pointer (`RemoveSuggestionButton`): a 9 pt bold ✕, primary at 60 % (90 %
  /// hovered), on a 22 pt r6 continuous plate of primary at 8 % (16 % hovered); a click removes the page from history or
  /// closes the open page. Its tooltip, the pointing hand.
  final class PageRemoveButton: NSView {
    var action: (() -> Void)?
    private let plate = TwinStillLayer()
    private let glyph = TwinStillLayer()
    private var hovering = false
    private var tracking: NSTrackingArea?
    private var pointer: TwinPointer?
    private var tip: TwinToolTip?
    private var help = ""
    private var shortcut: [String] = []

    init(app: AppState?) {
      super.init(frame: CGRect(x: 0, y: 0, width: 22, height: 22))
      wantsLayer = true
      plate.cornerRadius = 6
      plate.cornerCurve = .continuous
      layer?.addSublayer(plate)
      layer?.addSublayer(glyph)
      pointer = TwinPointer(on: self)
      tip = TwinToolTip(on: self, app: app, layer: .modal) { [weak self] in
        guard let self, !self.help.isEmpty else { return [] }
        return [DewToolTip(self.help, shortcut: self.shortcut)]
      }
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
      setAccessibilityIdentifier("lazySearch.removeSuggestion")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func show(help: String, shortcut: [String]) {
      self.help = help
      self.shortcut = shortcut
      setAccessibilityLabel(help)
      needsLayout = true
    }

    override func layout() {
      super.layout()
      let appearance = effectiveAppearance
      plate.frame = bounds
      plate.backgroundColor = NSColor.labelColor.opacity(hovering ? 0.16 : 0.08).cgColor(in: appearance)
      if let image = TwinSymbols.image("xmark", pointSize: 9, weight: .bold, color: NSColor.labelColor.opacity(hovering ? 0.9 : 0.6),
                                       appearance: appearance, scale: window?.backingScaleFactor ?? 2) {
        glyph.contents = image.image
        glyph.contentsScale = image.scale
        glyph.frame = CGRect(x: (bounds.width - image.size.width) / 2, y: (bounds.height - image.size.height) / 2,
                             width: image.size.width, height: image.size.height)
      }
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; needsLayout = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsLayout = true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
      if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
    }
    override func accessibilityPerformPress() -> Bool { action?(); return true }
  }
}
