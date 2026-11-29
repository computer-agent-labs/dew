import AppKit
import DewCore
import QuartzCore

// The parts of the setup's steps (Onboarding/SetupPieces.swift, in AppKit and Core Animation): the sign-in's card,
// with the step on the left (its header, title, content, then the actions at the
// bottom) and the app as glass on the right. The look is the sign-in card's (`TwinSignInCard`): its glass, type, colours
// and press. Every view here is flipped, layer-backed and laid out by hand; a sublayer's shadow offset is top-down.

/// The setup's colours beyond the card's (`SetupColors`, as NSColor): the accent and what sits on it, the glass fills'
/// ink and paper.
enum TwinSetupColors {
  /// The AI symbols: the spark's fig (`SignInCardColors.fig`), its light value in both appearances.
  static let fig = BrandColor.fig.nsColor(dark: false)
  /// A badge's, a radio's, a check's, a switch's and the current step's fill; the picked card's ring (the design system's
  /// mandarin, `TwinSignInCard.accent`).
  static let accent = BrandColor.mandarin.nsColor
  /// A badge's symbol, a radio's and a check's tick (`TwinSignInCard.onAccent`).
  static let onAccent = NSColor.staticBackground
  /// The card's static backgrounds (`Palette`), for glass filled like the frame.
  static let paper = BrandColor.zero.nsColor(dark: false)
  static let ink = BrandColor.zero.nsColor(dark: true)
}

/// The setup's sizes (`SetupMetrics`).
enum TwinSetupMetrics {
  /// The card (the window).
  static let cardSize = Metrics.signInWindowSize
  /// `SignInCardMetrics.columnWidth` (`TwinSignInCard.columnWidth`).
  static let columnWidth: CGFloat = 310
  /// The room kept under the main action for a quiet one, so the main action sits in one place on every step.
  static let secondaryRoom: CGFloat = 34
}

// MARK: - The kit the setup's views share

/// A setup view: flipped, layer-backed, laid out again when the appearance changes (its layers' colours are resolved in
/// it), and a stack row (`TwinListRow`) at the height it asks for.
@MainActor
class TwinSetupBox: NSView, TwinListRow {
  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  var isDark: Bool { ColorMath.isDark(effectiveAppearance) }
  var scale: CGFloat { window?.backingScaleFactor ?? 2 }

  /// Its height at `width` (SwiftUI's ideal size): its intrinsic height, else its fitting size's.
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
class TwinSetupDecor: TwinSetupBox {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Layers without implicit animations (a change shows at once unless the twin animates it, `TwinLayerMotion`).
@MainActor
enum TwinSetupLayers {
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

  /// SwiftUI's `strokeBorder(lineWidth:)`: the line inside `rect`'s continuous rounded shape.
  static func border(_ rect: CGRect, radius: CGFloat, lineWidth: CGFloat) -> CGPath {
    TwinShapes.continuous(rect.insetBy(dx: lineWidth / 2, dy: lineWidth / 2), radius: max(0, radius - lineWidth / 2))
  }

  /// A rotation by `degrees` (clockwise on screen, as SwiftUI's `rotationEffect`) about the middle of a `size` layer.
  static func rotation(_ degrees: CGFloat, of layer: CALayer, size: CGSize) -> CATransform3D {
    let pivot = CGPoint(x: (0.5 - layer.anchorPoint.x) * size.width, y: (0.5 - layer.anchorPoint.y) * size.height)
    var t = CATransform3DMakeTranslation(pivot.x, pivot.y, 0)
    t = CATransform3DRotate(t, degrees * .pi / 180, 0, 0, 1)
    return CATransform3DTranslate(t, -pivot.x, -pivot.y, 0)
  }
}

/// SwiftUI's `Text` as AppKit labels: a label's cell pads its text 2 pt either side (one-line ones are `TwinLabel`,
/// whose natural width keeps that on macOS 27), so the text's
/// own box is placed and measured here.
@MainActor
enum TwinSetupText {
  /// One line (`lineLimit(1)`), cut short at its end.
  static func line(_ text: String, font: NSFont, color: NSColor = .labelColor) -> NSTextField {
    let label = TwinLabel(labelWithString: text)
    label.font = font
    label.textColor = color
    label.lineBreakMode = .byTruncatingTail
    label.maximumNumberOfLines = 1
    label.cell?.truncatesLastVisibleLine = true
    return label
  }

  /// Wrapping text (no line limit, `fixedSize(horizontal: false, vertical: true)`).
  static func wrapping(_ text: String, font: NSFont, color: NSColor = .labelColor, lineSpacing: CGFloat = 0) -> NSTextField {
    let label = NSTextField(wrappingLabelWithString: "")
    label.isSelectable = false  // as today's `Text` (`wrappingLabelWithString` makes it selectable)
    set(label, text, font: font, color: color, lineSpacing: lineSpacing)
    return label
  }

  static func wrapping(_ attributed: NSAttributedString) -> NSTextField {
    let label = NSTextField(wrappingLabelWithString: "")
    label.isSelectable = false
    label.attributedStringValue = attributed
    return label
  }

  /// Sets a wrapping label's text (with `lineSpacing`, SwiftUI's `.lineSpacing`).
  static func set(_ label: NSTextField, _ text: String, font: NSFont, color: NSColor, lineSpacing: CGFloat = 0) {
    if lineSpacing == 0 {
      label.font = font
      label.textColor = color
      label.stringValue = text
    } else {
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineSpacing = lineSpacing
      label.attributedStringValue = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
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

  /// `Text(LocalizedStringKey(text))`'s markdown as the setup uses it: `**bold**` runs.
  static func markdown(_ text: String, font: NSFont, color: NSColor) -> NSAttributedString {
    let bold = NSFont.systemFont(ofSize: font.pointSize, weight: .bold)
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
protocol TwinSetupLeavable: AnyObject {
  var isLeaving: Bool { get set }
}

/// A column's content that stretches (a `frame(maxHeight:)`, a scroll view): the column gives it the room between the
/// title and the actions, less the spacer's 10 pt, within this range.
@MainActor
protocol TwinSetupFlexible: NSView {
  func heightRange(width: CGFloat) -> ClosedRange<CGFloat>
}

/// SwiftUI's transitions on Core Animation: a view fades (and moves, or scales from its middle) in when it's added, and
/// out before it's taken away.
@MainActor
enum TwinSetupTransition {
  /// Fades `view` in from `dx` across and `scale` (at once with no animation, or animations off). `gated` as
  /// `TwinLayerMotion`'s: false for the transition's own animation (`.transition(x.animation(a))`), which SwiftUI runs
  /// whatever the transaction says, so also with animations off (the policy only takes the transaction's animation away).
  static func insert(_ view: NSView, animation: Animation?, dx: CGFloat = 0, scale: CGFloat = 1, gated: Bool = true) {
    TwinSetupKeyboardLoop.restore(view)
    guard let animation, !gated || AnimationPolicy.app.enabled, let layer = view.layer else { return }
    let fade = animation.caAnimation(keyPath: "opacity", in: layer)
    if let basic = fade as? CABasicAnimation {
      basic.fromValue = 0
      basic.toValue = layer.opacity
      basic.fillMode = .backwards
      layer.add(basic, forKey: "twin.transition.opacity")
    }
    if dx != 0 || scale != 1 {
      let from = PeekSpring.transform(scale: CGSize(width: scale, height: scale), of: layer, size: view.bounds.size)
      let move = animation.caAnimation(keyPath: "transform", in: layer)
      if let basic = move as? CABasicAnimation {
        basic.fromValue = NSValue(caTransform3D: CATransform3DConcat(from, CATransform3DMakeTranslation(dx, 0, 0)))
        basic.toValue = NSValue(caTransform3D: layer.transform)
        basic.fillMode = .backwards
        layer.add(basic, forKey: "twin.transition.transform")
      }
    }
  }

  /// Fades `view` out (to `scale` from its middle), then takes it away; at once with no animation or animations off
  /// (`gated`: as `insert`'s). Its keyboard stops go at once (`TwinSetupKeyboardLoop.retire`), not after the fade.
  static func remove(_ view: NSView, animation: Animation?, scale: CGFloat = 1, gated: Bool = true) {
    TwinSetupKeyboardLoop.retire(view)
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
      layer.add(basic, forKey: "twin.transition.opacity")
    }
    if scale != 1 {
      let target = PeekSpring.transform(scale: CGSize(width: scale, height: scale), of: layer, size: view.bounds.size)
      let move = animation.caAnimation(keyPath: "transform", in: layer)
      if let basic = move as? CABasicAnimation {
        basic.fromValue = NSValue(caTransform3D: layer.transform)
        basic.toValue = NSValue(caTransform3D: target)
        layer.transform = target
        layer.add(basic, forKey: "twin.transition.transform")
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
/// Dark as on the Dock (`TwinSignInLogo`'s).
@MainActor
enum TwinSetupLogo {
  static func image() -> CGImage? {
    let icons = AppIconController.shared
    let choice = icons.choice.rawValue
    guard let image = DewImage.nsImage(named: choice == "dew" ? "logo_icon" : "logo_icon_\(choice)") else { return nil }
    var cg: CGImage?
    NSAppearance(named: icons.macDark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
      cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
    return cg
  }

  /// Reads what the logo shows (for an observation).
  static func observe() {
    _ = AppIconController.shared.choice
    _ = AppIconController.shared.macDark
  }

  /// What the logo shows, as one value (for a value-compared observation; the port rule: a view sets its picture
  /// there, never in `layout()`).
  static var shown: String { "\(AppIconController.shared.choice.rawValue)|\(AppIconController.shared.macDark)" }
}

/// An SF Symbol (`Image(systemName:)` with `.font(.system(size:weight:))`, a colour and an optional `.frame(width:)`),
/// centred in its box.
@MainActor
final class TwinSetupSymbol: TwinSetupDecor {
  var name: String { didSet { changed() } }
  var pointSize: CGFloat { didSet { changed() } }
  var weight: NSFont.Weight { didSet { changed() } }
  var color: NSColor { didSet { needsLayout = true } }
  var frameWidth: CGFloat?
  private let glyph = TwinSetupLayers.quiet(TwinStillLayer())

  init(_ name: String, pointSize: CGFloat, weight: NSFont.Weight = .regular, color: NSColor, frameWidth: CGFloat? = nil) {
    self.name = name
    self.pointSize = pointSize
    self.weight = weight
    self.color = color
    self.frameWidth = frameWidth
    super.init(frame: .zero)
    layer?.addSublayer(glyph)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private func changed() {
    invalidateIntrinsicContentSize()
    needsLayout = true
  }

  private func render() -> TwinSymbols.Rendered? {
    TwinSymbols.image(name, pointSize: pointSize, weight: weight, color: color, appearance: effectiveAppearance, scale: scale)
  }

  override var intrinsicContentSize: NSSize {
    let size = render()?.size ?? CGSize(width: pointSize, height: pointSize)
    return NSSize(width: frameWidth ?? size.width, height: size.height)
  }

  override func layout() {
    super.layout()
    guard let g = render() else { TwinSymbols.clear(glyph); glyph.contents = nil; return }
    TwinSymbols.clear(glyph); glyph.contents = g.image
    glyph.contentsScale = g.scale
    glyph.frame = CGRect(x: (bounds.width - g.size.width) / 2, y: (bounds.height - g.size.height) / 2, width: g.size.width, height: g.size.height)
  }
}

/// A button the setup draws itself: pressed while held with the pointer on it, acting on release (SwiftUI's `Button`).
/// `press` is its style's pressed look: `SignInPressStyle` (82 %, 0.97; 50 % when off), the card's main action (85 %,
/// 0.985), its quiet one (60 %; 40 % when off), or `.plain` (none).
@MainActor
class TwinSetupButton: TwinSetupBox {
  /// Takes the first click into a window that isn't key, as today's SwiftUI button does (`TwinStandardButton`'s note).
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  enum Press { case signIn, action, quiet, plain }

  let press: Press
  var action: () -> Void
  var isEnabledButton = true { didSet { applyPress(); if isEnabledButton != oldValue { TwinPointer.refresh(self); keyboardStateChanged() } } }
  /// `allowsHitTesting`: false lets clicks through (a row while the import runs, the main action with its progress).
  var allowsHits = true { didSet { if allowsHits != oldValue { TwinPointer.refresh(self); keyboardStateChanged() } } }
  /// False for a SwiftUI `.plain` button, which has no pointing hand (`.dewPlain` adds it).
  var pointsHand = true { didSet { if pointsHand != oldValue { TwinPointer.refresh(self) } } }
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
    TwinPointer.button(self) { [weak self] in self.map { $0.pointsHand && $0.isEnabledButton && $0.allowsHits } ?? false }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func hitTest(_ point: NSPoint) -> NSView? {
    // On its way out (a step or column fading, a control retired as it fades), it takes no clicks.
    guard allowsHits, !isHidden, frame.contains(point), !TwinSetupKeyboardLoop.isLeaving(self) else { return nil }
    return self
  }

  override func accessibilityChildren() -> [Any]? { [] }

  override func accessibilityPerformPress() -> Bool {
    // Not on its way out (fading: `TwinSetupTransition.remove`): a VoiceOver press on Stop import as the import ends would
    // act on the finished sheet. A button that only opts out of pointer hits still takes it.
    if isEnabledButton, !TwinSetupKeyboardLoop.isLeaving(self) { action() }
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
    // A button on its way out (hidden for hits, or fading: `TwinSetupTransition.remove`) takes no release: a press held
    // over Stop import as the import ends would act on the finished sheet, and today's removed Button can't.
    guard allowsHits, !TwinSetupKeyboardLoop.isLeaving(self) else { return }
    // Only a click's own count: Return and VoiceOver's press come as no click (`SetupPress.isRepeatClick`).
    // Pointer action: none — reads the press's click count; the buttons it guards carry their own actions
    if isEnabledButton, inside, !(guardsRepeatClick && event.clickCount > 1) { action() }
  }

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
    case .plain:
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

  // MARK: Keyboard (today's SwiftUI Button with keyboard navigation on)

  /// The id a rebuilt list's focus follows: a stop made again under the same id takes the focus the old one had
  /// (`E2EViewFramesTwin.tag` sets it, so it's the view's E2E id; SwiftUI keeps a row's focus by its identity).
  var focusKey: String?

  /// Inside a `TwinSetupKeyboardScope` (the import sheet, Pick your profiles): every setup button in it is a keyboard
  /// stop while keyboard navigation is on (`FullKeyboardAccess`, AppKit's `isFullKeyboardAccessEnabled`), as today's
  /// SwiftUI `Button` is: Tab reaches it (`TwinSetupKeyboardLoop` walks the scope's stops in a fixed order), it wears
  /// AppKit's focus ring round its bounds (a `ButtonStyle` button's ring has square corners), it's brought into view
  /// in a scrolling list, and Space presses it; Return stays the main action's. Never for a click (an AppKit button's
  /// click leaves the focus where it was).
  private var isKeyboardStop: Bool {
    var current = superview
    while let view = current {
      if view is TwinSetupKeyboardScope { return true }
      current = view.superview
    }
    return false
  }

  /// A stop that can be pressed now: on, taking clicks, shown in a window, and not on its way out (a column or step fading
  /// out, a control retired while it fades: `TwinSetupKeyboardLoop.isLeaving`).
  var takesKeyboardPress: Bool {
    isKeyboardStop && isEnabledButton && allowsHits && window != nil && !isHiddenOrHasHiddenAncestor && !TwinSetupKeyboardLoop.isLeaving(self)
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
    // A row Tab reached under a list's edge scrolls into view (SwiftUI's ScrollView follows the focus); a settling list
    // goes straight to the settle that shows it.
    if let list = enclosingScrollView as? TwinSetupSnappingScrollView { list.reveal(self) } else { scrollToVisible(bounds) }
    return true
  }

  /// A focused stop that can't be pressed any more (turned off, taking no clicks) gives up the focus.
  func keyboardStateChanged() {
    guard let window, window.firstResponder === self, !takesKeyboardPress else { return }
    window.makeFirstResponder(nil)
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    // Taken away with the focus (a list made again): the new stop with its id takes it once the change is done.
    if newWindow == nil, let window, window.firstResponder === self { TwinSetupKeyboardLoop.focusLeaves(self, follow: true) }
    super.viewWillMove(toWindow: newWindow)
  }

  override func keyDown(with event: NSEvent) {
    guard isKeyboardStop, event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
          event.charactersIgnoringModifiers == " " else { return super.keyDown(with: event) }
    // A held Space presses once (its repeats are swallowed, not beeped); a stop that can't be pressed now does nothing.
    // VoiceOver's press (`accessibilityPerformPress`) is its own, whatever keyboard navigation says.
    guard !event.isARepeat, takesKeyboardPress else { return }
    action()
  }
}

/// A view whose setup buttons are all keyboard stops (`TwinSetupButton.takesKeyboardPress`), as every button in today's
/// import sheet and Pick your profiles is a SwiftUI Button.
@MainActor
protocol TwinSetupKeyboardScope: NSView {}

/// Tab and Shift-Tab through a scope's keyboard stops, round from the last to the first, as SwiftUI's focus moves through
/// today's buttons. The order is fixed, not where the stops sit on screen: the scope's regions in turn (the header's Back,
/// the list's rows in their order, scrolled out of view or not, then the footer's main action and quiet one), each region
/// in its views' order (a stack's in its rows' order). The views are built after the window first showed, so AppKit's own
/// key view loop (worked out once, at the first display, unless the window recalculates it) never holds them; the
/// window's own loop is left as it is. `start()` as the scope joins a window, `stop()` as it leaves; nothing happens while
/// keyboard navigation is off or the scope fades out. `holdsTab` (the import sheet): while keyboard navigation is on and
/// the sheet shows, Tab stays in it even with no stop to go to ("Stopping…"), as today's sheet keeps its keys.
@MainActor
final class TwinSetupKeyboardLoop {
  private weak var container: NSView?
  private let regions: () -> [NSView?]
  private let holdsTab: Bool
  private var monitor: Any?
  /// The loops whose scope is in a window, to find the one a stop belongs to.
  private static let live = NSHashTable<TwinSetupKeyboardLoop>.weakObjects()
  /// Views on their way out (fading before they're taken away): out of Tab's order and Space's reach at once.
  private static let retired = NSHashTable<NSView>.weakObjects()

  init(_ container: NSView, holdsTab: Bool = false, regions: @escaping () -> [NSView?]) {
    self.container = container
    self.holdsTab = holdsTab
    self.regions = regions
  }

  /// Inside a column or step that's fading out (`TwinSetupLeavable`), or a view retired as it fades (`retire`).
  static func isLeaving(_ view: NSView) -> Bool {
    var current: NSView? = view
    while let v = current {
      if let leavable = v as? TwinSetupLeavable, leavable.isLeaving { return true }
      if retired.contains(v) { return true }
      current = v.superview
    }
    return false
  }

  /// `view` starts its way out (`TwinSetupTransition.remove`'s fade): its stops leave Tab's order and stop taking Space
  /// now, and a focus inside it goes to the stop made again under its id, else the one now in its place.
  static func retire(_ view: NSView) {
    focusLeaves(view, follow: true)
    retired.add(view)
  }

  /// Shown again (`TwinSetupTransition.insert`).
  static func restore(_ view: NSView) {
    retired.remove(view)
  }

  /// A step or column starting to fade out (`TwinSetupLeavable.isLeaving`): a focus inside it is given up.
  static func leaving(_ view: NSView) {
    focusLeaves(view, follow: false)
  }

  /// The focus is in `view`, which is going: it's given up now, and with `follow`, once the change is done, taken by the
  /// stop with the same id (`focusKey`), else by the one at its place in the order.
  static func focusLeaves(_ view: NSView, follow: Bool) {
    guard let window = view.window, let focused = window.firstResponder as? NSView, focused === view || focused.isDescendant(of: view) else { return }
    let loop = live.allObjects.first { $0.container.map { focused.isDescendant(of: $0) } ?? false }
    let key = (focused as? TwinSetupButton)?.focusKey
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
  func stops(keeping kept: NSView? = nil) -> [TwinSetupButton] {
    guard showing else { return [] }
    var found: [TwinSetupButton] = []
    func collect(_ view: NSView) {
      if let button = view as? TwinSetupButton, button === kept || button.canBecomeKeyView, !found.contains(where: { $0 === button }) {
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
    guard let stack = view as? TwinVStack else { return view.subviews }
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
    let next: TwinSetupButton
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

/// A button whose label is one view, filling it (SwiftUI's `Button { … } label: { row }`).
@MainActor
final class TwinSetupHostButton: TwinSetupButton {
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
    if let row = child as? TwinListRow { return row.height(width: width) }
    return child.fittingSize.height
  }

  override func layout() {
    super.layout()
    child.frame = bounds
  }
}

// MARK: - The step header

/// Back, then the steps as dots, the current one a short mandarin bar, where the sign-in has its logo (SetupPieces.swift's
/// `SetupStepHeader`, in AppKit): the chevron (13 pt semibold, grey, on a 26 pt disc of primary at 6 %; 50 % while it
/// can't go back) 12 pt before the dots (6 pt high, 5 apart, 18 pt wide for the current step; the ones done primary at
/// 35 %, the rest 14 %). A change of step or count moves the dots on ease-in-out 0.25 s; without a way back the chevron
/// goes and the dots sit on the title's edge.
@MainActor
final class TwinSetupStepHeader: TwinSetupBox {
  private(set) var step: Int
  private(set) var count: Int
  private(set) var canGoBack: Bool
  private(set) var showsBack: Bool
  private var backFades = TwinFadeTickets()
  private let backButton: TwinSetupBackButton
  private let dotsView = TwinSetupDotsView()
  private var dots: [CALayer] = []
  private var dotColors: [CGColor?] = []

  /// `idPrefix`: the probes' names, `<prefix>.back` and `<prefix>.steps` ("import" on the import sheet).
  init(step: Int, count: Int, canGoBack: Bool = true, showsBack: Bool = true, idPrefix: String = "setup", back: @escaping () -> Void) {
    self.step = step
    self.count = count
    self.canGoBack = canGoBack
    self.showsBack = showsBack
    backButton = TwinSetupBackButton(action: back)
    super.init(frame: .zero)
    backButton.isEnabledButton = canGoBack
    backButton.isHidden = !showsBack
    addSubview(backButton)
    addSubview(dotsView)
    E2EViewFramesTwin.tag(backButton, "\(idPrefix).back")
    E2EViewFramesTwin.tag(dotsView, "\(idPrefix).steps")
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
        TwinSetupTransition.insert(backButton, animation: animation)
      } else if let animation, AnimationPolicy.app.enabled, let layer = backButton.layer {
        TwinLayerMotion.set(layer, "opacity", to: 0, animation: animation)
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
    TwinLayerMotion.set(dotsView, frame: CGRect(x: showsBack ? 38 : 0, y: 0, width: dotsWidth, height: 26), animation: animation)
    dotsView.setAccessibilityLabel("Step \(step) of \(count)")
    // Dots added fade in, dots gone fade out (ForEach's default transition).
    while dots.count < dotsCount {
      let dot = TwinSetupLayers.quiet(TwinStillLayer())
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
        dot.add(fade, forKey: "twin.transition.opacity")
      }
    }
    while dots.count > dotsCount {
      let dot = dots.removeLast()
      dotColors.removeLast()
      if let animation, AnimationPolicy.app.enabled {
        CATransaction.begin()
        CATransaction.setCompletionBlock { dot.removeFromSuperlayer() }
        TwinLayerMotion.set(dot, "opacity", to: 0, animation: animation)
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
        TwinLayerMotion.set(dot, frame: frame, animation: animation)
      }
      x += w + 5
      let color = (index == step ? TwinSetupColors.accent : NSColor.labelColor.opacity(index < step ? 0.35 : 0.14)).cgColor(in: appearance)
      if dotColors[k] != color {
        if dotColors[k] == nil { dot.backgroundColor = color } else {
          TwinLayerMotion.replace(dot, "backgroundColor", to: color, animation: animation)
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
private final class TwinSetupDotsView: TwinSetupDecor {
  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    setAccessibilityElement(true)
    setAccessibilityRole(.staticText)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }
}

/// The header's chevron: 13 pt semibold, grey, on a 26 pt disc of primary at 6 %, pressed as `SignInPressStyle`.
@MainActor
private final class TwinSetupBackButton: TwinSetupButton {
  private let disc = TwinSetupLayers.quiet(TwinStillShapeLayer())
  private let glyph = TwinSetupLayers.quiet(TwinStillLayer())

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
    disc.fillColor = NSColor.labelColor.opacity(0.06).cgColor(in: appearance)
    if let g = TwinSymbols.image("chevron.left", pointSize: 13, weight: .semibold, color: .secondaryLabelColor, appearance: appearance, scale: scale) {
      g.apply(to: glyph)
      glyph.frame = CGRect(x: (bounds.width - g.size.width) / 2, y: (bounds.height - g.size.height) / 2, width: g.size.width, height: g.size.height)
    }
  }
}

// MARK: - Title and actions

/// A step's title (the brand font 32 bold, one line, never cut) and the line under it (13.5 pt grey, 2 pt between lines), 8 pt
/// apart (SetupPieces.swift's `SetupTitle`). An empty line isn't drawn and keeps no room, as SwiftUI leaves it out of its
/// stack (no explainer line under a step's title unless it's needed).
@MainActor
final class TwinSetupTitle: TwinSetupBox {
  private let titleLabel = TwinSetupText.line("", font: TwinSignInFonts.display(32, bold: true))
  private let subtitleLabel = TwinSetupText.wrapping("", font: .systemFont(ofSize: 13.5), color: .secondaryLabelColor)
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
    TwinSetupText.set(subtitleLabel, subtitle, font: .systemFont(ofSize: 13.5), color: .secondaryLabelColor, lineSpacing: 2)
  }

  override func height(width: CGFloat) -> CGFloat {
    let th = TwinSetupText.size(titleLabel).height
    return subtitle.isEmpty ? th : th + 8 + TwinSetupText.height(subtitleLabel, width: width)
  }

  override func layout() {
    super.layout()
    titleLabel.textColor = .labelColor
    let ts = TwinSetupText.size(titleLabel)
    TwinSetupText.place(titleLabel, x: 0, y: 0, width: ts.width)
    subtitleLabel.isHidden = subtitle.isEmpty
    guard !subtitle.isEmpty else { return }
    let sh = TwinSetupText.height(subtitleLabel, width: bounds.width)
    TwinSetupText.place(subtitleLabel, x: 0, y: ts.height + 8, width: bounds.width, height: sh)
  }
}

/// The step's main action (SetupPieces.swift's `SetupPrimaryButton` in `SignInCardButtonStyle(.action)`): flat mandarin,
/// full width, 40 pt, r9, no shadow (no glow under action buttons; gone on main with the Tips
/// walkthrough, 4b2f50d89), its title 14 pt semibold in the paper/ink that sits
/// on the accent, an optional symbol 7 pt after it (12 pt bold); Return presses it. While something runs, its progress
/// fills it from the left in white at 22 % (ease-out 0.3 s), and it takes no clicks. `disabled` (Connect agents while
/// they're still being found): at 55 %, no clicks, no Return.
@MainActor
final class TwinSetupPrimaryButton: TwinSetupButton {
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
  private let fill = TwinSetupLayers.quiet(TwinStillLayer())
  private let progressClip = TwinSetupLayers.quiet(TwinStillLayer())
  private let progressBar = TwinSetupLayers.quiet(TwinStillLayer())
  private let label = TwinSetupText.line("", font: .systemFont(ofSize: 14, weight: .semibold))
  private let glyph = TwinSetupLayers.quiet(TwinStillLayer())
  private var monitor: Any?

  init(title: String, icon: String? = nil, progress: Double? = nil, disabled: Bool = false, id: String = "setup.primary",
       action: @escaping () -> Void) {
    self.title = title
    self.icon = icon
    self.progress = progress
    self.id = id
    super.init(press: .action, action: action)
    // (Its observer doesn't run in its own init.)
    self.disabled = disabled
    alphaValue = disabled ? 0.55 : 1
    setAccessibilityEnabled(!disabled)
    guardsRepeatClick = true
    fill.cornerCurve = .continuous
    fill.cornerRadius = 9
    layer?.addSublayer(fill)
    progressClip.cornerCurve = .continuous
    progressClip.cornerRadius = 9
    progressClip.masksToBounds = true
    progressBar.backgroundColor = NSColor.white.withAlphaComponent(0.22).cgColor
    progressClip.addSublayer(progressBar)
    layer?.addSublayer(progressClip)
    addSubview(label)
    layer?.addSublayer(glyph)
    E2EViewFramesTwin.tag(self, id)
    apply()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func height(width: CGFloat) -> CGFloat { 40 }
  override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 40) }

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
      TwinLayerMotion.set(progressBar, frame: frame, animation: animation)
    }
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let accent = TwinSetupColors.accent.cgColor(in: appearance)
    fill.frame = bounds
    fill.backgroundColor = accent
    progressClip.frame = bounds
    placeBar(animation: nil)
    let ink = TwinSetupColors.onAccent
    label.textColor = ink
    var glyphSize = CGSize.zero
    if let icon, let g = TwinSymbols.image(icon, pointSize: 12, weight: .bold, color: ink, appearance: appearance, scale: scale) {
      g.apply(to: glyph)
      glyphSize = g.size
      glyph.isHidden = false
    } else {
      glyph.isHidden = true
    }
    let room = bounds.width - (glyphSize.width > 0 ? glyphSize.width + 7 : 0)
    let ts = TwinSetupText.size(label)
    let tw = min(ts.width, max(0, room))
    let total = tw + (glyphSize.width > 0 ? 7 + glyphSize.width : 0)
    let x = (bounds.width - total) / 2
    TwinSetupText.place(label, x: x, y: (bounds.height - ts.height) / 2, width: tw)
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

  /// On screen in a column that isn't fading out.
  private var answersReturn: Bool {
    guard window != nil, !isHiddenOrHasHiddenAncestor else { return false }
    var view = superview
    while let current = view {
      if let leavable = current as? TwinSetupLeavable, leavable.isLeaving { return false }
      view = current.superview
    }
    return true
  }
}

/// A quiet action under the main one ("Start fresh", "Not now"; `SetupSecondaryButton` in `SignInCardButtonStyle(.quiet)`):
/// 13 pt medium grey, full width, 30 pt; pressed 60 %.
@MainActor
final class TwinSetupSecondaryButton: TwinSetupButton {
  let title: String
  let id: String
  private let label: NSTextField

  /// `disabled`: `.disabled(…)`, the quiet style's off look (40 %), no clicks ("Stopping…" while an import stops).
  init(title: String, id: String = "setup.secondary", disabled: Bool = false, action: @escaping () -> Void) {
    self.title = title
    self.id = id
    label = TwinSetupText.line(title, font: .systemFont(ofSize: 13, weight: .medium), color: .secondaryLabelColor)
    super.init(press: .quiet, action: action)
    guardsRepeatClick = true
    isEnabledButton = !disabled
    setAccessibilityEnabled(!disabled)
    addSubview(label)
    setAccessibilityLabel(title)
    E2EViewFramesTwin.tag(self, id)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func height(width: CGFloat) -> CGFloat { 30 }

  override func layout() {
    super.layout()
    label.textColor = .secondaryLabelColor
    let s = TwinSetupText.size(label)
    let w = min(s.width, bounds.width)
    TwinSetupText.place(label, x: (bounds.width - w) / 2, y: (bounds.height - s.height) / 2, width: w)
  }
}

// MARK: - Column and card

/// The left column of a step (SetupPieces.swift's `SetupColumn`): 310 pt wide, 34 pt in, 30 from the top and 24 from the
/// bottom; the header 26 pt down, the title 22 under it, the content 16 under that, then (after at least 10 pt) the main
/// action, always in the same place, and the quiet one 4 pt under it (its 34 pt room kept when there's none).
@MainActor
class TwinSetupColumn: TwinSetupBox, TwinSetupLeavable {
  let header: TwinSetupStepHeader
  let titleView: TwinSetupTitle
  let primary: TwinSetupPrimaryButton
  private(set) var secondary: TwinSetupSecondaryButton?
  private(set) var content: NSView
  /// Fading out: it takes no clicks and its main action no Return, and a focus inside it is given up.
  var isLeaving = false { didSet { if isLeaving { TwinSetupKeyboardLoop.leaving(self) } } }

  init(header: TwinSetupStepHeader, title: String, subtitle: String, primary: TwinSetupPrimaryButton, secondary: TwinSetupSecondaryButton? = nil,
       content: NSView) {
    self.header = header
    titleView = TwinSetupTitle(title: title, subtitle: subtitle)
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
    TwinSetupTransition.crossfade(from: old, to: view, animation: animation)
  }

  func setSecondary(_ button: TwinSetupSecondaryButton?) {
    guard button !== secondary else { return }
    secondary?.removeFromSuperview()
    secondary = button
    if let button { addSubview(button) }
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let x: CGFloat = 34
    let w = TwinSetupMetrics.columnWidth
    let th = titleView.height(width: w)
    let top0 = 30 + 26 + 26 + 22 + th + 16
    let primaryY0 = bounds.height - 24 - TwinSetupMetrics.secondaryRoom - 40
    // The spacer under the content keeps 10 pt; a stretching content takes the rest (as the stack gives it).
    let room = max(0, primaryY0 - 10 - top0)
    let h = contentHeight(width: w, room: room)
    // A content taller than its room (a problem's callout under a long list) makes the stack taller than the card, which
    // centres it: the column runs over the top and the bottom by half each, its parts still one under the other, so the
    // main action never covers the content's last controls (SwiftUI's VStack in `SetupCard`'s frame).
    let shift = max(0, h - room) / 2
    header.frame = CGRect(x: x, y: 30 + 26 - shift, width: w, height: 26)
    titleView.frame = CGRect(x: x, y: header.frame.maxY + 22, width: w, height: th)
    let top = titleView.frame.maxY + 16
    let primaryY = primaryY0 + shift
    primary.frame = CGRect(x: x, y: primaryY, width: w, height: 40)
    secondary?.frame = CGRect(x: x, y: primary.frame.maxY + 4, width: w, height: 30)
    content.frame = CGRect(x: x, y: top, width: w, height: h)
  }

  /// The content's height in the stack: a stretching one takes the room it's given (within its range), others their own.
  private func contentHeight(width w: CGFloat, room: CGFloat) -> CGFloat {
    let h: CGFloat
    if let flexible = content as? TwinSetupFlexible {
      let range = flexible.heightRange(width: w)
      h = min(range.upperBound, max(range.lowerBound, room))
    } else if let row = content as? TwinListRow {
      h = row.height(width: w)
    } else {
      h = content.fittingSize.height
    }
    return h
  }
}

/// A step's card (SetupPieces.swift's `SetupCard`): its column on the left (the column's 310 pt and 34 either side), the
/// app (or the member card) on the right, 20 pt in, on the window's glass (`SignInGlass`: the static background in
/// Liquid Glass with its rim, `TwinPanelGlass`, as the sign-in card), with the neutral frost over it (`SetupNeutralFrost`;
/// 2026-11-19) unless `-setupGlass tinted`.
@MainActor
final class TwinSetupCard: TwinSetupBox {
  let columnSlot = TwinSetupSlot()
  let rightSlot = TwinSetupSlot()
  private let glass: TwinPanelGlass
  private let frost = TwinSetupNeutralFrost()
  var cornerRadius: CGFloat { didSet { needsLayout = true } }

  init(app: AppState, cornerRadius: CGFloat) {
    self.cornerRadius = cornerRadius
    glass = TwinPanelGlass(app: app)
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
    let columnWidth = TwinSetupMetrics.columnWidth + 68
    columnSlot.frame = CGRect(x: 0, y: 0, width: columnWidth, height: bounds.height)
    rightSlot.frame = CGRect(x: columnWidth + 20, y: 20, width: max(0, bounds.width - columnWidth - 40), height: max(0, bounds.height - 40))
  }
}

/// Which glass the setup and sign-in cards have (SetupPieces.swift's `SetupGlassLook`): neutral, or the
/// desktop's colour through it with `-setupGlass tinted`.
enum SetupGlassLook {
  static let neutral = UserDefaults.standard.string(forKey: "setupGlass") != "tinted"
}

/// The neutral glass (SetupPieces.swift's `SetupNeutralFrost`): the card's own paper or ink over its glass (white 0.97 at
/// 82 % in light, 0.13 at 86 % in dark), in the card's continuous corners, so only a breath of the desktop shows, as the
/// intro's card is over its sheet. Over the whole glass, as SwiftUI's overlay on `SignInGlass` is; it takes no clicks.
@MainActor
final class TwinSetupNeutralFrost: TwinSetupDecor {
  var cornerRadius: CGFloat = 0 { didSet { needsLayout = true } }
  private let fill = TwinSetupLayers.quiet(CALayer())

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
    fill.backgroundColor = NSColor(white: dark ? 0.13 : 0.97, alpha: dark ? 0.86 : 0.82).cgColor
  }
}

/// A slot whose views each fill it (a ZStack).
@MainActor
final class TwinSetupSlot: TwinSetupBox {
  override func layout() {
    super.layout()
    for view in subviews { view.frame = bounds }
  }
}

/// One view centred at its own size (`frame(maxWidth: .infinity, maxHeight: .infinity)` around it).
@MainActor
final class TwinSetupCentered: TwinSetupBox {
  let child: NSView

  init(child: NSView) {
    self.child = child
    super.init(frame: .zero)
    addSubview(child)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func layout() {
    super.layout()
    let s = child.intrinsicContentSize
    child.frame = CGRect(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
  }
}

// MARK: - Cards, rows and controls

/// The selected page's and the applet tiles' raised fill (Account/SignInAppPreview.swift's `PreviewEmbossed`): the shape
/// in `fill`, light just inside its top edge (a 1 pt line, white at 55 % fading out by the middle), a shadow past its
/// bottom and right edges (black 14 %, r1.5, 0.5 right and 1 down). Layers of their own, added to a host layer.
@MainActor
final class TwinSetupEmbossed {
  let shape = TwinSetupLayers.quiet(TwinStillShapeLayer())
  let rim = TwinSetupLayers.quiet(TwinStillGradientLayer())
  private let rimMask = TwinSetupLayers.quiet(TwinStillShapeLayer())

  init() {
    shape.shadowColor = NSColor.black.cgColor
    shape.shadowOpacity = 0.14
    shape.shadowRadius = 1.5
    rimMask.fillColor = nil
    rimMask.lineWidth = 1
    rimMask.strokeColor = NSColor.black.cgColor
    rim.mask = rimMask
    rim.colors = [NSColor.white.withAlphaComponent(0.55).cgColor, NSColor.white.withAlphaComponent(0).cgColor]
    rim.startPoint = CGPoint(x: 0.5, y: 0)
    rim.endPoint = CGPoint(x: 0.5, y: 0.5)
  }

  func install(in host: CALayer) {
    host.addSublayer(shape)
    shape.shadowOffset = TwinShadow.offset(down: 1, dx: 0.5, for: shape)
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
    let path = TwinShapes.continuous(rect, radius: cornerRadius)
    shape.frame = CGRect(origin: .zero, size: CGSize(width: rect.maxX, height: rect.maxY))
    shape.path = path
    shape.shadowPath = path
    shape.fillColor = fill
    rim.frame = rect
    rimMask.frame = rim.bounds
    rimMask.path = TwinSetupLayers.border(rim.bounds, radius: cornerRadius, lineWidth: 1)
  }
}

/// A choice's card (SetupPieces.swift's `SetupSelectableCard`): faint glass when not picked (white at 55 % with a black
/// 7 % hairline in light; 8 % with a white 10 % one in dark), raised with the mandarin ring (1.5 pt) when picked (white at
/// 85 % / 13 %, the accent at 10 % over it in dark).
@MainActor
final class TwinSetupSelectableCard: TwinSetupDecor {
  var selected: Bool { didSet { if selected != oldValue { needsLayout = true } } }
  var cornerRadius: CGFloat { didSet { needsLayout = true } }
  private let embossed = TwinSetupEmbossed()
  private let tint = TwinSetupLayers.quiet(TwinStillShapeLayer())
  private let ring = TwinSetupLayers.quiet(TwinStillShapeLayer())
  private let plain = TwinSetupLayers.quiet(TwinStillShapeLayer())
  private let hairline = TwinSetupLayers.quiet(TwinStillShapeLayer())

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
    let path = TwinShapes.continuous(bounds, radius: cornerRadius)
    for l in [plain, hairline, tint, ring] { l.frame = bounds }
    embossed.isHidden = !selected
    tint.isHidden = !(selected && dark)
    ring.isHidden = !selected
    plain.isHidden = selected
    hairline.isHidden = selected
    if selected {
      embossed.update(rect: bounds, cornerRadius: cornerRadius, fill: NSColor.white.withAlphaComponent(dark ? 0.13 : 0.85).cgColor)
      tint.path = path
      tint.fillColor = TwinSetupColors.accent.opacity(0.1).cgColor(in: appearance)
      ring.path = TwinSetupLayers.border(bounds, radius: cornerRadius, lineWidth: 1.5)
      ring.strokeColor = TwinSetupColors.accent.cgColor(in: appearance)
    } else {
      plain.path = path
      plain.fillColor = NSColor.white.withAlphaComponent(dark ? 0.08 : 0.55).cgColor
      hairline.path = TwinSetupLayers.border(bounds, radius: cornerRadius, lineWidth: 0.5)
      hairline.strokeColor = (dark ? NSColor.white.withAlphaComponent(0.1) : NSColor.black.withAlphaComponent(0.07)).cgColor
    }
  }
}

/// A row to pick in the column (SetupPieces.swift's `SetupChoiceRow`): 56 pt, 10 pt in, its icon, 11 pt, a bold line
/// (13.5 pt semibold) over a plain one (11.5 pt grey) 1 pt apart, then a radio or a chevron on the right; on a choice's
/// card.
@MainActor
final class TwinSetupChoiceRow: TwinSetupBox {
  let leading: NSView
  let trailing: NSView
  private let card: TwinSetupSelectableCard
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
    card = TwinSetupSelectableCard(selected: selected, cornerRadius: 12)
    titleLabel = TwinSetupText.line(title, font: .systemFont(ofSize: 13.5, weight: .semibold))
    detailLabel = detail.map { TwinSetupText.line($0, font: .systemFont(ofSize: 11.5), color: .secondaryLabelColor) }
    super.init(frame: .zero)
    addSubview(card)
    addSubview(leading)
    addSubview(titleLabel)
    if let detailLabel { addSubview(detailLabel) }
    addSubview(trailing)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 56) }
  override func height(width: CGFloat) -> CGFloat { 56 }

  override func layout() {
    super.layout()
    card.frame = bounds
    titleLabel.textColor = .labelColor
    detailLabel?.textColor = .secondaryLabelColor
    let ls = leading.intrinsicContentSize
    leading.frame = CGRect(x: 10, y: (bounds.height - ls.height) / 2, width: ls.width, height: ls.height)
    let ts = trailing.intrinsicContentSize
    trailing.frame = CGRect(x: bounds.width - 10 - ts.width, y: (bounds.height - ts.height) / 2, width: ts.width, height: ts.height)
    let textX = leading.frame.maxX + 11
    let textW = max(0, trailing.frame.minX - 11 - 4 - 11 - textX)
    let th = TwinSetupText.size(titleLabel).height
    let dh = detailLabel.map { TwinSetupText.size($0).height } ?? 0
    let block = th + (detailLabel == nil ? 0 : 1 + dh)
    var y = (bounds.height - block) / 2
    TwinSetupText.place(titleLabel, x: textX, y: y, width: min(textW, TwinSetupText.size(titleLabel).width))
    y += th + 1
    if let detailLabel { TwinSetupText.place(detailLabel, x: textX, y: y, width: min(textW, TwinSetupText.size(detailLabel).width)) }
  }
}

/// The check drawn as a stroke (SetupPieces.swift's `SetupCheckmark`, main db8853614/2394a53b6): three points in its box,
/// so it sits in the middle of a small disc or box (the SF Symbol's baseline sat it low).
enum TwinSetupCheckmark {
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
    layer.strokeColor = TwinSetupColors.onAccent.cgColor(in: appearance)
    layer.lineWidth = lineWidth
    layer.lineCap = .round
    layer.lineJoin = .round
  }
}

/// A single choice (SetupPieces.swift's `SetupRadio`). On: a mandarin disc with the drawn check (`TwinSetupCheckmark`, at
/// least 1.75 pt, 12.5 % of its size) in the colour on the accent; off: an empty ring, primary at 22 %, 1.5 pt.
@MainActor
final class TwinSetupRadio: TwinSetupDecor {
  var on: Bool { didSet { if on != oldValue { needsLayout = true } } }
  let size: CGFloat
  private let ring = TwinSetupLayers.quiet(TwinStillShapeLayer())
  private let disc = TwinSetupLayers.quiet(TwinStillShapeLayer())
  private let check = TwinSetupLayers.quiet(TwinStillShapeLayer())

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
    ring.strokeColor = NSColor.labelColor.opacity(on ? 0 : 0.22).cgColor(in: appearance)
    disc.frame = bounds
    disc.path = CGPath(ellipseIn: box, transform: nil)
    disc.fillColor = TwinSetupColors.accent.cgColor(in: appearance)
    disc.isHidden = !on
    check.isHidden = !on
    check.frame = bounds
    if on { TwinSetupCheckmark.apply(to: check, rect: box, lineWidth: max(1.75, size * 0.125), appearance: appearance) }
  }
}

/// A multiple-choice tick (SetupPieces.swift's `SetupCheckbox`): a rounded square (r 28 % of its size), so it never reads as
/// the rows' symbol discs. On: mandarin with the drawn check (`TwinSetupCheckmark`, at least 1.65 pt, 14 % of its size);
/// off: a 1.5 pt line, primary at 45 % (strong enough to hold in a dimmed row).
@MainActor
final class TwinSetupCheckbox: TwinSetupDecor {
  var on: Bool { didSet { if on != oldValue { needsLayout = true } } }
  let size: CGFloat
  private let box = TwinSetupLayers.quiet(TwinStillShapeLayer())
  private let check = TwinSetupLayers.quiet(TwinStillShapeLayer())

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
      box.path = TwinShapes.continuous(rect, radius: size * 0.28)
      box.fillColor = TwinSetupColors.accent.cgColor(in: appearance)
      box.strokeColor = nil
    } else {
      box.path = TwinSetupLayers.border(rect, radius: size * 0.28, lineWidth: 1.5)
      box.fillColor = nil
      box.strokeColor = NSColor.labelColor.opacity(0.45).cgColor(in: appearance)
    }
    check.isHidden = !on
    check.frame = bounds
    if on { TwinSetupCheckmark.apply(to: check, rect: rect, lineWidth: max(1.65, size * 0.14), appearance: appearance) }
  }
}

/// A switch, macOS's shape (SetupPieces.swift's `SetupSwitch`): 30 × 18, mandarin when on (primary at 18 % off), the
/// white 14 pt knob 2 pt in (black 20 % shadow, r1, 0.5 down); a flip slides it on ease-in-out 0.18 s.
@MainActor
final class TwinSetupSwitch: TwinSetupDecor {
  private(set) var on: Bool
  private let track = TwinSetupLayers.quiet(TwinStillLayer())
  private let knob = TwinSetupLayers.quiet(TwinStillShapeLayer())
  private var trackColor: CGColor?

  init(on: Bool) {
    self.on = on
    super.init(frame: .zero)
    track.cornerRadius = 9
    layer?.addSublayer(track)
    knob.fillColor = NSColor.white.cgColor
    knob.shadowColor = NSColor.black.cgColor
    knob.shadowOpacity = 0.2
    knob.shadowRadius = 1
    knob.path = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: 14, height: 14), transform: nil)
    knob.shadowPath = knob.path
    layer?.addSublayer(knob)
    knob.shadowOffset = TwinShadow.offset(down: 0.5, for: knob)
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
    let color = (on ? TwinSetupColors.accent : NSColor.labelColor.opacity(0.18)).cgColor(in: effectiveAppearance)
    if trackColor == nil {
      track.backgroundColor = color
    } else if trackColor != color {
      TwinLayerMotion.replace(track, "backgroundColor", to: color, animation: animation)
    }
    trackColor = color
    let frame = CGRect(x: on ? 30 - 2 - 14 : 2, y: 2, width: 14, height: 14)
    if knob.bounds.size == .zero {
      knob.frame = frame
    } else {
      TwinLayerMotion.set(knob, frame: frame, animation: animation)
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

/// A row's symbol on an 18 pt disc (SetupPieces.swift's `SetupRowBadge`, 9.5 pt semibold): the accent with the colour on
/// it (the same badge marks its part of the app on the right); once it landed, green at 18 % with a green symbol.
@MainActor
final class TwinSetupRowBadge: TwinSetupDecor {
  let symbol: String
  let done: Bool
  private let disc = TwinSetupLayers.quiet(TwinStillShapeLayer())
  private let glyph = TwinSetupLayers.quiet(TwinStillLayer())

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
    disc.fillColor = (done ? NSColor.systemGreen.opacity(0.18) : TwinSetupColors.accent).cgColor(in: appearance)
    if let g = TwinSymbols.image(symbol, pointSize: 9.5, weight: .semibold, color: done ? .systemGreen : TwinSetupColors.onAccent,
                                 appearance: appearance, scale: scale) {
      g.apply(to: glyph)
      glyph.frame = CGRect(x: box.midX - g.size.width / 2, y: box.midY - g.size.height / 2, width: g.size.width, height: g.size.height)
    }
  }
}

/// A small text button in a callout ("Try again", "Open Settings"; `SetupCalloutAction`).
struct TwinSetupCalloutAction: Identifiable {
  /// `link`: mandarin text, side by side with the others. A wait's one row (three links crammed in
  /// one row wrapped): `filled`, the step to take, and `tinted` beside it, as small buttons; `quiet`, grey text at the
  /// row's end, the way out. (SetupPieces.swift's `SetupCalloutAction.Kind`.)
  enum Kind { case link, filled, tinted, quiet }
  let title: String
  let id: String
  var kind = Kind.link
  let run: () -> Void
}

/// A callout's action (`SetupPromptCallout.button`): a link (12 pt semibold, the accent), or, in a wait's one row, a
/// small button 24 pt high, r7: `filled` (the accent, its ink on it), `tinted` (primary at 8 %, 12 % in dark, in the
/// primary ink; main 2394a53b6), `quiet` (12 pt medium, secondary, no fill). One press per click (`guardsRepeatClick`).
@MainActor
final class TwinSetupCalloutButton: TwinSetupButton {
  let kind: TwinSetupCalloutAction.Kind
  private let label: NSTextField
  private let fill = TwinSetupLayers.quiet(TwinStillLayer())

  init(_ action: TwinSetupCalloutAction) {
    kind = action.kind
    let font: NSFont = action.kind == .quiet ? .systemFont(ofSize: 12, weight: .medium) : .systemFont(ofSize: 12, weight: .semibold)
    label = TwinSetupText.line(action.title, font: font, color: TwinSetupColors.accent)
    super.init(press: action.kind == .link ? .plain : .signIn, action: action.run)
    guardsRepeatClick = true
    layer?.addSublayer(fill)
    addSubview(label)
    setAccessibilityLabel(action.title)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var intrinsicContentSize: NSSize {
    let s = TwinSetupText.size(label)
    switch kind {
    case .link: return s
    case .filled, .tinted: return NSSize(width: s.width + 20, height: 24)
    case .quiet: return NSSize(width: s.width, height: 24)
    }
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    switch kind {
    // A link reads in the app's accent (deeper on light, readable), not the card's brand mandarin; a tinted action's
    // words are the primary label on its grey fill (today's `SetupCallout`: `Color.accentMain`, `Color.primary`).
    case .link: label.textColor = .accentMain
    case .tinted: label.textColor = .labelColor
    case .filled: label.textColor = TwinSetupColors.onAccent
    case .quiet: label.textColor = .secondaryLabelColor
    }
    // The layer's own background in Core Animation's continuous corner (TwinShapes.fill); none for a link or quiet one.
    TwinShapes.fill(fill, bounds, radius: 7)
    fill.backgroundColor = kind == .filled ? TwinSetupColors.accent.cgColor(in: appearance)
      : kind == .tinted ? NSColor.labelColor.opacity(isDark ? 0.12 : 0.08).cgColor(in: appearance) : nil
    let s = TwinSetupText.size(label)
    TwinSetupText.place(label, x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
  }
}

/// What macOS is about to ask, said before it asks (or, green, what happened; or what went wrong and what to do)
/// (SetupPieces.swift's `SetupPromptCallout`): the icon (9.5 pt bold) on an 18 pt disc on the title's line, 9 pt, a bold
/// line (12.5 pt semibold, at least 18 pt) over a plain one 2 pt down (11.5 pt grey, 2 pt line spacing; it takes
/// **bold**), its actions under them (`TwinSetupCalloutButton`); 10 pt in on the left, 12 on the right, 12 above and
/// below, on the list's own neutral glass (r11, white 55 % light / 6 % dark) with only its edge tinted (the disc's
/// colour at 35 %, 1 pt).
@MainActor
final class TwinSetupPromptCallout: TwinSetupBox {
  let icon: String
  let done: Bool
  private let backdrop = TwinSetupLayers.quiet(TwinStillLayer())
  private let edge = TwinSetupLayers.quiet(TwinStillShapeLayer())
  private let disc = TwinSetupLayers.quiet(TwinStillShapeLayer())
  private let glyph = TwinSetupLayers.quiet(TwinStillLayer())
  private let titleLabel: NSTextField
  private let detailLabel: NSTextField
  /// A line under the title (`detail`, optional now: a callout can be its title alone).
  private let hasDetail: Bool
  private let actionButtons: [TwinSetupCalloutButton]

  init(icon: String, title: String, detail: String? = nil, done: Bool = false, actions: [TwinSetupCalloutAction] = []) {
    self.icon = icon
    self.done = done
    let detail = detail ?? ""
    hasDetail = !detail.isEmpty
    titleLabel = TwinSetupText.wrapping(title, font: .systemFont(ofSize: 12.5, weight: .semibold))
    let detailText = NSMutableAttributedString(attributedString: TwinSetupText.markdown(detail, font: .systemFont(ofSize: 11.5), color: .secondaryLabelColor))
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineSpacing = 2  // `.lineSpacing(2)`
    detailText.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: detailText.length))
    detailLabel = TwinSetupText.wrapping(detailText)
    actionButtons = actions.map { action in
      let button = TwinSetupCalloutButton(action)
      E2EViewFramesTwin.tag(button, "setup.callout.\(action.id)")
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
    return (max(18, TwinSetupText.height(titleLabel, width: tw)), hasDetail ? 2 + TwinSetupText.height(detailLabel, width: tw) : 0, actions)
  }

  override func height(width: CGFloat) -> CGFloat {
    let t = textBlock(width: width)
    return t.title + t.detail + t.actions + 24
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let dark = isDark
    let tint: NSColor = done ? .systemGreen : TwinSetupColors.accent
    TwinShapes.fill(backdrop, bounds, radius: 11)
    backdrop.backgroundColor = NSColor.white.withAlphaComponent(dark ? 0.06 : 0.55).cgColor
    edge.frame = bounds
    edge.path = TwinSetupLayers.border(bounds, radius: 11, lineWidth: 1)
    edge.strokeColor = tint.opacity(0.35).cgColor(in: appearance)
    let t = textBlock(width: bounds.width)
    let top: CGFloat = 12
    // The disc on the title's line (18 pt, its glyph 9.5 pt bold), not floating in the middle of a tall callout.
    let discRect = CGRect(x: 10, y: top, width: 18, height: 18)
    disc.frame = bounds
    disc.path = CGPath(ellipseIn: discRect, transform: nil)
    disc.fillColor = tint.cgColor(in: appearance)
    if let g = TwinSymbols.image(icon, pointSize: 9.5, weight: .bold, color: done ? .white : TwinSetupColors.onAccent, appearance: appearance, scale: scale) {
      g.apply(to: glyph)
      glyph.frame = CGRect(x: discRect.midX - g.size.width / 2, y: discRect.midY - g.size.height / 2, width: g.size.width, height: g.size.height)
    }
    let x: CGFloat = 10 + 18 + 9
    let w = max(0, bounds.width - x - 12)
    var y = top
    titleLabel.textColor = .labelColor
    let th = TwinSetupText.height(titleLabel, width: w)
    TwinSetupText.place(titleLabel, x: x, y: y + (t.title - th) / 2, width: w, height: th)
    y += t.title
    if hasDetail { TwinSetupText.place(detailLabel, x: x, y: y + 2, width: w, height: t.detail - 2) }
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
final class TwinSetupTextButton: TwinSetupButton {
  private let label: NSTextField

  init(title: String, action: @escaping () -> Void) {
    label = TwinSetupText.line(title, font: .systemFont(ofSize: 12, weight: .semibold), color: .accentMain)
    super.init(press: .plain, action: action)
    addSubview(label)
    setAccessibilityLabel(title)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var intrinsicContentSize: NSSize { TwinSetupText.size(label) }

  override func layout() {
    super.layout()
    label.textColor = .accentMain
    TwinSetupText.place(label, x: 0, y: 0, width: bounds.width, height: bounds.height)
  }
}

/// An app's icon, a browser's or Dew's (SetupPieces.swift's `SetupAppIcon`). macOS 26 icons have a translucent plate (it
/// goes grey over dark glass): a white one under it (92 % in dark), 80 % of its size in the icon's shape, and a soft edge
/// (black 14 %) so a white plate still holds on a white row. No image: a rounded well (primary at 8 %) with a symbol.
@MainActor
final class TwinSetupAppIcon: TwinSetupDecor {
  var image: NSImage? { didSet { if image !== oldValue { needsLayout = true } } }
  let size: CGFloat
  let fallback: String
  private let body = TwinSetupLayers.quiet(TwinStillLayer())
  private let plate = TwinSetupLayers.quiet(TwinStillLayer())
  private let picture = TwinSetupLayers.quiet(TwinStillLayer())
  private let well = TwinSetupLayers.quiet(TwinStillLayer())
  private let glyph = TwinSetupLayers.quiet(TwinStillLayer())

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
      body.shadowOffset = TwinShadow.offset(down: size / 60 + 0.3, for: body)
      let plateSide = size * 0.8
      TwinShapes.fill(plate, CGRect(x: box.midX - plateSide / 2, y: box.midY - plateSide / 2, width: plateSide, height: plateSide),
                      radius: plateSide * 0.225)
      plate.backgroundColor = NSColor.white.withAlphaComponent(isDark ? 0.92 : 1).cgColor
      picture.frame = box
      picture.contents = image.layerContents(forContentsScale: scale)
      picture.contentsScale = scale
    } else {
      TwinShapes.fill(well, box, radius: size * 0.22)
      well.backgroundColor = NSColor.labelColor.opacity(0.08).cgColor(in: appearance)
      if let g = TwinSymbols.image(fallback, pointSize: size * 0.45, color: .secondaryLabelColor, appearance: appearance, scale: scale) {
        g.apply(to: glyph)
        glyph.frame = CGRect(x: box.midX - g.size.width / 2, y: box.midY - g.size.height / 2, width: g.size.width, height: g.size.height)
      }
    }
  }
}

/// The first three of the browsers it stands for, fanned out and overlapping in an icon's place (SetupPieces.swift's
/// `SetupIconCluster`; the "More browsers" row; 2026-11-12: the 2 × 2 grid looked dull): the first in front, lower
/// and centred, the next two tilted 9° behind it, left and right. Sized so a tilted back icon's corner stays inside the
/// slot: its half-diagonal reach is icon/2 × (cos 9° + sin 9°) ≈ 0.332 × size, plus its 0.168 × size offset = 0.5 × size.
@MainActor
final class TwinSetupIconCluster: TwinSetupDecor {
  let size: CGFloat
  private var holders: [(view: TwinSetupDecor, angle: CGFloat, center: CGPoint)] = []

  init(images: [NSImage?], size: CGFloat = 32) {
    self.size = size
    super.init(frame: .zero)
    let icon = size * 0.58
    // Back left, back right, then the first one in front.
    let slots: [(x: CGFloat, y: CGFloat, angle: CGFloat)] = [(-0.168, -0.09, -9), (0.168, -0.09, 9), (0, 0.12, 0)]
    for index in [1, 2, 0] where index < images.count {
      let slot = slots[index == 0 ? 2 : index - 1]
      let holder = TwinSetupDecor()
      holder.layer?.shadowColor = NSColor.black.cgColor
      holder.layer?.shadowOpacity = index == 0 ? 0.22 : 0.12
      holder.layer?.shadowRadius = index == 0 ? 1.6 : 1
      holder.layer?.shadowOffset = TwinShadow.offset(down: 0.8, for: holder.layer)
      let app = TwinSetupAppIcon(image: images[index], size: icon, fallback: "globe")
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
        layer.transform = TwinSetupLayers.rotation(holder.angle, of: layer, size: holder.view.bounds.size)
      }
    }
  }
}

/// A setup list's scroll view with no scroller: `onScroll` runs whenever its clip view's bounds change (a scroll, a settle,
/// a key view brought into view), from the clip view itself (`reflectScrolledClipView`), so nothing outlives it.
@MainActor
class TwinSetupScrollView: NSScrollView {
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

/// A scroll view with no scroller that settles on a row's top once a scroll ends: SwiftUI's
/// `.scrollTargetBehavior(.viewAligned(limitBehavior: .never))` on rows `rowHeight` tall, the end of the list a target too
/// (a window that isn't a whole number of rows still shows its last row whole). A bounce only when the content is taller
/// (`.scrollBounceBehavior(.basedOnSize)`). The end of a scroll: a trackpad's fingers lifting with no momentum after them,
/// or its momentum ending; a mouse wheel (no phases) once no notch came for a moment. Fingers resting on the trackpad
/// never settle it, and any new scroll stops a settle where it is.
@MainActor
final class TwinSetupSnappingScrollView: TwinSetupScrollView {
  private let rowHeight: CGFloat
  /// The settle waiting to start: a mouse wheel's pause, or a trackpad's fingers lifting while momentum may still follow.
  private var pendingSettle: DispatchWorkItem?
  /// A settle on its way (its bounds animating), by number: a stopped one's completion leaves a newer one alone.
  private var settling = false
  private var settleNumber = 0

  init(rowHeight: CGFloat) {
    self.rowHeight = rowHeight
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
    // A scroll AppKit's own scrolling left where it was (the E2E's sent trackpad scrolls, which SwiftUI's list takes): the
    // list takes its delta itself, within its ends. Not a gesture's first event, which AppKit takes without moving.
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

  /// The focus came to `view` (`TwinSetupButton.becomeFirstResponder`): a settle waiting or on its way stops, and the
  /// list goes straight to the settle target nearest where it is that shows the whole row (SwiftUI's ScrollView follows
  /// the focus onto its own targets), so no settle pulls the row back under an edge in a short window.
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
      // SwiftUI's `.viewAligned` scroll settle (SetupPages.swift) is the system's, which the app's `Motion` doesn't reach.
      // motion: as designed, so both apps settle alike.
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

/// A list's well (SetupPieces.swift's `SetupListWell`: What comes over's rows): r12, white at 55 % with a black 7 %
/// hairline in light, 5 % with a white 8 % one in dark.
@MainActor
final class TwinSetupListWell: TwinSetupDecor {
  private let shape = TwinSetupLayers.quiet(TwinStillLayer())
  private let hairline = TwinSetupLayers.quiet(TwinStillShapeLayer())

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
    let dark = isDark
    TwinShapes.fill(shape, bounds, radius: 12)
    shape.backgroundColor = NSColor.white.withAlphaComponent(dark ? 0.05 : 0.55).cgColor
    hairline.frame = bounds
    hairline.path = TwinSetupLayers.border(bounds, radius: 12, lineWidth: 0.5)
    hairline.strokeColor = (dark ? NSColor.white.withAlphaComponent(0.08) : NSColor.black.withAlphaComponent(0.07)).cgColor
  }
}

/// A favicon as the app preview draws them (Account/SignInAppPreview.swift's `PreviewFavicon`, for the setup's column:
/// Pick your apps' tiles, The basics' values): a bundled one (`signin-fav-<name>`), a page's (the app's favicon cache, else
/// Google's service for the site, as the sidebar's rows; `app.fill` at 10 % while there's none), or Dew's; clipped to the
/// favicon's continuous corner (3.2 pt at 15 pt). Marks that vanish on dark glass get a small white plate under them in
/// dark (`forcesLight`: never, as under `.environment(\.colorScheme, .light)`).
@MainActor
final class TwinSetupFaviconView: TwinSetupDecor {
  var icon: SetupPreviewSpec.Icon { didSet { if icon != oldValue { observe() } } }
  var size: CGFloat { didSet { needsLayout = true; invalidateIntrinsicContentSize() } }
  let forcesLight: Bool
  private let clip = TwinSetupLayers.quiet(TwinStillLayer())
  private let plate = TwinSetupLayers.quiet(TwinStillLayer())
  private let picture = TwinSetupLayers.quiet(TwinStillLayer())
  private var observation: TwinObservation?
  /// The page's favicon and Dew's logo as `observation` last read them (the port rule: layout draws these, never the
  /// favicon cache or the icon pick).
  private var shownSite: NSImage?
  private var shownLogo: CGImage?

  /// Favicons that vanish on dark glass (a dark mark on no plate).
  private static let darkInk: Set<String> = ["verge", "perplexity", "x", "github", "notion"]

  init(_ icon: SetupPreviewSpec.Icon, size: CGFloat = Metrics.faviconSize, forcesLight: Bool = false) {
    self.icon = icon
    self.size = size
    self.forcesLight = forcesLight
    super.init(frame: .zero)
    clip.masksToBounds = true
    clip.cornerCurve = .continuous
    plate.backgroundColor = NSColor.white.cgColor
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
      observation = TwinObservation(value: { [weak self] in self?.siteImage }, changed: { [weak self] _ in self?.take(); self?.needsLayout = true })
    } else if case .dew = icon {
      observation = TwinObservation(value: { TwinSetupLogo.shown }, changed: { [weak self] _ in self?.take(); self?.needsLayout = true })
    }
    needsLayout = true
  }

  /// What the icon shows now: the page's favicon (`.site`), Dew's logo (`.dew`).
  private func take() {
    shownSite = siteImage
    if case .dew = icon { shownLogo = TwinSetupLogo.image() } else { shownLogo = nil }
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
      picture.contents = shownLogo
    case .site:
      if let image = shownSite {
        picture.contents = image.layerContents(forContentsScale: scale)
      } else {
        let appearance = forcesLight ? (NSAppearance(named: .aqua) ?? effectiveAppearance) : effectiveAppearance
        picture.contents = TwinSymbols.image("app.fill", pointSize: side, color: .labelColor, appearance: appearance, scale: scale)?.image
        picture.opacity = 0.1
      }
    }
    picture.contentsScale = scale
  }
}
