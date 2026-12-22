import AppKit
import DewCore
import QuartzCore

// The parts of the setup's steps (Onboarding/SetupPieces.swift, in AppKit and Core Animation): the sign-in's card,
// with the step on the left (its header, title, content, then the actions at the
// bottom) and the app as glass on the right. The look is the sign-in card's (`SignInCard`): its glass, type, colors
// and press. Every view here is flipped, layer-backed and laid out by hand; a sublayer's shadow offset is top-down.

/// The setup's colors beyond the card's (`SetupColors`, as NSColor): the accent and what sits on it, the glass fills'
/// ink and paper.
enum SetupColors {
  /// The AI symbols: the spark's fig (`SignInCardColors.fig`), its light value in both appearances.
  static let fig = BrandColor.fig.nsColor(dark: false)
  /// A badge's, a radio's, a check's, a switch's and the current step's fill; the picked card's ring (the design system's
  /// mandarin, `SignInCard.accent`).
  static let accent = BrandColor.mandarin.nsColor
  /// A badge's symbol, a radio's and a check's tick (`SignInCard.onAccent`).
  static let onAccent = NSColor.staticBackground
  /// The card's static backgrounds (`Palette`), for glass filled like the frame.
  static let paper = BrandColor.zero.nsColor(dark: false)
  static let ink = BrandColor.zero.nsColor(dark: true)
}

/// The setup's sizes (`SetupMetrics`).
enum SetupMetrics {
  /// The card (the window).
  static let cardSize = Metrics.signInWindowSize
  /// `SignInCardMetrics.columnWidth` (`SignInCard.columnWidth`).
  static let columnWidth: CGFloat = 310
  /// The room kept under the main action for a quiet one, so the main action sits in one place on every step.
  static var secondaryRoom: CGFloat { DewType.height(34) }
  /// The main action's and the quiet one's heights (their words grow with Text size).
  static var primaryHeight: CGFloat { DewType.height(40) }
  static var secondaryHeight: CGFloat { DewType.height(30) }
  /// A setting's row (a name over its detail, a switch or a picker) and a list's group row (`SetupAIGroupRow`), growing
  /// with Text size as their words do; a short list's row (an import's item, What's sent's).
  static var settingRowHeight: CGFloat { DewType.height(48) }
  static var groupRowHeight: CGFloat { DewType.height(44) }
  static var listRowHeight: CGFloat { DewType.height(25) }
}

// MARK: - The kit the setup's views share

/// A setup view: flipped, layer-backed, laid out again when the appearance changes (its layers' colors are resolved in
/// it), and a stack row (`ListRow`) at the height it asks for.
@MainActor
class SetupBox: NSView, ListRow {
  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  var isDark: Bool { ColorMath.isDark(effectiveAppearance) }
  var scale: CGFloat { window?.backingScaleFactor ?? 2 }

  /// Its height at `width`: its intrinsic height, else its fitting size's.
  func height(width: CGFloat) -> CGFloat {
    let h = intrinsicContentSize.height
    return h == NSView.noIntrinsicMetric ? fittingSize.height : h
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    needsLayout = true
  }
}

/// A setup view that never takes a click (a background, a picture, a glyph).
@MainActor
class SetupDecor: SetupBox {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Layers without implicit animations (a change shows at once unless the app animates it, `LayerMotion`).
@MainActor
enum SetupLayers {
  private static let keys = ["bounds", "position", "frame", "path", "fillColor", "strokeColor", "backgroundColor", "opacity", "hidden",
                             "contents", "contentsScale", "shadowPath", "shadowColor", "shadowOpacity", "shadowRadius", "shadowOffset",
                             "colors", "locations", "startPoint", "endPoint", "transform", "cornerRadius", "lineWidth", "mask", "sublayers",
                             "borderColor", "borderWidth", "filters", "compositingFilter"]

  @discardableResult
  static func quiet<Layer: CALayer>(_ layer: Layer) -> Layer {
    var actions: [String: any CAAction] = [:]
    for key in keys { actions[key] = NSNull() }
    layer.actions = actions
    return layer
  }

  /// The line inside `rect`'s continuous rounded shape, `lineWidth` wide.
  static func border(_ rect: CGRect, radius: CGFloat, lineWidth: CGFloat) -> CGPath {
    Shapes.continuous(rect.insetBy(dx: lineWidth / 2, dy: lineWidth / 2), radius: max(0, radius - lineWidth / 2))
  }

  /// A rotation by `degrees` (clockwise on screen) about the middle of a `size` layer.
  static func rotation(_ degrees: CGFloat, of layer: CALayer, size: CGSize) -> CATransform3D {
    let pivot = CGPoint(x: (0.5 - layer.anchorPoint.x) * size.width, y: (0.5 - layer.anchorPoint.y) * size.height)
    var t = CATransform3DMakeTranslation(pivot.x, pivot.y, 0)
    t = CATransform3DRotate(t, degrees * .pi / 180, 0, 0, 1)
    return CATransform3DTranslate(t, -pivot.x, -pivot.y, 0)
  }
}

/// Text in AppKit labels: a label's cell pads its text 2 pt either side (one-line ones are `Label`, whose natural
/// width keeps that on macOS 27), so the text's own box is placed and measured here.
@MainActor
enum SetupText {
  /// One line (`lineLimit(1)`), cut short at its end, at `size(base)` now and after each Text size change.
  static func line(_ text: String, size base: CGFloat, weight: NSFont.Weight = .regular, design: DewType.Design = .default,
                   color: NSColor = .textPrimary) -> NSTextField {
    let label = plainLine(text, color: color)
    DewType.track(label, base, weight: weight, design: design)
    return label
  }

  /// One line in a font that never follows Text size (a hero title's fitted size, Settings' own fonts).
  static func line(_ text: String, font: NSFont, color: NSColor = .textPrimary) -> NSTextField {
    let label = plainLine(text, color: color)
    label.font = font
    return label
  }

  private static func plainLine(_ text: String, color: NSColor) -> NSTextField {
    let label = Label(labelWithString: text)
    label.textColor = color
    label.lineBreakMode = .byTruncatingTail
    label.maximumNumberOfLines = 1
    label.cell?.truncatesLastVisibleLine = true
    return label
  }

  /// Wrapping text (no line limit, `fixedSize(horizontal: false, vertical: true)`), following Text size.
  static func wrapping(_ text: String, size base: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .textPrimary,
                       lineSpacing: CGFloat = 0) -> NSTextField {
    let label = NSTextField(wrappingLabelWithString: "")
    label.isSelectable = false  // `wrappingLabelWithString` makes it selectable
    set(label, text, size: base, weight: weight, color: color, lineSpacing: lineSpacing)
    return label
  }

  /// Wrapping attributed text: whoever made it rebuilds it on a Text size change (`DewType.observe`).
  static func wrapping(_ attributed: NSAttributedString) -> NSTextField {
    let label = NSTextField(wrappingLabelWithString: "")
    label.isSelectable = false
    label.attributedStringValue = attributed
    return label
  }

  /// Sets a wrapping label's text at `size(base)`, with `lineSpacing` points between its lines; it follows Text size
  /// (a plain one tracked, a spaced one rebuilt).
  static func set(_ label: NSTextField, _ text: String, size base: CGFloat, weight: NSFont.Weight = .regular,
                  color: NSColor, lineSpacing: CGFloat = 0) {
    if lineSpacing == 0 {
      DewType.observe(label) {}  // drops a spaced text's rebuild from an earlier set
      DewType.track(label, base, weight: weight)
      label.textColor = color
      label.stringValue = text
    } else {
      DewType.untrack(label)
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineSpacing = lineSpacing
      let fill: @MainActor () -> Void = { [weak label] in
        label?.attributedStringValue = NSAttributedString(string: text, attributes: [
          .font: DewType.font(base, weight: weight), .foregroundColor: color, .paragraphStyle: paragraph,
        ])
      }
      fill()
      DewType.observe(label, fill)
    }
  }

  /// The text's own size on one line.
  static func size(_ label: NSTextField) -> CGSize {
    let s = label.intrinsicContentSize
    return CGSize(width: max(0, s.width - 4), height: s.height)
  }

  /// The text's height wrapped at `width`.
  static func height(_ label: NSTextField, width: CGFloat) -> CGFloat {
    ceil(label.sizeThatFits(NSSize(width: width + 4, height: .greatestFiniteMagnitude)).height)
  }

  /// Puts the text's box at `x`, `y`, `width` wide (its own height unless given).
  static func place(_ label: NSTextField, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat? = nil) {
    label.frame = CGRect(x: x - 2, y: y, width: width + 4, height: height ?? size(label).height)
  }

  /// `Text(LocalizedStringKey(text))`'s markdown as the setup uses it: `**bold**` runs, at `size(base)` now (its owner
  /// makes it again on a Text size change).
  static func markdown(_ text: String, size base: CGFloat, color: NSColor) -> NSAttributedString {
    let font = DewType.font(base), bold = DewType.font(base, weight: .bold)
    let out = NSMutableAttributedString()
    for (k, part) in text.components(separatedBy: "**").enumerated() where !part.isEmpty {
      out.append(NSAttributedString(string: part, attributes: [.font: k % 2 == 1 ? bold : font, .foregroundColor: color]))
    }
    return out
  }

  /// `minimumScaleFactor`: `font` shrunk (no further than `minimumScale`) until each of `lines` fits `width`.
  static func fitting(_ lines: [String], font: NSFont, width: CGFloat, minimumScale: CGFloat) -> NSFont {
    let widest = lines.map { NSAttributedString(string: $0, attributes: [.font: font]).size().width }.max() ?? 0
    guard widest > width, widest > 0 else { return font }
    let factor = max(minimumScale, width / widest)
    return NSFont(descriptor: font.fontDescriptor, size: font.pointSize * factor) ?? font
  }
}

/// The marker a column sets while it fades out: its main action stops answering Return.
@MainActor
protocol SetupLeavable: AnyObject {
  var isLeaving: Bool { get set }
}

/// A column's content that stretches (a `frame(maxHeight:)`, a scroll view): the column gives it the room between the
/// title and the actions, less the spacer's 10 pt, within this range.
@MainActor
protocol SetupFlexible: NSView {
  func heightRange(width: CGFloat) -> ClosedRange<CGFloat>
}

/// Transitions on Core Animation: a view fades (and moves, or scales from its middle) in when it's added, and out
/// before it's taken away.
@MainActor
enum SetupTransition {
  /// Fades `view` in from `dx` across and `scale` (at once with no animation, or animations off). `gated` as
  /// `LayerMotion`'s: false for a transition's own animation (`.transition(x.animation(a))`), which runs whatever the
  /// transaction says, so also with animations off (the policy only takes the transaction's animation away).
  static func insert(_ view: NSView, animation: Animation?, dx: CGFloat = 0, scale: CGFloat = 1, gated: Bool = true) {
    SetupKeyboardLoop.restore(view)
    guard let animation, !gated || AnimationPolicy.app.enabled, let layer = view.layer else { return }
    let fade = animation.caAnimation(keyPath: "opacity", in: layer)
    if let basic = fade as? CABasicAnimation {
      basic.fromValue = 0
      basic.toValue = layer.opacity
      basic.fillMode = .backwards
      layer.add(basic, forKey: "dew.transition.opacity")
    }
    if dx != 0 || scale != 1 {
      let from = PeekSpring.transform(scale: CGSize(width: scale, height: scale), of: layer, size: view.bounds.size)
      let move = animation.caAnimation(keyPath: "transform", in: layer)
      if let basic = move as? CABasicAnimation {
        basic.fromValue = NSValue(caTransform3D: CATransform3DConcat(from, CATransform3DMakeTranslation(dx, 0, 0)))
        basic.toValue = NSValue(caTransform3D: layer.transform)
        basic.fillMode = .backwards
        layer.add(basic, forKey: "dew.transition.transform")
      }
    }
  }

  /// Fades `view` out (to `scale` from its middle), then takes it away; at once with no animation or animations off
  /// (`gated`: as `insert`'s). Its keyboard stops go at once (`SetupKeyboardLoop.retire`), not after the fade.
  static func remove(_ view: NSView, animation: Animation?, scale: CGFloat = 1, gated: Bool = true) {
    SetupKeyboardLoop.retire(view)
    guard let animation, !gated || AnimationPolicy.app.enabled, let layer = view.layer else {
      view.removeFromSuperview()
      return
    }
    let shown = layer.presentation()?.opacity ?? layer.opacity
    CATransaction.begin()
    CATransaction.setCompletionBlock { view.removeFromSuperview() }
    CATransaction.setDisableActions(true)
    layer.opacity = 0
    let fade = animation.caAnimation(keyPath: "opacity", in: layer)
    if let basic = fade as? CABasicAnimation {
      basic.fromValue = shown
      basic.toValue = 0
      layer.add(basic, forKey: "dew.transition.opacity")
    }
    if scale != 1 {
      let target = PeekSpring.transform(scale: CGSize(width: scale, height: scale), of: layer, size: view.bounds.size)
      let move = animation.caAnimation(keyPath: "transform", in: layer)
      if let basic = move as? CABasicAnimation {
        basic.fromValue = NSValue(caTransform3D: layer.transform)
        basic.toValue = NSValue(caTransform3D: target)
        layer.transform = target
        layer.add(basic, forKey: "dew.transition.transform")
      }
    }
    CATransaction.commit()
  }

  /// A view's content swapped for another under `animation`: the new one fades in as the old one fades out.
  static func crossfade(from old: NSView?, to new: NSView, animation: Animation?) {
    insert(new, animation: animation)
    if let old { remove(old, animation: animation) }
  }
}

/// The Dew logo's picture (`DewLogoImage`): the full tile of the icon picked in Settings › App icon, in the Mac's Light or
/// Dark as on the Dock (`SignInLogo`'s).
@MainActor
enum SetupLogo {
  static func image() -> CGImage? {
    let icons = AppIconController.shared
    guard let image = DewImage.nsImage(named: DewImage.logoName(icons.choice.rawValue)) else { return nil }
    var cg: CGImage?
    NSAppearance(named: icons.macDark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
      cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
    return cg
  }

  /// The pick and the Mac's look, as `image` reads them (for a view that keeps them and draws in `layout()`).
  static var pick: (icon: String, dark: Bool) { (AppIconController.shared.choice.rawValue, AppIconController.shared.macDark) }

  /// The tile `points` across at `scale` for a layer, drawn at its pixels (`DewMarkImage.tile`): `image`'s 512 px
  /// picture shrunk by the layer itself comes out jagged.
  static func image(points: CGFloat, scale: CGFloat, pick: (icon: String, dark: Bool) = pick) -> CGImage? {
    DewMarkImage.tile(points: points, icon: pick.icon, dark: pick.dark, scale: scale)
  }

  /// Reads what the logo shows (for an observation).
  static func observe() {
    _ = AppIconController.shared.choice
    _ = AppIconController.shared.macDark
  }

  /// What the logo shows, as one value (for a value-compared observation: a view sets its picture there, never in
  /// `layout()`).
  static var shown: String { "\(AppIconController.shared.choice.rawValue)|\(AppIconController.shared.macDark)" }
}

/// An SF Symbol (`Image(systemName:)` with `.font(.system(size:weight:))`, a color and an optional `.frame(width:)`),
/// centered in its box.
@MainActor
final class SetupSymbol: SetupDecor {
  var name: String { didSet { changed() } }
  var pointSize: CGFloat { didSet { changed() } }
  var weight: NSFont.Weight { didSet { changed() } }
  var color: NSColor { didSet { needsLayout = true } }
  var frameWidth: CGFloat?
  private let glyph = SetupLayers.quiet(StillLayer())

  init(_ name: String, pointSize: CGFloat, weight: NSFont.Weight = .regular, color: NSColor, frameWidth: CGFloat? = nil) {
    self.name = name
    self.pointSize = pointSize
    self.weight = weight
    self.color = color
    self.frameWidth = frameWidth
    super.init(frame: .zero)
    layer?.addSublayer(glyph)
    // A row's icon (one with its own column) sits beside text: it grows with Text size at half the text's rate.
    if frameWidth != nil { DewType.observe(self) { [weak self] in self?.changed() } }
  }

  /// The drawn size: a row's icon (with its own column) at `DewType.icon`, any other glyph (a picture) as asked.
  private var points: CGFloat { frameWidth == nil ? pointSize : DewType.icon(pointSize) }
  /// The icon's column, grown by as much as the icon.
  private var column: CGFloat? { frameWidth.map { $0 + points - pointSize } }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private func changed() {
    invalidateIntrinsicContentSize()
    needsLayout = true
  }

  private func render() -> SymbolImages.Rendered? {
    SymbolImages.image(name, pointSize: points, weight: weight, color: color, appearance: effectiveAppearance, scale: scale)
  }

  override var intrinsicContentSize: NSSize {
    let size = render()?.size ?? CGSize(width: points, height: points)
    return NSSize(width: column ?? size.width, height: size.height)
  }

  override func layout() {
    super.layout()
    guard let g = render() else { glyph.contents = nil; return }
    glyph.contents = g.image
    glyph.contentsScale = g.scale
    glyph.frame = CGRect(x: (bounds.width - g.size.width) / 2, y: (bounds.height - g.size.height) / 2, width: g.size.width, height: g.size.height)
  }

  /// The see-through middle the glyph draws around (a laptop's screen), in this view's points, and the inset of its top
  /// corners: found in the drawn picture's ink, down its middle and then across. Nil when the glyph has no such hole.
  func hole() -> (rect: CGRect, corner: CGFloat)? {
    guard let g = render() else { return nil }
    let w = g.image.width, h = g.image.height
    guard w > 4, h > 4 else { return nil }
    var pixels = [UInt8](repeating: 0, count: w * h * 4)
    let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
      guard let context = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }
      context.draw(g.image, in: CGRect(x: 0, y: 0, width: w, height: h))
      return true
    }
    guard drawn else { return nil }
    // The outline is the glyph's strongest ink; a faint wash inside it (the laptop's screen is tinted) is still the
    // hole. Half the strongest counts, so the hole stops at the middle of the edge's softened pixels.
    var strongest: UInt8 = 0
    for i in stride(from: 3, to: pixels.count, by: 4) where pixels[i] > strongest { strongest = pixels[i] }
    guard strongest > 0 else { return nil }
    let edge = strongest / 2
    func ink(_ x: Int, _ y: Int) -> Bool { pixels[(y * w + x) * 4 + 3] > edge }
    let cx = w / 2
    var y = 0
    while y < h, !ink(cx, y) { y += 1 }
    while y < h, ink(cx, y) { y += 1 }
    let top = y
    while y < h, !ink(cx, y) { y += 1 }
    let bottom = y
    guard top < h, bottom < h, bottom - top > 2 else { return nil }
    let row = (top + bottom) / 2
    var left = cx, right = cx
    while left > 0, !ink(left - 1, row) { left -= 1 }
    while right < w - 1, !ink(right + 1, row) { right += 1 }
    guard left > 0, right < w - 1, right - left > 2 else { return nil }
    var firstRow = cx
    while firstRow > left, !ink(firstRow - 1, top) { firstRow -= 1 }
    let s = g.scale
    let rect = CGRect(x: CGFloat(left) / s, y: CGFloat(top) / s, width: CGFloat(right - left + 1) / s,
                      height: CGFloat(bottom - top) / s)
    return (rect.offsetBy(dx: glyph.frame.minX, dy: glyph.frame.minY), CGFloat(firstRow - left) / s)
  }
}

/// A button the setup draws itself: pressed while held with the pointer on it, acting on release. `press` is its
/// pressed look: `signIn` (82 %, 0.97; 50 % when off), `action` (85 %, 0.985), `key`, a raised action key that goes flat
/// itself (`ModalKeyFace`; no fade, no shrink), `quiet` (60 %; 40 % when off), or `plain` (none).
@MainActor
class SetupButton: SetupBox {
  /// Takes the first click into a window that isn't key (`StandardButton`'s note).
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  enum Press { case signIn, action, key, quiet, plain }

  let press: Press
  var action: () -> Void
  var isEnabledButton = true { didSet { applyPress(); if isEnabledButton != oldValue { Pointer.refresh(self); keyboardStateChanged() } } }
  /// `allowsHitTesting`: false lets clicks through (a row while the import runs, the main action with its progress).
  var allowsHits = true { didSet { if allowsHits != oldValue { Pointer.refresh(self); keyboardStateChanged() } } }
  /// False for a plain button: no pointing hand over it.
  var pointsHand = true { didSet { if pointsHand != oldValue { Pointer.refresh(self) } } }
  private(set) var isPressed = false
  /// The setup's step buttons (Continue, Back, the quiet one, a callout's) go on once per click (SetupPieces.swift's
  /// `SetupPress`): each step's main action sits where the one before had it, so a double-click's second click pressed
  /// the next step's button too (a page skipped, "Continue with Chrome" straight into the import).
  var guardsRepeatClick = false

  init(press: Press, action: @escaping () -> Void) {
    self.press = press
    self.action = action
    super.init(frame: .zero)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    // Every Dew button style's pointer: the pointing hand, the arrow while it's off or lets clicks through.
    Pointer.button(self) { [weak self] in self.map { $0.pointsHand && $0.isEnabledButton && $0.allowsHits } ?? false }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func hitTest(_ point: NSPoint) -> NSView? {
    // On its way out (a step or column fading, a control retired as it fades), it takes no clicks.
    guard allowsHits, !isHidden, frame.contains(point), !SetupKeyboardLoop.isLeaving(self) else { return nil }
    return self
  }

  override func accessibilityChildren() -> [Any]? { [] }

  override func accessibilityPerformPress() -> Bool {
    // Not on its way out (fading: `SetupTransition.remove`): a VoiceOver press on Stop import as the import ends would
    // act on the finished sheet. A button that only opts out of pointer hits still takes it.
    if isEnabledButton, !SetupKeyboardLoop.isLeaving(self) { action() }
    return true
  }

  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) {
    guard isEnabledButton else { return }
    setPressed(true)
  }

  // Pointer action: none — a button
  override func mouseDragged(with event: NSEvent) {
    guard isEnabledButton else { return }
    setPressed(bounds.contains(convert(event.locationInWindow, from: nil)))
  }

  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    let inside = bounds.contains(convert(event.locationInWindow, from: nil))
    setPressed(false)
    // A button on its way out (hidden for hits, or fading: `SetupTransition.remove`) takes no release: a press held
    // over Stop import as the import ends would act on the finished sheet.
    guard allowsHits, !SetupKeyboardLoop.isLeaving(self) else { return }
    // Only a click's own count: Return and VoiceOver's press come as no click (`SetupPress.isRepeatClick`).
    // Pointer action: none — reads the press's click count; the buttons it guards carry their own actions
    if isEnabledButton, inside, !(guardsRepeatClick && event.clickCount > 1) { action() }
  }

  /// The press let go of without a click (a press that became a drag).
  func cancelPress() { setPressed(false) }

  private func setPressed(_ pressed: Bool) {
    guard pressed != isPressed else { return }
    isPressed = pressed
    applyPress()
  }

  /// The style's pressed (and off) look, at once (a ButtonStyle's press doesn't animate).
  func applyPress() {
    let alpha: CGFloat
    let s: CGFloat
    switch press {
    case .signIn:
      alpha = isEnabledButton ? (isPressed ? 0.82 : 1) : 0.5
      s = isPressed ? 0.97 : 1
    case .action:
      alpha = isPressed ? 0.85 : 1
      s = isPressed ? 0.985 : 1
    case .quiet:
      alpha = isEnabledButton ? (isPressed ? 0.6 : 1) : 0.4
      s = 1
    case .key, .plain:
      alpha = 1
      s = 1
    }
    alphaValue = alpha
    guard let layer else { return }
    layer.transform = PeekSpring.transform(scale: CGSize(width: s, height: s), of: layer, size: bounds.size)
  }

  override func layout() {
    super.layout()
    if isPressed, let layer {
      let s: CGFloat = press == .signIn ? 0.97 : press == .action ? 0.985 : 1
      layer.transform = PeekSpring.transform(scale: CGSize(width: s, height: s), of: layer, size: bounds.size)
    }
  }

  // MARK: Keyboard (with keyboard navigation on)

  /// The id a rebuilt list's focus follows: a stop made again under the same id takes the focus the old one had
  /// (`ViewAnchors.tag` sets it, so it's the view's E2E id).
  var focusKey: String?

  /// Inside a `SetupKeyboardScope` (the import sheet, Pick your profiles): every setup button in it is a keyboard
  /// stop while keyboard navigation is on (`FullKeyboardAccess`, AppKit's `isFullKeyboardAccessEnabled`): Tab reaches
  /// it (`SetupKeyboardLoop` walks the scope's stops in a fixed order), it wears AppKit's focus ring round its bounds
  /// (square corners), it's brought into view in a scrolling list, and Space presses it; Return stays the main
  /// action's. Never for a click (an AppKit button's click leaves the focus where it was).
  private var isKeyboardStop: Bool {
    var current = superview
    while let view = current {
      if view is SetupKeyboardScope { return true }
      current = view.superview
    }
    return false
  }

  /// A stop that can be pressed now: on, taking clicks, shown in a window, and not on its way out (a column or step fading
  /// out, a control retired while it fades: `SetupKeyboardLoop.isLeaving`).
  var takesKeyboardPress: Bool {
    isKeyboardStop && isEnabledButton && allowsHits && window != nil && !isHiddenOrHasHiddenAncestor && !SetupKeyboardLoop.isLeaving(self)
  }

  override var acceptsFirstResponder: Bool {
    guard FullKeyboardAccess.shared.isOn, takesKeyboardPress else { return false }
    switch NSApp.currentEvent?.type {
    case .leftMouseDown?, .rightMouseDown?, .otherMouseDown?: return false
    default: return true
    }
  }
  override var canBecomeKeyView: Bool { acceptsFirstResponder }
  override var focusRingMaskBounds: NSRect { bounds }
  override func drawFocusRingMask() { NSBezierPath(rect: bounds).fill() }

  override func becomeFirstResponder() -> Bool {
    guard super.becomeFirstResponder() else { return false }
    // A row Tab reached under a list's edge scrolls into view; a settling list goes straight to the settle that shows
    // it.
    if let list = enclosingScrollView as? SetupSnappingScrollView { list.reveal(self) } else { scrollToVisible(bounds) }
    return true
  }

  /// A focused stop that can't be pressed any more (turned off, taking no clicks) gives up the focus.
  func keyboardStateChanged() {
    guard let window, window.firstResponder === self, !takesKeyboardPress else { return }
    window.makeFirstResponder(nil)
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    // Taken away with the focus (a list made again): the new stop with its id takes it once the change is done.
    if newWindow == nil, let window, window.firstResponder === self { SetupKeyboardLoop.focusLeaves(self, follow: true) }
    super.viewWillMove(toWindow: newWindow)
  }

  override func keyDown(with event: NSEvent) {
    guard isKeyboardStop, event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
          event.isSpaceKey else { return super.keyDown(with: event) }
    // A held Space presses once (its repeats are swallowed, not beeped); a stop that can't be pressed now does nothing.
    // VoiceOver's press (`accessibilityPerformPress`) is its own, whatever keyboard navigation says.
    guard !event.isARepeat, takesKeyboardPress else { return }
    action()
  }
}

/// A view whose setup buttons are all keyboard stops (`SetupButton.takesKeyboardPress`): the import sheet and Pick
/// your profiles.
@MainActor
protocol SetupKeyboardScope: NSView {}

/// Tab and Shift-Tab through a scope's keyboard stops, round from the last to the first. The order is fixed, not where
/// the stops sit on screen: the scope's regions in turn (the header's Back, the list's rows in their order, scrolled
/// out of view or not, then the footer's main action and quiet one), each region in its views' order (a stack's in its
/// rows' order). The views are built after the window first showed, so AppKit's own key view loop (worked out once, at
/// the first display, unless the window recalculates it) never holds them; the window's own loop is left as it is.
/// `start()` as the scope joins a window, `stop()` as it leaves; nothing happens while keyboard navigation is off or
/// the scope fades out. `holdsTab` (the import sheet): while keyboard navigation is on and the sheet shows, Tab stays
/// in it even with no stop to go to ("Stopping…").
@MainActor
final class SetupKeyboardLoop {
  private weak var container: NSView?
  private let regions: () -> [NSView?]
  private let holdsTab: Bool
  private var monitor: Any?
  /// The loops whose scope is in a window, to find the one a stop belongs to.
  private static let live = NSHashTable<SetupKeyboardLoop>.weakObjects()
  /// Views on their way out (fading before they're taken away): out of Tab's order and Space's reach at once.
  private static let retired = NSHashTable<NSView>.weakObjects()

  init(_ container: NSView, holdsTab: Bool = false, regions: @escaping () -> [NSView?]) {
    self.container = container
    self.holdsTab = holdsTab
    self.regions = regions
  }

  /// Inside a column or step that's fading out (`SetupLeavable`), or a view retired as it fades (`retire`).
  static func isLeaving(_ view: NSView) -> Bool {
    var current: NSView? = view
    while let v = current {
      if let leavable = v as? SetupLeavable, leavable.isLeaving { return true }
      if retired.contains(v) { return true }
      current = v.superview
    }
    return false
  }

  /// `view` starts its way out (`SetupTransition.remove`'s fade): its stops leave Tab's order and stop taking Space
  /// now, and a focus inside it goes to the stop made again under its id, else the one now in its place.
  static func retire(_ view: NSView) {
    focusLeaves(view, follow: true)
    retired.add(view)
  }

  /// Shown again (`SetupTransition.insert`).
  static func restore(_ view: NSView) {
    retired.remove(view)
  }

  /// A step or column starting to fade out (`SetupLeavable.isLeaving`): a focus inside it is given up.
  static func leaving(_ view: NSView) {
    focusLeaves(view, follow: false)
  }

  /// The focus is in `view`, which is going: it's given up now, and with `follow`, once the change is done, taken by the
  /// stop with the same id (`focusKey`), else by the one at its place in the order.
  static func focusLeaves(_ view: NSView, follow: Bool) {
    guard let window = view.window, let focused = window.firstResponder as? NSView, focused === view || focused.isDescendant(of: view) else { return }
    let loop = live.allObjects.first { $0.container.map { focused.isDescendant(of: $0) } ?? false }
    let key = (focused as? SetupButton)?.focusKey
    let index = loop?.stops(keeping: focused).firstIndex { $0 === focused }
    window.makeFirstResponder(nil)
    guard follow, let loop, key != nil || index != nil else { return }
    DispatchQueue.main.async { [weak loop, weak window] in
      MainActor.assumeIsolated { loop?.refocus(key: key, index: index, in: window) }
    }
  }

  func start() {
    stop()
    Self.live.add(self)
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, event.keyCode == 48, event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
            self.handleTab(back: event.modifierFlags.contains(.shift), in: event.window) else { return event }
      return nil
    }
  }

  func stop() {
    Self.live.remove(self)
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
  }

  /// Shown in a window, not fading out.
  private var showing: Bool {
    guard let container else { return false }
    return container.window != nil && !container.isHiddenOrHasHiddenAncestor && !Self.isLeaving(container)
  }

  /// The stops, in Tab's order (`keeping`: that view counted though it can't take the focus now, to find its place).
  func stops(keeping kept: NSView? = nil) -> [SetupButton] {
    guard showing else { return [] }
    var found: [SetupButton] = []
    func collect(_ view: NSView) {
      if let button = view as? SetupButton, button === kept || button.canBecomeKeyView, !found.contains(where: { $0 === button }) {
        found.append(button)
      }
      for child in Self.children(view) where !child.isHidden { collect(child) }
    }
    for case let region? in regions() { collect(region) }
    return found
  }

  /// A view's subviews in their reading order: a stack's rows in its order (a row put back later is added at the end of
  /// its subviews), the rest as they are.
  private static func children(_ view: NSView) -> [NSView] {
    guard let stack = view as? VStack else { return view.subviews }
    let listed: [NSView] = stack.items.map(\.view)
    return listed.filter { $0.superview === stack } + stack.subviews.filter { child in !listed.contains { $0 === child } }
  }

  /// Tab's move: the stop after (before) the one with the focus, or the first (last) when none of them has it. True when
  /// the key is taken.
  private func handleTab(back: Bool, in window: NSWindow?) -> Bool {
    guard let container, let window, container.window === window else { return false }
    let all = stops()
    guard !all.isEmpty else { return holdsTab && showing && FullKeyboardAccess.shared.isOn }
    let focused = window.firstResponder as? NSView
    let next: SetupButton
    if let focused, let k = all.firstIndex(where: { $0 === focused }) {
      next = all[(k + (back ? all.count - 1 : 1)) % all.count]
    } else {
      next = back ? all[all.count - 1] : all[0]
    }
    window.makeFirstResponder(next)
    return true
  }

  /// After a change took a focused stop away: the stop with its id, else the one at its place, unless something else has
  /// taken the focus since.
  private func refocus(key: String?, index: Int?, in window: NSWindow?) {
    guard let window, let container, container.window === window, window.firstResponder === window, FullKeyboardAccess.shared.isOn else { return }
    let all = stops()
    guard !all.isEmpty else { return }
    if let key, let same = all.first(where: { $0.focusKey == key }) {
      window.makeFirstResponder(same)
    } else if let index {
      window.makeFirstResponder(all[min(index, all.count - 1)])
    }
  }
}

/// A button whose label is one view, filling it.
@MainActor
final class SetupHostButton: SetupButton {
  let child: NSView

  init(press: Press, child: NSView, action: @escaping () -> Void) {
    self.child = child
    super.init(press: press, action: action)
    addSubview(child)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var intrinsicContentSize: NSSize { child.intrinsicContentSize }

  override func height(width: CGFloat) -> CGFloat {
    if let row = child as? ListRow { return row.height(width: width) }
    return child.fittingSize.height
  }

  override func layout() {
    super.layout()
    child.frame = bounds
  }
}

// MARK: - The step header

/// Back, then the steps as dots, the current one a short mandarin bar, where the sign-in has its logo (SetupPieces.swift's
/// `SetupStepHeader`, in AppKit): the chevron (13 pt semibold, gray, on a 26 pt Background 2 disc; 50 % while it
/// can't go back) 12 pt before the dots (6 pt high, 5 apart, 18 pt wide for the current step; the ones done a strong
/// line, the rest a line). A change of step or count moves the dots on ease-in-out 0.25 s; without a way back the chevron
/// goes and the dots sit on the title's edge.
@MainActor
final class SetupStepHeader: SetupBox {
  private(set) var step: Int
  private(set) var count: Int
  private(set) var canGoBack: Bool
  private(set) var showsBack: Bool
  private var backFades = FadeTickets()
  private let backButton: SetupBackButton
  private let dotsView = SetupDotsView()
  private var dots: [CALayer] = []
  private var dotColors: [CGColor?] = []

  /// `idPrefix`: the probes' names, `<prefix>.back` and `<prefix>.steps` ("import" on the import sheet).
  init(step: Int, count: Int, canGoBack: Bool = true, showsBack: Bool = true, idPrefix: String = "setup", back: @escaping () -> Void) {
    self.step = step
    self.count = count
    self.canGoBack = canGoBack
    self.showsBack = showsBack
    backButton = SetupBackButton(action: back)
    super.init(frame: .zero)
    backButton.isEnabledButton = canGoBack
    backButton.isHidden = !showsBack
    addSubview(backButton)
    addSubview(dotsView)
    ViewAnchors.tag(backButton, "\(idPrefix).back")
    ViewAnchors.tag(dotsView, "\(idPrefix).steps")
    place(animation: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var intrinsicContentSize: NSSize { NSSize(width: (showsBack ? 26 + 12 : 0) + dotsWidth, height: 26) }
  override func height(width: CGFloat) -> CGFloat { 26 }

  private var dotsCount: Int { max(1, count) }
  private var dotsWidth: CGFloat { (1...dotsCount).map { $0 == step ? 18 : 6 }.reduce(0, +) + CGFloat(dotsCount - 1) * 5 }

  func update(step: Int, count: Int, canGoBack: Bool, showsBack: Bool, animation: Animation?) {
    let moved = step != self.step || count != self.count
    let backChanged = showsBack != self.showsBack
    self.step = step
    self.count = count
    self.canGoBack = canGoBack
    backButton.isEnabledButton = canGoBack
    if backChanged {
      self.showsBack = showsBack
      let ticket = backFades.take(backButton)
      // Hiding, it's out of Tab's order and takes no press at once, not after its fade.
      backButton.allowsHits = showsBack
      if showsBack {
        backButton.isHidden = false
        SetupTransition.insert(backButton, animation: animation)
      } else if let animation, AnimationPolicy.app.enabled, let layer = backButton.layer {
        LayerMotion.set(layer, "opacity", to: 0, animation: animation)
        DispatchQueue.main.asyncAfter(deadline: .now() + animation.duration) { [weak self] in
          guard let self, !self.showsBack, self.backFades.isCurrent(ticket, for: self.backButton) else { return }
          self.backButton.isHidden = true
          self.backButton.layer?.opacity = 1
        }
      } else {
        backButton.isHidden = true
      }
    }
    // `.animationWrapper(.easeInOut(duration: 0.25), value: step / count)`: the dots' own curve when they change.
    place(animation: moved ? AnimationPolicy.app(.easeInOut(duration: 0.25)) : animation)
    invalidateIntrinsicContentSize()
  }

  private func place(animation: Animation?) {
    let appearance = effectiveAppearance
    backButton.frame = CGRect(x: 0, y: 0, width: 26, height: 26)
    LayerMotion.set(dotsView, frame: CGRect(x: showsBack ? 38 : 0, y: 0, width: dotsWidth, height: 26), animation: animation)
    dotsView.setAccessibilityLabel("Step \(step) of \(count)")
    // Dots added fade in, dots gone fade out (ForEach's default transition).
    while dots.count < dotsCount {
      let dot = SetupLayers.quiet(StillLayer())
      dot.cornerRadius = 3
      dotsView.layer?.addSublayer(dot)
      dots.append(dot)
      dotColors.append(nil)
      if let animation, AnimationPolicy.app.enabled, dots.count > 1 {
        dot.opacity = 1
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = animation.duration  // motion: gated — `animation` came through the policy, so it's at the app's length
        dot.add(fade, forKey: "dew.transition.opacity")
      }
    }
    while dots.count > dotsCount {
      let dot = dots.removeLast()
      dotColors.removeLast()
      if let animation, AnimationPolicy.app.enabled {
        CATransaction.begin()
        CATransaction.setCompletionBlock { dot.removeFromSuperlayer() }
        LayerMotion.set(dot, "opacity", to: 0, animation: animation)
        CATransaction.commit()
      } else {
        dot.removeFromSuperlayer()
      }
    }
    var x: CGFloat = 0
    for (k, dot) in dots.enumerated() {
      let index = k + 1
      let w: CGFloat = index == step ? 18 : 6
      let frame = CGRect(x: x, y: 10, width: w, height: 6)
      if dot.bounds.size == .zero {
        dot.frame = frame
      } else {
        LayerMotion.set(dot, frame: frame, animation: animation)
      }
      x += w + 5
      let color = (index == step ? SetupColors.accent : (index < step ? NSColor.lineStrong : NSColor.line)).cgColor(in: appearance)
      if dotColors[k] != color {
        if dotColors[k] == nil { dot.backgroundColor = color } else {
          LayerMotion.replace(dot, "backgroundColor", to: color, animation: animation)
        }
        dotColors[k] = color
      }
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    dotColors = dotColors.map { _ in nil }
  }

  override func layout() {
    super.layout()
    place(animation: nil)
  }
}

/// The dots' view: one accessibility element, "Step 2 of 6".
@MainActor
private final class SetupDotsView: SetupDecor {
  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    setAccessibilityElement(true)
    setAccessibilityRole(.staticText)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }
}

/// The header's chevron: 13 pt semibold, gray, on a 26 pt Background 2 disc, pressed as `SignInPressStyle`.
@MainActor
private final class SetupBackButton: SetupButton {
  private let disc = SetupLayers.quiet(StillShapeLayer())
  private let glyph = SetupLayers.quiet(StillLayer())

  init(action: @escaping () -> Void) {
    super.init(press: .signIn, action: action)
    guardsRepeatClick = true
    layer?.addSublayer(disc)
    layer?.addSublayer(glyph)
    setAccessibilityLabel("Back")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    disc.frame = bounds
    disc.path = CGPath(ellipseIn: bounds, transform: nil)
    disc.fillColor = NSColor.background2Glass.cgColor(in: appearance)
    if let g = SymbolImages.image("chevron.left", pointSize: 13, weight: .semibold, color: .textSecondary, appearance: appearance, scale: scale) {
      g.apply(to: glyph)
      glyph.frame = CGRect(x: (bounds.width - g.size.width) / 2, y: (bounds.height - g.size.height) / 2, width: g.size.width, height: g.size.height)
    }
  }
}

// MARK: - Title and actions

/// A step's title (display 32 bold, one line, never cut) and the line under it (13.5 pt in the label color, `**bold**`
/// runs bold, 2 pt between lines), 8 pt apart. An empty line isn't drawn and keeps no room: no explainer line under a step's title unless it's needed.
@MainActor
final class SetupTitle: SetupBox {
  // text-size: a step's hero title (display 32), fixed at every size.
  private let titleLabel = SetupText.line("", font: DewFont.display(32, weight: .bold))
  /// The line under the title, in the words' own color (as the title's), its `**bold**` runs bold: one level on every
  /// step, so a line never reads as a footnote.
  private let subtitleLabel = SetupText.wrapping("", size: 13.5, color: .textPrimary)
  private(set) var title: String
  private(set) var subtitle: String

  init(title: String, subtitle: String) {
    self.title = title
    self.subtitle = subtitle
    super.init(frame: .zero)
    titleLabel.lineBreakMode = .byClipping
    addSubview(titleLabel)
    addSubview(subtitleLabel)
    apply()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  func update(title: String, subtitle: String) {
    guard title != self.title || subtitle != self.subtitle else { return }
    self.title = title
    self.subtitle = subtitle
    apply()
    needsLayout = true
    superview?.needsLayout = true
  }

  private func apply() {
    titleLabel.stringValue = title
    titleLabel.setAccessibilityLabel(title)
    // Made again on a Text size change, as a spaced line is (`SetupText.set`).
    DewType.untrack(subtitleLabel)
    let text = subtitle, label = subtitleLabel
    let fill: @MainActor () -> Void = { [weak label] in
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineSpacing = 2
      let line = NSMutableAttributedString(attributedString: SetupText.markdown(text, size: 13.5, color: .textPrimary))
      line.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: line.length))
      label?.attributedStringValue = line
    }
    fill()
    DewType.observe(label, fill)
  }

  override func height(width: CGFloat) -> CGFloat {
    let th = SetupText.size(titleLabel).height
    return subtitle.isEmpty ? th : th + 8 + SetupText.height(subtitleLabel, width: width)
  }

  override func layout() {
    super.layout()
    titleLabel.textColor = .textPrimary
    let ts = SetupText.size(titleLabel)
    SetupText.place(titleLabel, x: 0, y: 0, width: ts.width)
    subtitleLabel.isHidden = subtitle.isEmpty
    guard !subtitle.isEmpty else { return }
    let sh = SetupText.height(subtitleLabel, width: bounds.width)
    SetupText.place(subtitleLabel, x: 0, y: ts.height + 8, width: bounds.width, height: sh)
  }
}

/// The step's main action (SetupPieces.swift's `SetupPrimaryButton`): the app's main action key (design rule K7,
/// `ActionButtonStyle(.mainAction)` on the raised key, G14: `ModalKeyFace`) in the brand's mandarin, full width, 40 pt,
/// r8, a step lighter hovered, flat while pressed; its title 13 pt semibold in the paper/ink that sits on the accent, an
/// optional symbol 7 pt after it (12 pt bold); Return presses it. While something runs, its progress
/// fills it from the left in white at 22 % (ease-out 0.3 s), and it takes no clicks. `disabled` (the agents page while
/// they're still being found): at 55 %, no clicks, no Return.
@MainActor
final class SetupPrimaryButton: SetupButton {
  private(set) var title: String
  private(set) var icon: String?
  private(set) var progress: Double?
  /// `.disabled(disabled).opacity(disabled ? 0.55 : 1)`.
  var disabled = false {
    didSet {
      guard disabled != oldValue else { return }
      alphaValue = disabled ? 0.55 : 1
      allowsHits = progress == nil && !disabled
      setAccessibilityEnabled(!disabled)
    }
  }
  let id: String
  /// Hidden and still answering Return: a step whose main action lives on its content (the plans page's "Continue with
  /// Free", on its card) keeps Return on the step's own action without a second button showing it.
  var answersReturnWhileHidden = false
  private let progressClip = SetupLayers.quiet(StillLayer())
  private let progressBar = SetupLayers.quiet(StillLayer())
  private let label = SetupText.line("", size: 13, weight: .semibold)
  private let glyph = SetupLayers.quiet(StillLayer())
  private var monitor: Any?
  private let face = ModalKeyFace()
  private var hovered = false { didSet { if hovered != oldValue { needsLayout = true } } }
  private var tracking: NSTrackingArea?

  init(title: String, icon: String? = nil, progress: Double? = nil, disabled: Bool = false, id: String = "setup.primary",
       action: @escaping () -> Void) {
    self.title = title
    self.icon = icon
    self.progress = progress
    self.id = id
    super.init(press: .key, action: action)
    // (Its observer doesn't run in its own init.)
    self.disabled = disabled
    alphaValue = disabled ? 0.55 : 1
    setAccessibilityEnabled(!disabled)
    guardsRepeatClick = true
    addSubview(face)
    progressClip.cornerCurve = .continuous
    progressClip.cornerRadius = 8
    progressClip.masksToBounds = true
    progressBar.backgroundColor = NSColor.white.withAlphaComponent(0.22).cgColor   // color: white on the accent, the progress's wash
    progressClip.addSublayer(progressBar)
    layer?.addSublayer(progressClip)
    addSubview(label)
    layer?.addSublayer(glyph)
    ViewAnchors.tag(self, id)
    apply()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func height(width: CGFloat) -> CGFloat { DewType.height(40) }
  override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: DewType.height(40)) }

  /// A new title, symbol, progress (or action); a changed progress moves the fill on ease-out 0.3 s.
  func update(title: String, icon: String? = nil, progress: Double?, action: (() -> Void)? = nil, animation: Animation?) {
    if let action { self.action = action }
    let old = self.progress
    let changed = title != self.title || icon != self.icon
    self.title = title
    self.icon = icon
    self.progress = progress
    if changed {
      apply()
      needsLayout = true
    }
    allowsHits = progress == nil && !disabled
    if old != progress {
      // `.animationWrapper(.easeOut(duration: 0.3), value: progress)` on the fill; appearing, it's there at once.
      placeBar(animation: old != nil && progress != nil ? AnimationPolicy.app(.easeOut(duration: 0.3)) : nil)
    }
  }

  private func apply() {
    label.stringValue = title
    setAccessibilityLabel(title)
    allowsHits = progress == nil && !disabled
  }

  private func placeBar(animation: Animation?) {
    progressClip.isHidden = progress == nil
    let fraction = CGFloat(min(1, max(0, progress ?? 0)))
    let frame = CGRect(x: 0, y: 0, width: bounds.width * fraction, height: bounds.height)
    if progressBar.bounds.size == .zero && progressBar.position == .zero {
      progressBar.frame = frame
    } else {
      LayerMotion.set(progressBar, frame: frame, animation: animation)
    }
  }

  override func applyPress() {
    super.applyPress()
    face.pressed = isPressed
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: none — tracks the hover for the key's hover look
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
    addTrackingArea(area)
    tracking = area
  }

  // Pointer action: none — the key's hover look
  override func mouseEntered(with event: NSEvent) { hovered = true }
  // Pointer action: none — the key's hover look
  override func mouseExited(with event: NSEvent) { hovered = false }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let colors = ActionColors.colors(for: .mainAction, background: .staticBackground, accent: SetupColors.accent,
                                     onAccent: SetupColors.onAccent)
    face.frame = bounds
    face.fill = hovered && allowsHits && !disabled ? colors.hovered : colors.fill
    progressClip.frame = bounds
    placeBar(animation: nil)
    let ink = SetupColors.onAccent
    label.textColor = ink
    var glyphSize = CGSize.zero
    if let icon, let g = SymbolImages.image(icon, pointSize: 12, weight: .bold, color: ink, appearance: appearance, scale: scale) {
      g.apply(to: glyph)
      glyphSize = g.size
      glyph.isHidden = false
    } else {
      glyph.isHidden = true
    }
    let room = bounds.width - (glyphSize.width > 0 ? glyphSize.width + 7 : 0)
    let ts = SetupText.size(label)
    let tw = min(ts.width, max(0, room))
    let total = tw + (glyphSize.width > 0 ? 7 + glyphSize.width : 0)
    let x = (bounds.width - total) / 2
    SetupText.place(label, x: x, y: (bounds.height - ts.height) / 2, width: tw)
    if glyphSize.width > 0 {
      glyph.frame = CGRect(x: x + tw + 7, y: (bounds.height - glyphSize.height) / 2, width: glyphSize.width, height: glyphSize.height)
    }
  }

  // MARK: Return (`.keyboardShortcut(.defaultAction)`)

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    guard window != nil else { return }
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, event.window === self.window, event.keyCode == 36 || event.keyCode == 76,
            event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty, !self.disabled, self.answersReturn else { return event }
      self.action()
      return nil
    }
  }

  /// On screen in a column that isn't fading out (itself hidden too, with `answersReturnWhileHidden`), with no sheet
  /// over the card (`SetupSheet`).
  private var answersReturn: Bool {
    let hidden = answersReturnWhileHidden ? superview?.isHiddenOrHasHiddenAncestor ?? true : isHiddenOrHasHiddenAncestor
    guard window != nil, !hidden, SetupSheet.shown?.window !== window else { return false }
    var view = superview
    while let current = view {
      if let leavable = current as? SetupLeavable, leavable.isLeaving { return false }
      view = current.superview
    }
    return true
  }
}

/// A quiet action under the main one ("Start fresh", "Not now"; `SetupSecondaryButton` in `SignInCardButtonStyle(.quiet)`):
/// 13 pt medium gray, full width, 30 pt; pressed 60 %. `chosen`: what was picked through it, before its words: its mark
/// (16 pt) and its name, 13 pt medium in the label color, 6 pt apart, then a gray "·" and the words (Your AI's
/// "Gemini CLI selected · More options").
@MainActor
final class SetupSecondaryButton: SetupButton {
  let title: String
  let id: String
  private let label: NSTextField
  private let chosenMark: SetupAppIcon?
  private let chosenLabel: NSTextField?
  private let dot: NSTextField?

  /// `disabled`: `.disabled(…)`, the quiet style's off look (40 %), no clicks ("Stopping…" while an import stops).
  init(title: String, id: String = "setup.secondary", disabled: Bool = false, chosen: (mark: NSImage?, name: String)? = nil,
       action: @escaping () -> Void) {
    self.title = title
    self.id = id
    label = SetupText.line(title, size: 13, weight: .medium, color: .textSecondary)
    chosenMark = chosen.map { SetupAppIcon(image: $0.mark, size: 16, fallback: "terminal") }
    chosenLabel = chosen.map { SetupText.line($0.name, size: 13, weight: .medium, color: .textPrimary) }
    dot = chosen == nil ? nil : SetupText.line("·", size: 13, weight: .medium, color: .textSecondary)
    super.init(press: .quiet, action: action)
    guardsRepeatClick = true
    isEnabledButton = !disabled
    setAccessibilityEnabled(!disabled)
    for view in [chosenMark, chosenLabel, dot, label] as [NSView?] { if let view { addSubview(view) } }
    setAccessibilityLabel([chosen?.name, title].compactMap { $0 }.joined(separator: ", "))
    ViewAnchors.tag(self, id)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func height(width: CGFloat) -> CGFloat { DewType.height(30) }

  override func layout() {
    super.layout()
    label.textColor = .textSecondary
    let s = SetupText.size(label)
    guard let chosenMark, let chosenLabel, let dot else {
      let w = min(s.width, bounds.width)
      SetupText.place(label, x: (bounds.width - w) / 2, y: (bounds.height - s.height) / 2, width: w)
      return
    }
    chosenLabel.textColor = .textPrimary
    dot.textColor = .textSecondary
    let cs = SetupText.size(chosenLabel), ds = SetupText.size(dot)
    let mark: CGFloat = 16
    let total = mark + 6 + cs.width + 6 + ds.width + 6 + s.width
    var x = max(0, (bounds.width - total) / 2)
    chosenMark.frame = CGRect(x: x, y: (bounds.height - mark) / 2, width: mark, height: mark)
    x += mark + 6
    SetupText.place(chosenLabel, x: x, y: (bounds.height - cs.height) / 2, width: cs.width)
    x += cs.width + 6
    SetupText.place(dot, x: x, y: (bounds.height - ds.height) / 2, width: ds.width)
    x += ds.width + 6
    SetupText.place(label, x: x, y: (bounds.height - s.height) / 2, width: min(s.width, max(0, bounds.width - x)))
  }
}

// MARK: - Column and card

/// The left column of a step (SetupPieces.swift's `SetupColumn`): 310 pt wide, 34 pt in, 30 from the top and 24 from the
/// bottom; the header 26 pt down, the title 22 under it, the content 16 under that, then (after at least 10 pt) the main
/// action, always in the same place, and the quiet one 4 pt under it (its 34 pt room kept when there's none).
@MainActor
class SetupColumn: SetupBox, SetupLeavable {
  let header: SetupStepHeader
  let titleView: SetupTitle
  let primary: SetupPrimaryButton
  private(set) var secondary: SetupSecondaryButton?
  private(set) var content: NSView
  /// Fading out: it takes no clicks and its main action no Return, and a focus inside it is given up.
  var isLeaving = false { didSet { if isLeaving { SetupKeyboardLoop.leaving(self) } } }

  init(header: SetupStepHeader, title: String, subtitle: String, primary: SetupPrimaryButton, secondary: SetupSecondaryButton? = nil,
       content: NSView) {
    self.header = header
    titleView = SetupTitle(title: title, subtitle: subtitle)
    self.primary = primary
    self.secondary = secondary
    self.content = content
    super.init(frame: .zero)
    addSubview(header)
    addSubview(titleView)
    addSubview(content)
    addSubview(primary)
    if let secondary { addSubview(secondary) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func hitTest(_ point: NSPoint) -> NSView? { isLeaving ? nil : super.hitTest(point) }

  /// The content changed: the new one in its place (crossfading under `animation`).
  func setContent(_ view: NSView, animation: Animation?) {
    let old = content
    content = view
    addSubview(view, positioned: .below, relativeTo: primary)
    needsLayout = true
    layoutSubtreeIfNeeded()
    SetupTransition.crossfade(from: old, to: view, animation: animation)
  }

  func setSecondary(_ button: SetupSecondaryButton?) {
    guard button !== secondary else { return }
    secondary?.removeFromSuperview()
    secondary = button
    if let button { addSubview(button) }
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let x: CGFloat = 34
    let w = SetupMetrics.columnWidth
    let th = titleView.height(width: w)
    let top0 = 30 + 26 + 26 + 22 + th + 16
    let primaryY0 = bounds.height - 24 - SetupMetrics.secondaryRoom - SetupMetrics.primaryHeight
    // The spacer under the content keeps 10 pt; a stretching content takes the rest (as the stack gives it).
    let room = max(0, primaryY0 - 10 - top0)
    let h = contentHeight(width: w, room: room)
    // A content taller than its room (a problem's callout under a long list) makes the stack taller than the card,
    // which centers it: the column runs over the top and the bottom by half each, its parts still one under the other,
    // so the main action never covers the content's last controls.
    let shift = max(0, h - room) / 2
    header.frame = CGRect(x: x, y: 30 + 26 - shift, width: w, height: 26)
    titleView.frame = CGRect(x: x, y: header.frame.maxY + 22, width: w, height: th)
    let top = titleView.frame.maxY + 16
    let primaryY = primaryY0 + shift
    primary.frame = CGRect(x: x, y: primaryY, width: w, height: SetupMetrics.primaryHeight)
    secondary?.frame = CGRect(x: x, y: primary.frame.maxY + 4, width: w, height: SetupMetrics.secondaryHeight)
    content.frame = CGRect(x: x, y: top, width: w, height: h)
  }

  /// The content's height in the stack: a stretching one takes the room it's given (within its range), others their own.
  private func contentHeight(width w: CGFloat, room: CGFloat) -> CGFloat {
    let h: CGFloat
    if let flexible = content as? SetupFlexible {
      let range = flexible.heightRange(width: w)
      h = min(range.upperBound, max(range.lowerBound, room))
    } else if let row = content as? ListRow {
      h = row.height(width: w)
    } else {
      h = content.fittingSize.height
    }
    return h
  }
}

/// A step's card (SetupPieces.swift's `SetupCard`): its column on the left (the column's 310 pt and 34 either side), the
/// app (or the member card) on the right, 20 pt in, on the window's glass (`SignInGlass`: the static background in
/// Liquid Glass with its rim, `PanelGlass`, as the sign-in card), with the neutral frost over it (`SetupNeutralFrost`)
/// unless `-setupGlass tinted`.
@MainActor
final class SetupCard: SetupBox {
  let columnSlot = SetupSlot()
  let rightSlot = SetupSlot()
  private let glass: PanelGlass
  private let frost = SetupNeutralFrost()
  var cornerRadius: CGFloat { didSet { needsLayout = true } }
  /// A step that fills the whole card (`SetupWideColumn`): its column takes the card, the right side only fades out.
  var wide = false { didSet { if wide != oldValue { needsLayout = true } } }

  init(app: AppState, cornerRadius: CGFloat) {
    self.cornerRadius = cornerRadius
    glass = PanelGlass(app: app)
    super.init(frame: .zero)
    glass.maxGlassOverDesktop = true   // the setup card is the window, right on the desktop (SetupCard)
    glass.fillColor = .staticBackground
    addSubview(glass)
    if SetupGlassLook.neutral { addSubview(frost) }
    addSubview(columnSlot)
    addSubview(rightSlot)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func layout() {
    super.layout()
    glass.cornerRadius = cornerRadius
    glass.frame = bounds
    frost.cornerRadius = cornerRadius
    frost.frame = bounds
    let columnWidth = SetupMetrics.columnWidth + 68
    columnSlot.frame = CGRect(x: 0, y: 0, width: wide ? bounds.width : columnWidth, height: bounds.height)
    rightSlot.frame = CGRect(x: columnWidth + 20, y: 20, width: max(0, bounds.width - columnWidth - 40), height: max(0, bounds.height - 40))
    sheet?.frame = bounds
  }

  /// A wide step's column takes the clicks over the whole card, the right side's leaving picture included; a sheet
  /// over the card takes them all.
  override func hitTest(_ point: NSPoint) -> NSView? {
    if let sheet { return sheet.hitTest(convert(point, from: superview)) }
    if wide, let hit = columnSlot.hitTest(convert(point, from: superview)) { return hit }
    return super.hitTest(point)
  }

  /// The sheet over the card now (`present`), if any.
  private(set) weak var sheet: SetupSheet?

  /// `sheet` over the whole card, fading in (design rule K8); one at a time: a second one replaces the first.
  func present(_ sheet: SetupSheet) {
    self.sheet?.dismiss()
    self.sheet = sheet
    sheet.frame = bounds
    sheet.autoresizingMask = [.width, .height]
    addSubview(sheet)
    sheet.fadeIn()
  }

  /// The card holding `view`, if it's in one.
  static func holding(_ view: NSView) -> SetupCard? {
    sequence(first: view, next: { $0.superview }).first { $0 is SetupCard } as? SetupCard
  }
}

/// A sheet over the whole setup card (design rule K8, `SetupCard.present`): the card dimmed under it (black 16 % in
/// light, 36 % in dark), the sheet centered at its width on the panel's glass (`PanelGlass` at r18 with its rim 1 pt in,
/// the card's paper inside it, the floating panel's shadow), 24 pt in: its title (display 20 bold) with the one close
/// button on its line (K25), its line 6 pt under it (13.5 in the words' own color, `**bold**` runs bold, as a step's
/// line), then its content 18 pt under that. The ✕, Esc and a click on the dimmed card close it; while it shows, the
/// step's main action doesn't answer Return. It fades in and out on the app's quick snap.
@MainActor
final class SetupSheet: SetupBox {
  static let padding: CGFloat = 24
  static let cornerRadius: CGFloat = 18
  /// The sheet up in a window now, which keeps Return off the step under it.
  private(set) static weak var shown: SetupSheet?

  let width: CGFloat
  let content: NSView & ListRow
  /// After it closed, by any of its ways.
  var onClose: (() -> Void)?
  private let dim = SetupLayers.quiet(StillLayer())
  private let panelShadow = CardShadow(style: .glassPanel)
  private let glass: PanelGlass
  private let titleLabel: NSTextField
  private let lineLabel: NSTextField
  private let line: String
  private let close: DewCloseButton
  private var monitor: Any?
  private var closing = false
  private var panel: CGRect = .zero

  init(app: AppState, id: String, title: String, line: String, width: CGFloat = 420, content: NSView & ListRow) {
    self.width = width
    self.content = content
    self.line = line
    glass = PanelGlass(app: app)
    // text-size: a sheet's title (display 20), as a step's title is fixed.
    titleLabel = SetupText.line(title, font: DewFont.display(20, weight: .bold))
    lineLabel = SetupText.wrapping("", size: 13.5, color: .textPrimary)
    close = DewCloseButton(identifier: "\(id).close")
    super.init(frame: .zero)
    layer?.addSublayer(dim)
    addSubview(panelShadow)
    glass.cornerRadius = Self.cornerRadius
    glass.rimInset = 1
    glass.fillColor = .staticBackground
    addSubview(glass)
    addSubview(titleLabel)
    addSubview(lineLabel)
    addSubview(content)
    addSubview(close)
    close.action = { [weak self] in self?.dismiss() }
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel(title)
    ViewAnchors.tag(self, id)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    guard window != nil else { return }
    Self.shown = self
    // Esc closes it; Return is its content's while the keyboard is in it (a form's), never the step's under it.
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, event.window === self.window, !self.closing else { return event }
      switch event.keyCode {
      case 53: self.dismiss(); return nil
      case 36, 76: return (event.window?.firstResponder as? NSView)?.isDescendant(of: self.content) == true ? event : nil
      default: return event
      }
    }
  }

  override func removeFromSuperview() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    if Self.shown === self { Self.shown = nil }
    super.removeFromSuperview()
  }

  /// A click on the dimmed card closes it; on the sheet itself, nothing.
  // Pointer action: none — a click outside a sheet closes it, as its ✕ and Esc do (design rule K8)
  override func mouseDown(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    if !panel.contains(point) { dismiss() }
  }

  func fadeIn() { SetupTransition.insert(self, animation: .fastSnap) }

  /// Closes it: fades out, then goes, and tells `onClose`.
  func dismiss() {
    guard !closing else { return }
    closing = true
    if Self.shown === self { Self.shown = nil }
    SetupTransition.remove(self, animation: .fastSnap)
    onClose?()
  }

  override func layout() {
    super.layout()
    let dark = isDark
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    dim.frame = bounds
    // color: the scrim that quiets the card under a sheet
    dim.backgroundColor = NSColor.black.withAlphaComponent(dark ? 0.36 : 0.16).cgColor
    CATransaction.commit()
    let pad = Self.padding
    let inner = width - 2 * pad
    lineLabel.attributedStringValue = SetupText.markdown(line, size: 13.5, color: .textPrimary)
    lineLabel.isHidden = line.isEmpty
    let titleSize = SetupText.size(titleLabel)
    let lineHeight = line.isEmpty ? 0 : SetupText.height(lineLabel, width: inner)
    let contentHeight = content.height(width: inner)
    let height = pad + titleSize.height + (line.isEmpty ? 0 : 6 + lineHeight) + 18 + contentHeight + pad
    panel = CGRect(x: ((bounds.width - width) / 2).rounded(), y: ((bounds.height - height) / 2).rounded(), width: width, height: height)
    panelShadow.frame = bounds
    panelShadow.show([CardShadow.Card(rect: panel, cornerRadius: Self.cornerRadius, coverRadius: Self.cornerRadius)], animation: nil)
    glass.frame = panel
    let side = DewCloseButton.side
    close.frame = CGRect(x: panel.maxX - pad + 6 - side, y: panel.minY + pad + (titleSize.height - side) / 2, width: side, height: side)
    SetupText.place(titleLabel, x: panel.minX + pad, y: panel.minY + pad, width: min(titleSize.width, inner - side - 8))
    var y = panel.minY + pad + titleSize.height
    if !line.isEmpty {
      SetupText.place(lineLabel, x: panel.minX + pad, y: y + 6, width: inner, height: lineHeight)
      y += 6 + lineHeight
    }
    content.frame = CGRect(x: panel.minX + pad, y: y + 18, width: inner, height: contentHeight)
  }
}

/// A step's column that fills the whole card (`SetupCard.wide`), with nothing on the right.
@MainActor
protocol SetupWideColumn: NSView {}

/// Which glass the setup and sign-in cards have (SetupPieces.swift's `SetupGlassLook`): neutral while onboarding and
/// signing in, as the intro is, rather than the desktop's color; or the desktop's color through it with
/// `-setupGlass tinted`.
enum SetupGlassLook {
  static let neutral = UserDefaults.standard.string(forKey: "setupGlass") != "tinted"
}

/// The neutral glass: the card's own paper or ink over its glass (white 0.97 at 82 % in light, 0.13 at 86 % in dark),
/// in the card's continuous corners, so only a breath of the desktop shows, as the intro's card is over its sheet. Over
/// the whole glass; it takes no clicks.
@MainActor
final class SetupNeutralFrost: SetupDecor {
  var cornerRadius: CGFloat = 0 { didSet { needsLayout = true } }
  private let fill = SetupLayers.quiet(CALayer())

  override init(frame: NSRect) {
    super.init(frame: frame)
    fill.cornerCurve = .continuous
    layer?.addSublayer(fill)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func layout() {
    super.layout()
    let dark = isDark
    fill.frame = bounds
    fill.cornerRadius = cornerRadius
    // color: the neutral glass's own paper and ink (C8), a recipe with no token
    fill.backgroundColor = NSColor(white: dark ? 0.13 : 0.97, alpha: dark ? 0.86 : 0.82).cgColor
  }
}

/// A slot whose views each fill it (a ZStack).
@MainActor
final class SetupSlot: SetupBox {
  override func layout() {
    super.layout()
    // One fading out keeps its frame: a wide column leaving a narrowed slot isn't laid out again in it.
    for view in subviews where !((view as? SetupLeavable)?.isLeaving ?? false) { view.frame = bounds }
  }
}

// MARK: - Cards, rows and controls

/// The selected page's and the favorite tiles' raised fill (Account/SignInAppPreview.swift's `PreviewEmbossed`): the shape
/// in `fill`, light just inside its top edge (a 1 pt line, white at 55 % fading out by the middle), a shadow past its
/// bottom and right edges (black 14 %, r1.5, 0.5 right and 1 down). Layers of their own, added to a host layer.
@MainActor
final class SetupEmbossed {
  let shape = SetupLayers.quiet(StillShapeLayer())
  let rim = SetupLayers.quiet(StillGradientLayer())
  private let rimMask = SetupLayers.quiet(StillShapeLayer())

  init() {
    shape.shadowColor = NSColor.black.cgColor
    shape.shadowOpacity = 0.14
    shape.shadowRadius = 1.5
    rimMask.fillColor = nil
    rimMask.lineWidth = 1
    rimMask.strokeColor = NSColor.black.cgColor
    rim.mask = rimMask
    rim.colors = [NSColor.white.withAlphaComponent(0.55).cgColor, NSColor.white.withAlphaComponent(0).cgColor]   // color: the emboss rim's stops
    rim.startPoint = CGPoint(x: 0.5, y: 0)
    rim.endPoint = CGPoint(x: 0.5, y: 0.5)
  }

  func install(in host: CALayer) {
    host.addSublayer(shape)
    shape.shadowOffset = Shadow.offset(down: 1, dx: 0.5, for: shape)
    host.addSublayer(rim)
  }

  var isHidden: Bool {
    get { shape.isHidden }
    set {
      shape.isHidden = newValue
      rim.isHidden = newValue
    }
  }

  func update(rect: CGRect, cornerRadius: CGFloat, fill: CGColor) {
    let path = Shapes.continuous(rect, radius: cornerRadius)
    shape.frame = CGRect(origin: .zero, size: CGSize(width: rect.maxX, height: rect.maxY))
    shape.path = path
    shape.shadowPath = path
    shape.fillColor = fill
    rim.frame = rect
    rimMask.frame = rim.bounds
    rimMask.path = SetupLayers.border(rim.bounds, radius: cornerRadius, lineWidth: 1)
  }
}

/// A choice's card (SetupPieces.swift's `SetupSelectableCard`): faint glass when not picked (`raisedWhite` with a `line`
/// hairline), raised with the mandarin ring (1.5 pt) when picked (`raisedWhiteSelected`, the accent's faint tint over it in
/// dark).
@MainActor
final class SetupSelectableCard: SetupDecor {
  /// Not picked: a raised face on glass, and its 0.5 pt hairline.
  static let plainFill = NSColor.raisedWhite
  static let hairline = NSColor.line

  var selected: Bool { didSet { if selected != oldValue { needsLayout = true } } }
  var cornerRadius: CGFloat { didSet { needsLayout = true } }
  private let embossed = SetupEmbossed()
  private let tint = SetupLayers.quiet(StillShapeLayer())
  private let ring = SetupLayers.quiet(StillShapeLayer())
  private let plain = SetupLayers.quiet(StillShapeLayer())
  private let hairline = SetupLayers.quiet(StillShapeLayer())

  init(selected: Bool, cornerRadius: CGFloat = 12) {
    self.selected = selected
    self.cornerRadius = cornerRadius
    super.init(frame: .zero)
    layer?.addSublayer(plain)
    layer?.addSublayer(hairline)
    if let layer { embossed.install(in: layer) }
    layer?.addSublayer(tint)
    layer?.addSublayer(ring)
    for line in [ring, hairline] { line.fillColor = nil }
    ring.lineWidth = 1.5
    hairline.lineWidth = 0.5
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let dark = isDark
    let path = Shapes.continuous(bounds, radius: cornerRadius)
    for l in [plain, hairline, tint, ring] { l.frame = bounds }
    embossed.isHidden = !selected
    tint.isHidden = !(selected && dark)
    ring.isHidden = !selected
    plain.isHidden = selected
    hairline.isHidden = selected
    if selected {
      embossed.update(rect: bounds, cornerRadius: cornerRadius, fill: NSColor.raisedWhiteSelected.cgColor(in: appearance))
      tint.path = path
      tint.fillColor = SetupColors.accent.tint(.faint).cgColor(in: appearance)
      ring.path = SetupLayers.border(bounds, radius: cornerRadius, lineWidth: 1.5)
      ring.strokeColor = SetupColors.accent.cgColor(in: appearance)
    } else {
      plain.path = path
      plain.fillColor = Self.plainFill.cgColor(in: appearance)
      hairline.path = SetupLayers.border(bounds, radius: cornerRadius, lineWidth: 0.5)
      hairline.strokeColor = Self.hairline.cgColor(in: appearance)
    }
  }
}

/// A row to pick in the column (SetupPieces.swift's `SetupChoiceRow`): 56 pt, 10 pt in, its icon, 11 pt, a bold line
/// (13.5 pt semibold) over a plain one (11.5 pt gray) 1 pt apart, then a radio or a chevron on the right; on a choice's
/// card.
@MainActor
final class SetupChoiceRow: SetupBox {
  let leading: NSView
  let trailing: NSView
  private let card: SetupSelectableCard
  private let titleLabel: NSTextField
  private let detailLabel: NSTextField?
  /// The plain line, changed in place (a browser's late count).
  var detail: String? {
    get { detailLabel?.stringValue }
    set {
      guard let detailLabel, let newValue, newValue != detailLabel.stringValue else { return }
      detailLabel.stringValue = newValue
      needsLayout = true
    }
  }
  /// Picked: its card raised with the ring (a change redraws the card in place).
  var selected: Bool {
    get { card.selected }
    set { card.selected = newValue }
  }

  init(selected: Bool = false, title: String, detail: String? = nil, leading: NSView, trailing: NSView) {
    self.leading = leading
    self.trailing = trailing
    card = SetupSelectableCard(selected: selected, cornerRadius: 12)
    titleLabel = SetupText.line(title, size: 13.5, weight: .semibold)
    detailLabel = detail.map { SetupText.line($0, size: 11.5, color: .textSecondary) }
    super.init(frame: .zero)
    addSubview(card)
    addSubview(leading)
    addSubview(titleLabel)
    if let detailLabel { addSubview(detailLabel) }
    addSubview(trailing)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: DewType.height(56, lines: detailLabel == nil ? 1 : 2)) }
  override func height(width: CGFloat) -> CGFloat { DewType.height(56, lines: detailLabel == nil ? 1 : 2) }

  override func layout() {
    super.layout()
    card.frame = bounds
    titleLabel.textColor = .textPrimary
    detailLabel?.textColor = .textSecondary
    let ls = leading.intrinsicContentSize
    leading.frame = CGRect(x: 10, y: (bounds.height - ls.height) / 2, width: ls.width, height: ls.height)
    let ts = trailing.intrinsicContentSize
    trailing.frame = CGRect(x: bounds.width - 10 - ts.width, y: (bounds.height - ts.height) / 2, width: ts.width, height: ts.height)
    let textX = leading.frame.maxX + 11
    let textW = max(0, trailing.frame.minX - 11 - 4 - 11 - textX)
    let th = SetupText.size(titleLabel).height
    let dh = detailLabel.map { SetupText.size($0).height } ?? 0
    let block = th + (detailLabel == nil ? 0 : 1 + dh)
    var y = (bounds.height - block) / 2
    SetupText.place(titleLabel, x: textX, y: y, width: min(textW, SetupText.size(titleLabel).width))
    y += th + 1
    if let detailLabel { SetupText.place(detailLabel, x: textX, y: y, width: min(textW, SetupText.size(detailLabel).width)) }
  }
}

/// The check drawn as a stroke (SetupPieces.swift's `SetupCheckmark`): three points in its box, so it sits in the
/// middle of a small disc or box (the SF Symbol's baseline sat it low).
enum SetupCheckmark {
  static func path(in rect: CGRect) -> CGPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: rect.minX + rect.width * 0.24, y: rect.minY + rect.height * 0.50))
    path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.425, y: rect.minY + rect.height * 0.685))
    path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.76, y: rect.minY + rect.height * 0.285))
    return path
  }

  /// `.stroke(onAccent, style: StrokeStyle(lineWidth:, lineCap: .round, lineJoin: .round))` on a quiet shape layer.
  static func apply(to layer: CAShapeLayer, rect: CGRect, lineWidth: CGFloat, appearance: NSAppearance) {
    layer.path = path(in: rect)
    layer.fillColor = nil
    layer.strokeColor = SetupColors.onAccent.cgColor(in: appearance)
    layer.lineWidth = lineWidth
    layer.lineCap = .round
    layer.lineJoin = .round
  }
}

/// A single choice (SetupPieces.swift's `SetupRadio`). On: a mandarin disc with the drawn check (`SetupCheckmark`, at
/// least 1.75 pt, 12.5 % of its size) in the color on the accent; off: an empty ring, a line, 1.5 pt.
@MainActor
final class SetupRadio: SetupDecor {
  var on: Bool { didSet { if on != oldValue { needsLayout = true } } }
  let size: CGFloat
  private let ring = SetupLayers.quiet(StillShapeLayer())
  private let disc = SetupLayers.quiet(StillShapeLayer())
  private let check = SetupLayers.quiet(StillShapeLayer())

  init(on: Bool, size: CGFloat = 18) {
    self.on = on
    self.size = size
    super.init(frame: .zero)
    ring.fillColor = nil
    ring.lineWidth = 1.5
    for l in [ring, disc, check] { layer?.addSublayer(l) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var intrinsicContentSize: NSSize { NSSize(width: size, height: size) }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let box = CGRect(x: (bounds.width - size) / 2, y: (bounds.height - size) / 2, width: size, height: size)
    ring.frame = bounds
    ring.path = CGPath(ellipseIn: box.insetBy(dx: 0.75, dy: 0.75), transform: nil)
    ring.strokeColor = (on ? NSColor.clear : NSColor.line).cgColor(in: appearance)
    disc.frame = bounds
    disc.path = CGPath(ellipseIn: box, transform: nil)
    disc.fillColor = SetupColors.accent.cgColor(in: appearance)
    disc.isHidden = !on
    check.isHidden = !on
    check.frame = bounds
    if on { SetupCheckmark.apply(to: check, rect: box, lineWidth: max(1.75, size * 0.125), appearance: appearance) }
  }
}

/// A multiple-choice tick (SetupPieces.swift's `SetupCheckbox`): a rounded square (r 28 % of its size), so it never reads as
/// the rows' symbol discs. On: mandarin with the drawn check (`SetupCheckmark`, at least 1.65 pt, 14 % of its size);
/// off: a 1.5 pt strong line (strong enough to hold in a dimmed row).
@MainActor
final class SetupCheckbox: SetupDecor {
  var on: Bool { didSet { if on != oldValue { needsLayout = true } } }
  let size: CGFloat
  private let box = SetupLayers.quiet(StillShapeLayer())
  private let check = SetupLayers.quiet(StillShapeLayer())

  init(on: Bool, size: CGFloat = 14) {
    self.on = on
    self.size = size
    super.init(frame: .zero)
    box.lineWidth = 1.5
    layer?.addSublayer(box)
    layer?.addSublayer(check)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var intrinsicContentSize: NSSize { NSSize(width: size, height: size) }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let rect = CGRect(x: (bounds.width - size) / 2, y: (bounds.height - size) / 2, width: size, height: size)
    box.frame = bounds
    if on {
      box.path = Shapes.continuous(rect, radius: size * 0.28)
      box.fillColor = SetupColors.accent.cgColor(in: appearance)
      box.strokeColor = nil
    } else {
      box.path = SetupLayers.border(rect, radius: size * 0.28, lineWidth: 1.5)
      box.fillColor = nil
      box.strokeColor = NSColor.lineStrong.cgColor(in: appearance)
    }
    check.isHidden = !on
    check.frame = bounds
    if on { SetupCheckmark.apply(to: check, rect: rect, lineWidth: max(1.65, size * 0.14), appearance: appearance) }
  }
}

/// A switch, macOS's shape (SetupPieces.swift's `SetupSwitch`): 30 × 18, mandarin when on (Background 4 off), the
/// white 14 pt knob 2 pt in (black 20 % shadow, r1, 0.5 down); a flip slides it on ease-in-out 0.18 s.
@MainActor
final class SetupSwitch: SetupDecor {
  private(set) var on: Bool
  private let track = SetupLayers.quiet(StillLayer())
  private let knob = SetupLayers.quiet(StillShapeLayer())
  private var trackColor: CGColor?

  init(on: Bool) {
    self.on = on
    super.init(frame: .zero)
    track.cornerRadius = 9
    layer?.addSublayer(track)
    knob.fillColor = NSColor.white.cgColor  // color: the switch's white knob, macOS's own look
    knob.shadowColor = NSColor.black.cgColor
    knob.shadowOpacity = 0.2
    knob.shadowRadius = 1
    knob.path = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: 14, height: 14), transform: nil)
    knob.shadowPath = knob.path
    layer?.addSublayer(knob)
    knob.shadowOffset = Shadow.offset(down: 0.5, for: knob)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var intrinsicContentSize: NSSize { NSSize(width: 30, height: 18) }

  func update(on: Bool, animation: Animation?) {
    guard on != self.on else { return }
    self.on = on
    // `.animationWrapper(.easeInOut(duration: 0.18), value: on)`.
    place(animation: AnimationPolicy.app(.easeInOut(duration: 0.18)) ?? animation)
  }

  private func place(animation: Animation?) {
    track.frame = CGRect(x: 0, y: 0, width: 30, height: 18)
    let color = (on ? SetupColors.accent : NSColor.background4Glass).cgColor(in: effectiveAppearance)
    if trackColor == nil {
      track.backgroundColor = color
    } else if trackColor != color {
      LayerMotion.replace(track, "backgroundColor", to: color, animation: animation)
    }
    trackColor = color
    let frame = CGRect(x: on ? 30 - 2 - 14 : 2, y: 2, width: 14, height: 14)
    if knob.bounds.size == .zero {
      knob.frame = frame
    } else {
      LayerMotion.set(knob, frame: frame, animation: animation)
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    trackColor = nil
  }

  override func layout() {
    super.layout()
    place(animation: nil)
  }
}

/// A row's symbol on an 18 pt disc (SetupPieces.swift's `SetupRowBadge`, 9.5 pt semibold): the accent with the color on
/// it (the same badge marks its part of the app on the right); once it landed, the success color with its own on it.
@MainActor
final class SetupRowBadge: SetupDecor {
  let symbol: String
  let done: Bool
  private let disc = SetupLayers.quiet(StillShapeLayer())
  private let glyph = SetupLayers.quiet(StillLayer())

  init(symbol: String, done: Bool = false) {
    self.symbol = symbol
    self.done = done
    super.init(frame: .zero)
    layer?.addSublayer(disc)
    layer?.addSublayer(glyph)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var intrinsicContentSize: NSSize { NSSize(width: 18, height: 18) }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let box = CGRect(x: (bounds.width - 18) / 2, y: (bounds.height - 18) / 2, width: 18, height: 18)
    disc.frame = bounds
    disc.path = CGPath(ellipseIn: box, transform: nil)
    disc.fillColor = (done ? NSColor.success : SetupColors.accent).cgColor(in: appearance)
    if let g = SymbolImages.image(symbol, pointSize: 9.5, weight: .semibold, color: done ? .onSuccess : SetupColors.onAccent,
                                 appearance: appearance, scale: scale) {
      g.apply(to: glyph)
      glyph.frame = CGRect(x: box.midX - g.size.width / 2, y: box.midY - g.size.height / 2, width: g.size.width, height: g.size.height)
    }
  }
}

/// A small text button in a callout ("Try again", "Open Settings"; `SetupCalloutAction`).
struct SetupCalloutAction: Identifiable {
  /// `link`: mandarin text, side by side with the others. A wait's one row (three links crammed in one row would
  /// wrap): `filled`, the step to take, and `tinted` beside it, as small buttons; `quiet`, gray text at the
  /// row's end, the way out. (SetupPieces.swift's `SetupCalloutAction.Kind`.)
  enum Kind { case link, filled, tinted, quiet }
  let title: String
  let id: String
  var kind = Kind.link
  let run: () -> Void
}

/// A callout's action (`SetupPromptCallout.button`): a link (12 pt semibold, the accent), or, in a wait's one row, a
/// small button 24 pt high, r7: `filled` (the accent, its ink on it), `tinted` (Background 2, in the
/// primary ink), `quiet` (12 pt medium, secondary, no fill). One press per click (`guardsRepeatClick`).
@MainActor
final class SetupCalloutButton: SetupButton {
  let kind: SetupCalloutAction.Kind
  private let label: NSTextField
  private let fill = SetupLayers.quiet(StillLayer())

  init(_ action: SetupCalloutAction) {
    kind = action.kind
    label = SetupText.line(action.title, size: 12, weight: action.kind == .quiet ? .medium : .semibold, color: SetupColors.accent)
    super.init(press: action.kind == .link ? .plain : .signIn, action: action.run)
    guardsRepeatClick = true
    layer?.addSublayer(fill)
    addSubview(label)
    setAccessibilityLabel(action.title)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var intrinsicContentSize: NSSize {
    let s = SetupText.size(label)
    switch kind {
    case .link: return s
    case .filled, .tinted: return NSSize(width: s.width + 20, height: DewType.height(24))
    case .quiet: return NSSize(width: s.width, height: DewType.height(24))
    }
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    switch kind {
    // A link reads in the app's accent (deeper on light, readable), not the card's brand mandarin; a tinted action's
    // words are the primary label on its gray fill.
    case .link: label.textColor = .accentMain
    case .tinted: label.textColor = .textPrimary
    case .filled: label.textColor = SetupColors.onAccent
    case .quiet: label.textColor = .textSecondary
    }
    // The layer's own background in Core Animation's continuous corner (Shapes.fill); none for a link or quiet one.
    Shapes.fill(fill, bounds, radius: 7)
    fill.backgroundColor = kind == .filled ? SetupColors.accent.cgColor(in: appearance)
      : kind == .tinted ? NSColor.background2Glass.cgColor(in: appearance) : nil
    let s = SetupText.size(label)
    SetupText.place(label, x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
  }
}

/// What macOS is about to ask, said before it asks (or, green, what happened; or what went wrong and what to do)
/// (SetupPieces.swift's `SetupPromptCallout`): the icon (9.5 pt bold) on an 18 pt disc on the title's line, 9 pt, a bold
/// line (12.5 pt semibold, at least 18 pt) over a plain one 2 pt down (11.5 pt gray, 2 pt line spacing; it takes
/// **bold**), its actions under them (`SetupCalloutButton`); 10 pt in on the left, 12 on the right, 12 above and
/// below, on the list's own neutral glass (r11, `raisedWhite`) with only its edge tinted (the disc's
/// color at 35 %, 1 pt).
@MainActor
final class SetupPromptCallout: SetupBox {
  let icon: String
  let done: Bool
  private let backdrop = SetupLayers.quiet(StillLayer())
  private let edge = SetupLayers.quiet(StillShapeLayer())
  private let disc = SetupLayers.quiet(StillShapeLayer())
  private let glyph = SetupLayers.quiet(StillLayer())
  private let titleLabel: NSTextField
  private let detailLabel: NSTextField
  /// A line under the title (`detail`, optional now: a callout can be its title alone).
  private let hasDetail: Bool
  private let actionButtons: [SetupCalloutButton]

  init(icon: String, title: String, detail: String? = nil, done: Bool = false, actions: [SetupCalloutAction] = []) {
    self.icon = icon
    self.done = done
    let detail = detail ?? ""
    hasDetail = !detail.isEmpty
    titleLabel = SetupText.wrapping(title, size: 12.5, weight: .semibold)
    func detailText() -> NSAttributedString {
      let text = NSMutableAttributedString(attributedString: SetupText.markdown(detail, size: 11.5, color: .textSecondary))
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineSpacing = 2  // `.lineSpacing(2)`
      text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
      return text
    }
    let detailLabel = SetupText.wrapping(detailText())
    self.detailLabel = detailLabel
    // Its words made again at a new Text size (the bold runs are sized with them).
    DewType.observe(detailLabel) { [weak detailLabel] in detailLabel?.attributedStringValue = detailText() }
    actionButtons = actions.map { action in
      let button = SetupCalloutButton(action)
      ViewAnchors.tag(button, "setup.callout.\(action.id)")
      return button
    }
    super.init(frame: .zero)
    edge.fillColor = nil
    edge.lineWidth = 1
    for l in [backdrop, edge, disc, glyph] { layer?.addSublayer(l) }
    addSubview(titleLabel)
    addSubview(detailLabel)
    detailLabel.isHidden = !hasDetail
    for button in actionButtons { addSubview(button) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// Links only: side by side, 14 apart, 5 under the text. Buttons: 8 apart, 10 under it, the quiet ones at the row's end.
  private var linksOnly: Bool { actionButtons.allSatisfy { $0.kind == .link } }

  private func textBlock(width: CGFloat) -> (title: CGFloat, detail: CGFloat, actions: CGFloat) {
    let tw = max(0, width - 10 - 18 - 9 - 12)
    let actions = actionButtons.map { $0.intrinsicContentSize.height }.max().map { $0 + (linksOnly ? 5 : 10) } ?? 0
    // The detail 2 pt under the title (`.padding(.top, 2)`), when there is one.
    return (max(18, SetupText.height(titleLabel, width: tw)), hasDetail ? 2 + SetupText.height(detailLabel, width: tw) : 0, actions)
  }

  override func height(width: CGFloat) -> CGFloat {
    let t = textBlock(width: width)
    return t.title + t.detail + t.actions + 24
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let tint: NSColor = done ? .success : SetupColors.accent
    Shapes.fill(backdrop, bounds, radius: 11)
    backdrop.backgroundColor = NSColor.raisedWhite.cgColor(in: appearance)
    edge.frame = bounds
    edge.path = SetupLayers.border(bounds, radius: 11, lineWidth: 1)
    edge.strokeColor = tint.tint(.strong).cgColor(in: appearance)
    let t = textBlock(width: bounds.width)
    let top: CGFloat = 12
    // The disc on the title's line (18 pt, its glyph 9.5 pt bold), not floating in the middle of a tall callout.
    let discRect = CGRect(x: 10, y: top, width: 18, height: 18)
    disc.frame = bounds
    disc.path = CGPath(ellipseIn: discRect, transform: nil)
    disc.fillColor = tint.cgColor(in: appearance)
    if let g = SymbolImages.image(icon, pointSize: 9.5, weight: .bold, color: done ? .onSuccess : SetupColors.onAccent, appearance: appearance, scale: scale) {
      g.apply(to: glyph)
      // Centered by eye, not by its box (`SetupCalloutGlyph`).
      let nudge = SetupCalloutGlyph.offset(icon)
      glyph.frame = CGRect(x: discRect.midX - g.size.width / 2 + nudge.width, y: discRect.midY - g.size.height / 2 + nudge.height,
                           width: g.size.width, height: g.size.height)
    }
    let x: CGFloat = 10 + 18 + 9
    let w = max(0, bounds.width - x - 12)
    var y = top
    titleLabel.textColor = .textPrimary
    let th = SetupText.height(titleLabel, width: w)
    SetupText.place(titleLabel, x: x, y: y + (t.title - th) / 2, width: w, height: th)
    y += t.title
    if hasDetail { SetupText.place(detailLabel, x: x, y: y + 2, width: w, height: t.detail - 2) }
    y += t.detail + (linksOnly ? 5 : 10)
    let rowHeight = actionButtons.map { $0.intrinsicContentSize.height }.max() ?? 0
    var ax = x
    for button in actionButtons where button.kind != .quiet {
      let s = button.intrinsicContentSize
      button.frame = CGRect(x: ax, y: y + (rowHeight - s.height) / 2, width: s.width, height: s.height)
      ax += s.width + (linksOnly ? 14 : 8)
    }
    var qx = x + w
    for button in actionButtons.reversed() where button.kind == .quiet {
      let s = button.intrinsicContentSize
      qx -= s.width
      button.frame = CGRect(x: qx, y: y + (rowHeight - s.height) / 2, width: s.width, height: s.height)
      qx -= 8
    }
  }
}

/// A plain text button in the accent (a callout's actions: 12 pt semibold).
@MainActor
final class SetupTextButton: SetupButton {
  private let label: NSTextField

  init(title: String, action: @escaping () -> Void) {
    label = SetupText.line(title, size: 12, weight: .semibold, color: .accentMain)
    super.init(press: .plain, action: action)
    addSubview(label)
    setAccessibilityLabel(title)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var intrinsicContentSize: NSSize { SetupText.size(label) }

  override func layout() {
    super.layout()
    label.textColor = .accentMain
    SetupText.place(label, x: 0, y: 0, width: bounds.width, height: bounds.height)
  }
}

/// An app's icon, a browser's or Dew's (SetupPieces.swift's `SetupAppIcon`). macOS 26 icons have a translucent plate (it
/// goes gray over dark glass): a white one under it (92 % in dark), 80 % of its size in the icon's shape, and a soft edge
/// (black 14 %) so a white plate still holds on a white row. No image: a rounded Background 2 well with a symbol.
@MainActor
final class SetupAppIcon: SetupDecor {
  var image: NSImage? { didSet { if image !== oldValue { needsLayout = true } } }
  let size: CGFloat
  let fallback: String
  private let body = SetupLayers.quiet(StillLayer())
  private let plate = SetupLayers.quiet(StillLayer())
  private let picture = SetupLayers.quiet(StillLayer())
  private let well = SetupLayers.quiet(StillLayer())
  private let glyph = SetupLayers.quiet(StillLayer())

  init(image: NSImage?, size: CGFloat = 28, fallback: String = "globe") {
    self.image = image
    self.size = size
    self.fallback = fallback
    super.init(frame: .zero)
    body.addSublayer(plate)
    body.addSublayer(picture)
    picture.contentsGravity = .resize
    layer?.addSublayer(body)
    layer?.addSublayer(well)
    layer?.addSublayer(glyph)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var intrinsicContentSize: NSSize { NSSize(width: size, height: size) }

  /// The app at `url`'s icon (Launch Services).
  static func image(at url: URL?) -> NSImage? {
    guard let url else { return nil }
    return NSWorkspace.shared.icon(forFile: url.path)
  }

  /// Dew's own.
  static var dew: NSImage? { NSApp.applicationIconImage }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let box = CGRect(x: (bounds.width - size) / 2, y: (bounds.height - size) / 2, width: size, height: size)
    body.isHidden = image == nil
    well.isHidden = image != nil
    glyph.isHidden = image != nil
    if let image {
      body.frame = bounds
      body.shadowColor = NSColor.black.cgColor
      body.shadowOpacity = 0.14
      body.shadowRadius = size / 40 + 0.6
      body.shadowOffset = Shadow.offset(down: size / 60 + 0.3, for: body)
      let plateSide = size * 0.8
      Shapes.fill(plate, CGRect(x: box.midX - plateSide / 2, y: box.midY - plateSide / 2, width: plateSide, height: plateSide),
                      radius: plateSide * 0.225)
      plate.backgroundColor = NSColor.white.withAlphaComponent(isDark ? 0.92 : 1).cgColor   // color: an app icon's own plate
      picture.frame = box
      picture.contents = image.layerContents(forContentsScale: scale)
      picture.contentsScale = scale
    } else {
      Shapes.fill(well, box, radius: size * 0.22)
      well.backgroundColor = NSColor.background2Glass.cgColor(in: appearance)
      if let g = SymbolImages.image(fallback, pointSize: size * 0.45, color: .textSecondary, appearance: appearance, scale: scale) {
        g.apply(to: glyph)
        glyph.frame = CGRect(x: box.midX - g.size.width / 2, y: box.midY - g.size.height / 2, width: g.size.width, height: g.size.height)
      }
    }
  }
}

/// The first three of the browsers it stands for, fanned out and overlapping in an icon's place (SetupPieces.swift's
/// `SetupIconCluster`; the "More browsers" row): the first in front, lower
/// and centered, the next two tilted 9° behind it, left and right. Sized so a tilted back icon's corner stays inside the
/// slot: its half-diagonal reach is icon/2 × (cos 9° + sin 9°) ≈ 0.332 × size, plus its 0.168 × size offset = 0.5 × size.
@MainActor
final class SetupIconCluster: SetupDecor {
  let size: CGFloat
  private var holders: [(view: SetupDecor, angle: CGFloat, center: CGPoint)] = []

  init(images: [NSImage?], size: CGFloat = 32) {
    self.size = size
    super.init(frame: .zero)
    let icon = size * 0.58
    // Back left, back right, then the first one in front.
    let slots: [(x: CGFloat, y: CGFloat, angle: CGFloat)] = [(-0.168, -0.09, -9), (0.168, -0.09, 9), (0, 0.12, 0)]
    for index in [1, 2, 0] where index < images.count {
      let slot = slots[index == 0 ? 2 : index - 1]
      let holder = SetupDecor()
      holder.layer?.shadowColor = NSColor.black.cgColor
      holder.layer?.shadowOpacity = index == 0 ? 0.22 : 0.12
      holder.layer?.shadowRadius = index == 0 ? 1.6 : 1
      holder.layer?.shadowOffset = Shadow.offset(down: 0.8, for: holder.layer)
      let app = SetupAppIcon(image: images[index], size: icon, fallback: "globe")
      app.frame = CGRect(x: 0, y: 0, width: icon, height: icon)
      holder.addSubview(app)
      addSubview(holder)
      holders.append((holder, slot.angle, CGPoint(x: size / 2 + slot.x * size, y: size / 2 + slot.y * size)))
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var intrinsicContentSize: NSSize { NSSize(width: size, height: size) }

  override func layout() {
    super.layout()
    let icon = size * 0.58
    let origin = CGPoint(x: (bounds.width - size) / 2, y: (bounds.height - size) / 2)
    for holder in holders {
      holder.view.frame = CGRect(x: origin.x + holder.center.x - icon / 2, y: origin.y + holder.center.y - icon / 2, width: icon, height: icon)
      if let layer = holder.view.layer {
        layer.transform = SetupLayers.rotation(holder.angle, of: layer, size: holder.view.bounds.size)
      }
    }
  }
}

/// A setup list's scroll view with no scroller: `onScroll` runs whenever its clip view's bounds change (a scroll, a settle,
/// a key view brought into view), from the clip view itself (`reflectScrolledClipView`), so nothing outlives it.
@MainActor
class SetupScrollView: NSScrollView {
  var onScroll: (() -> Void)?

  override init(frame: NSRect) {
    super.init(frame: frame)
    drawsBackground = false
    hasVerticalScroller = false
    hasHorizontalScroller = false
    borderType = .noBorder
    horizontalScrollElasticity = .none
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func reflectScrolledClipView(_ clipView: NSClipView) {
    super.reflectScrolledClipView(clipView)
    onScroll?()
  }
}

/// A scroll view with no scroller that settles on a row's top once a scroll ends (rows `rowHeight` tall), the end of
/// the list a target too (a window that isn't a whole number of rows still shows its last row whole). A bounce only
/// when the content is taller. The end of a scroll: a trackpad's fingers lifting with no momentum after them, or its
/// momentum ending; a mouse wheel (no phases) once no notch came for a moment. Fingers resting on the trackpad never
/// settle it, and any new scroll stops a settle where it is.
@MainActor
final class SetupSnappingScrollView: SetupScrollView {
  /// The row's height, read at each snap (it grows with Text size).
  private let rowHeightNow: @MainActor () -> CGFloat
  private var rowHeight: CGFloat { rowHeightNow() }
  /// The settle waiting to start: a mouse wheel's pause, or a trackpad's fingers lifting while momentum may still follow.
  private var pendingSettle: DispatchWorkItem?
  /// A settle on its way (its bounds animating), by number: a stopped one's completion leaves a newer one alone.
  private var settling = false
  private var settleNumber = 0

  init(rowHeight: @escaping @autoclosure @MainActor () -> CGFloat) {
    self.rowHeightNow = rowHeight
    super.init(frame: .zero)
    verticalScrollElasticity = .allowed
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  // Pointer action: none — the list scrolls as any list, then settles on a row
  override func scrollWheel(with event: NSEvent) {
    pendingSettle?.cancel()
    pendingSettle = nil
    stopSettle()
    let before = contentView.bounds.minY
    super.scrollWheel(with: event)
    // A scroll AppKit's own scrolling left where it was (the E2E's sent trackpad scrolls): the list takes its delta
    // itself, within its ends. Not a gesture's first event, which AppKit takes without moving.
    if contentView.bounds.minY == before, event.scrollingDeltaY != 0, event.phase != .began {
      let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * verticalLineScroll
      let y = min(maxY, max(0, before - delta))
      if y != before {
        contentView.scroll(to: CGPoint(x: contentView.bounds.minX, y: y))
        reflectScrolledClipView(contentView)
      }
    }
    if event.momentumPhase == .ended {
      snap()
    } else if event.phase == .ended || event.phase == .cancelled {
      // The fingers lifted: momentum, if it comes, starts on the next frame or so (its first event cancels this).
      later(0.05)
    } else if event.phase.isEmpty && event.momentumPhase.isEmpty {
      // A mouse wheel: no end comes, so the end is a moment with no notch.
      later(0.12)
    }
  }

  private var maxY: CGFloat { max(0, (documentView?.frame.height ?? 0) - contentView.bounds.height) }

  private func later(_ delay: TimeInterval) {
    let work = DispatchWorkItem { [weak self] in
      MainActor.assumeIsolated {
        self?.pendingSettle = nil
        self?.snap()
      }
    }
    pendingSettle = work
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
  }

  /// A new scroll during a settle: the list stays where the settle had it (an animator's zero-length change ends its
  /// animation there).
  private func stopSettle() {
    guard settling else { return }
    settling = false
    let clip = contentView
    let here = clip.bounds.origin
    NSAnimationContext.runAnimationGroup { context in
      context.duration = 0
      clip.animator().setBoundsOrigin(here)
    }
    clip.setBoundsOrigin(here)
    reflectScrolledClipView(clip)
  }

  /// The focus came to `view` (`SetupButton.becomeFirstResponder`): a settle waiting or on its way stops, and the
  /// list goes straight to the settle target nearest where it is that shows the whole row, so no settle pulls the row
  /// back under an edge in a short window.
  func reveal(_ view: NSView) {
    guard let document = documentView, view.isDescendant(of: document) else { return }
    pendingSettle?.cancel()
    pendingSettle = nil
    stopSettle()
    let clip = contentView
    let row = view.convert(view.bounds, to: document)
    let y = Self.revealTarget(y: clip.bounds.minY, visible: clip.bounds.height, row: row.minY...row.maxY, maxY: maxY, rowHeight: rowHeight)
    guard abs(y - clip.bounds.minY) > 0.5 else { return }
    clip.scroll(to: CGPoint(x: clip.bounds.minX, y: y))
    reflectScrolledClipView(clip)
  }

  /// The settle target (a row top, or the end) nearest `y` that shows all of `row`; the row's top (within the ends) when
  /// none does (a window shorter than the row).
  static func revealTarget(y: CGFloat, visible: CGFloat, row: ClosedRange<CGFloat>, maxY: CGFloat, rowHeight: CGFloat) -> CGFloat {
    guard rowHeight > 0 else { return y }
    var targets = stride(from: CGFloat(0), through: maxY, by: rowHeight).map { $0 }
    targets.append(maxY)
    let showing = targets.filter { $0 <= row.lowerBound + 0.5 && $0 + visible >= row.upperBound - 0.5 }
    guard let best = showing.min(by: { abs($0 - y) < abs($1 - y) }) else { return min(maxY, max(0, row.lowerBound)) }
    return best
  }

  /// The row top or the end nearest to where it is.
  static func target(y: CGFloat, maxY: CGFloat, rowHeight: CGFloat) -> CGFloat {
    let row = max(0, (y / rowHeight).rounded() * rowHeight)
    return abs(maxY - y) < abs(row - y) ? maxY : min(maxY, row)
  }

  private func snap() {
    let clip = contentView
    let y = clip.bounds.minY
    let maxY = maxY
    // Past an end, the bounce brings it back to that end.
    guard y >= 0, y <= maxY else { return }
    let target = Self.target(y: y, maxY: maxY, rowHeight: rowHeight)
    guard abs(target - y) > 0.5 else { return }
    let point = CGPoint(x: clip.bounds.minX, y: target)
    guard AnimationPolicy.app.enabled else {
      clip.scroll(to: point)
      reflectScrolledClipView(clip)
      return
    }
    settling = true
    settleNumber += 1
    let number = settleNumber
    NSAnimationContext.runAnimationGroup { context in
      // The settle is the system's scroll settle (0.2 s ease-out), which the app's `Motion` doesn't scale.
      // motion: as designed, the system's scroll settle.
      context.duration = 0.2
      context.timingFunction = CAMediaTimingFunction(name: .easeOut)
      clip.animator().setBoundsOrigin(point)
    } completionHandler: { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.settleNumber == number else { return }
        self.settling = false
        self.reflectScrolledClipView(self.contentView)
      }
    }
  }
}

/// A list's well (SetupPieces.swift's `SetupListWell`: What comes over's rows): r12, `raisedWhite` with a `line`
/// hairline.
@MainActor
final class SetupListWell: SetupDecor {
  private let shape = SetupLayers.quiet(StillLayer())
  private let hairline = SetupLayers.quiet(StillShapeLayer())

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    hairline.fillColor = nil
    hairline.lineWidth = 0.5
    layer?.addSublayer(shape)
    layer?.addSublayer(hairline)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    Shapes.fill(shape, bounds, radius: 12)
    shape.backgroundColor = NSColor.raisedWhite.cgColor(in: appearance)
    hairline.frame = bounds
    hairline.path = SetupLayers.border(bounds, radius: 12, lineWidth: 0.5)
    hairline.strokeColor = NSColor.line.cgColor(in: appearance)
  }
}

/// A favicon as the app preview draws them (Account/SignInAppPreview.swift's `PreviewFavicon`, for the setup's column:
/// Pick your apps' tiles, The basics' values): a bundled one (`signin-fav-<name>`), a page's (the app's favicon cache, else
/// Google's service for the site, as the sidebar's rows; `app.fill` at 10 % while there's none), or Dew's; clipped to the
/// favicon's continuous corner (3.2 pt at 15 pt). Marks that vanish on dark glass get a small white plate under them in
/// dark (`forcesLight`: never, as under `.environment(\.colorScheme, .light)`).
@MainActor
final class SetupFaviconView: SetupDecor {
  var icon: SetupPreviewSpec.Icon { didSet { if icon != oldValue { observe() } } }
  var size: CGFloat { didSet { needsLayout = true; invalidateIntrinsicContentSize() } }
  let forcesLight: Bool
  private let clip = SetupLayers.quiet(StillLayer())
  private let plate = SetupLayers.quiet(StillLayer())
  private let picture = SetupLayers.quiet(StillLayer())
  private var observation: StateObservation?
  /// The page's favicon and Dew's logo (the icon picked and the Mac's look) as `observation` last read them (layout draws
  /// these, never the favicon cache or the icon pick).
  private var shownSite: NSImage?
  private var shownLogo: (icon: String, dark: Bool)?

  /// Favicons that vanish on dark glass (a dark mark on no plate).
  private static let darkInk: Set<String> = ["verge", "perplexity", "x", "github", "notion"]

  // text-size: the caller gives its side (a picture tile's icon), Default when not.
  init(_ icon: SetupPreviewSpec.Icon, size: CGFloat = Metrics.faviconSize, forcesLight: Bool = false) {
    self.icon = icon
    self.size = size
    self.forcesLight = forcesLight
    super.init(frame: .zero)
    clip.masksToBounds = true
    clip.cornerCurve = .continuous
    plate.backgroundColor = NSColor.white.cgColor  // color: a light plate under a favicon's own colors
    picture.contentsGravity = .resize
    clip.addSublayer(plate)
    clip.addSublayer(picture)
    layer?.addSublayer(clip)
    observe()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var intrinsicContentSize: NSSize { NSSize(width: size, height: size) }

  override func removeFromSuperview() {
    observation?.cancel()
    observation = nil
    super.removeFromSuperview()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil, observation == nil { observe() }
  }

  private func observe() {
    observation?.cancel()
    observation = nil
    take()
    if case .site = icon {
      observation = StateObservation(value: { [weak self] in self?.siteImage }, changed: { [weak self] _ in self?.take(); self?.needsLayout = true })
    } else if case .dew = icon {
      observation = StateObservation(value: { SetupLogo.shown }, changed: { [weak self] _ in self?.take(); self?.needsLayout = true })
    }
    needsLayout = true
  }

  /// What the icon shows now: the page's favicon (`.site`), Dew's logo (`.dew`).
  private func take() {
    shownSite = siteImage
    if case .dew = icon { shownLogo = SetupLogo.pick } else { shownLogo = nil }
  }

  private var siteImage: NSImage? {
    guard case let .site(page, favicon) = icon else { return nil }
    return FaviconLoader.shared.rowImage(engineImage: nil, faviconURL: favicon, pageURL: page, isPrivate: false)
  }

  private var needsPlate: Bool {
    switch icon {
    case .asset(let name): return Self.darkInk.contains(name)
    case .site(let page, _): return SetupPreviewSpec.bundledFavicon(for: page).map(Self.darkInk.contains) ?? false
    case .dew: return false
    }
  }

  override func layout() {
    super.layout()
    let box = CGRect(x: (bounds.width - size) / 2, y: (bounds.height - size) / 2, width: size, height: size)
    let plated = !forcesLight && isDark && needsPlate
    clip.frame = box
    // text-size: a favicon's corner as a share of its side (a ratio, not a size).
    clip.cornerRadius = Metrics.faviconCornerRadius * size / Metrics.faviconSize
    plate.isHidden = !plated
    plate.frame = clip.bounds
    let side = plated ? size * 0.78 : size
    picture.frame = CGRect(x: (size - side) / 2, y: (size - side) / 2, width: side, height: side)
    picture.opacity = 1
    switch icon {
    case .asset(let name):
      picture.contents = NSImage(named: "signin-fav-\(name)")?.layerContents(forContentsScale: scale)
    case .dew:
      picture.contents = shownLogo.flatMap { SetupLogo.image(points: side, scale: scale, pick: $0) }
    case .site:
      if let image = shownSite {
        picture.contents = image.layerContents(forContentsScale: scale)
      } else {
        let appearance = forcesLight ? (NSAppearance(named: .aqua) ?? effectiveAppearance) : effectiveAppearance
        picture.contents = SymbolImages.image("app.fill", pointSize: side, color: .textPrimary, appearance: appearance, scale: scale)?.image
        picture.opacity = 0.1
      }
    }
    picture.contentsScale = scale
  }
}
