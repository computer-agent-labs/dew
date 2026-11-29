import AppKit
import DewCore

/// A top bar button (ButtonStyles.swift's `TopBarButtonStyle`, in AppKit): an SF Symbol at 16 pt in the band's icon ink
/// (secondary, or primary on a band the secondary ink doesn't read on: `ToolbarInk.strong`), 28 pt tall, at most 35 pt
/// wide (its glyph plus 5 pt each side), clipped to a 5 pt corner. Hovered, the glyph grows to 1.2× on SwiftUI's
/// `interactiveSpring()`; disabled, it's at half opacity.
@MainActor
final class TwinTopBarButton: NSView {
  /// Enabled to an assistive app as today's SwiftUI control is (`NSView`'s own answer reads as dimmed), dimmed only while it is.
  override func isAccessibilityEnabled() -> Bool { isEnabled }
  var action: (() -> Void)?
  var isEnabled = true { didSet { if isEnabled != oldValue { updateLook(animated: false); TwinPointer.refresh(self) } } }

  /// Out of the accessibility tree while it isn't drawn, as SwiftUI leaves a view at opacity 0 out.
  override func isAccessibilityElement() -> Bool { super.isAccessibilityElement() && TwinAccessibility.isDrawn(self) }
  /// The band's ink (nil: off the band, the secondary ink).
  var ink: ToolbarInk? { didSet { if ink != oldValue { updateLook(animated: true) } } }
  var symbol: String { didSet { if symbol != oldValue { updateImage(animated: true) } } }
  /// `pulsing(_, intensity: .strong)` (Dew Agent while a page is reworded): an undamped spring (response 1 s, damping 0)
  /// toward 1.1× and −4°, so the glyph swings between 1 and 1.2× and 0 and −8° once a second, for as long as it's on.
  var pulsing = false { didSet { if pulsing != oldValue { updatePulse() } } }

  private func updatePulse() {
    // On its key: the words pulse softly (`.pulsing(rewording, intensity: .soft)`), the glyph as it does elsewhere.
    if let keyLabel, !keyCompact {
      TwinPulse.set(false, on: glyph)
      keyLabel.wantsLayer = true
      if let layer = keyLabel.layer { TwinPulse.set(pulsing, on: layer, intensity: .soft) }
    } else {
      if let layer = keyLabel?.layer { TwinPulse.set(false, on: layer) }
      TwinPulse.set(pulsing, on: glyph, intensity: .strong)
    }
  }

  // MARK: Ask Dew's raised key (TopBarView.swift's `DewAgentKeyStyle`)

  /// The words it says on a raised glass key (Ask Dew in the sidebar's row, the pick 2026-11-28); nil: a glyph
  /// as the top bar's others. Set once, by `makeKey`.
  private(set) var keyTitle: String?
  /// The key shows its glyph, not its words (`ButtonFold.compactDewAgent`: the row too narrow for them).
  var keyCompact = false {
    didSet {
      guard keyCompact != oldValue, keyTitle != nil else { return }
      keyLabel?.isHidden = keyCompact
      content.isHidden = !keyCompact
      updatePulse()
      invalidateIntrinsicContentSize()
      needsLayout = true
    }
  }
  /// The key's glass (`EmbossedCardBackground(stepsUp: false, raisedKey: true)`): what Tips ring.
  private var keyFace: TwinEmbossedCard?
  private var keyLabel: TwinKeyLabel?
  /// Pressed on its key: flat (`!pressed`) until the release.
  private var keyPressed = false { didSet { if keyPressed != oldValue { updateKeyFace() } } }
  /// What Tips point at: the key, or the button.
  var hintTarget: NSView { keyFace ?? self }

  /// Makes it `title` on a raised key (`DewAgentKeyStyle`): the glass under the words, 24 pt tall in its 28, radius 8, the
  /// page rows' emboss and key's side, its light full white in light; no 1.2× hover (a light wash instead); pressed, flat.
  // A raised key on a button (design rule G14): the pick for Ask Dew (2026-11-28).
  func makeKey(title: String, app: AppState) {
    guard keyTitle == nil else { return }
    keyTitle = title
    layer?.masksToBounds = false
    let face = TwinEmbossedCard(app: app)
    face.cornerRadius = Metrics.dewAgentKeyCornerRadius
    face.stepsUp = false
    face.raisedKey = true
    addSubview(face)
    keyFace = face
    let label = TwinKeyLabel(labelWithString: title)
    label.font = .systemFont(ofSize: 13, weight: .medium)
    label.setAccessibilityElement(false)
    addSubview(label)
    keyLabel = label
    // The glyph (shown compact) over the glass: a layer of this view's own sits under its subviews' otherwise.
    content.zPosition = 3
    content.isHidden = !keyCompact
    label.isHidden = keyCompact
    updateLook(animated: false)
    invalidateIntrinsicContentSize()
    needsLayout = true
  }

  /// Its width on its key showing its glyph (`compact`) or its words, whichever it shows now (what the row fits from).
  func keyWidth(compact: Bool) -> CGFloat {
    // The words' own width, as a SwiftUI `Text` takes it (a label's intrinsic width adds its cell's few points).
    let words = keyLabel.map { ($0.stringValue as NSString).size(withAttributes: [.font: $0.font ?? .systemFont(ofSize: 13, weight: .medium)]).width } ?? 0
    let inner = compact ? glyphSize.width : words
    return inner + 2 * (compact ? Metrics.dewAgentKeyGlyphInset : Metrics.dewAgentKeyWordsInset)
  }

  private func updateKeyFace() {
    guard let keyFace else { return }
    keyFace.embossed = !keyPressed
    keyFace.washColor = hovering && !keyPressed ? NSColor(name: nil) { ColorMath.isDark($0) ? .white.withAlphaComponent(0.08) : .black.withAlphaComponent(0.05) } : nil
  }

  /// The words' own label: draws them, takes no clicks (the button does).
  private final class TwinKeyLabel: TwinLabel {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }

  /// A button, not the title bar under it (today's top bar is a hosting view over `TopBarChromeNSView`, neither of which
  /// moves the window). Two quick presses are the button's too (`TwinTitlebarClickClaim`), not the title bar's
  /// double-click, which zoomed the window, so the second press's release fell outside the moved button.
  override var mouseDownCanMoveWindow: Bool { false }
  /// The first click into a window that isn't key presses it, as today's SwiftUI `Button`s in the top bar's hosting view
  /// do (today's back and forward don't, and neither do the twin's, `TopBarHistoryButtonNSView`). Without it AppKit kept
  /// the click to bring the window forward: the tour's Lazy Search step, clicked with Dew behind, never opened Lazy Search.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  /// A colour of its own instead of the band's ink (Dew Agent's while the chat shows); nil: the ink.
  var tint: NSColor? { didSet { if tint != oldValue { updateLook(animated: true) } } }
  /// The curve a new symbol or ink moves on (LayerSymbol's: the change's own animation); nil: at once.
  var changeMotion: Animation?
  /// Any icon instead of `symbol` ("Your buttons": one of the person's own commands, an emoji among them, or a built-in
  /// moved here): `IconGlyph(icon:font: .system(size: 16), size: icon.isIconLike ? nil : 16, imageCornerRadius: 3)`.
  var icon: IconSpec? { didSet { if icon != oldValue { updateImage(animated: true) } } }
  /// "Your buttons" while customizing: the glyph a little smaller (`ButtonEditing.glyphScale`), so its − and the glyph
  /// share the button's width. Composed with the hover's scale (on the content), set on the glyph.
  private(set) var editScale: CGFloat = 1
  /// The right-click menu ("Your buttons": Remove Button, Customize Buttons); nil: none.
  var contextMenu: (() -> NSMenu?)?

  func setEditScale(_ scale: CGFloat, animation: Animation?) {
    guard scale != editScale else { return }
    editScale = scale
    // A key shrinks whole, its glass with its words or glyph (SwiftUI's `.scaleEffect` on the item), about its middle.
    if keyTitle != nil { scaleKey(animation: animation); return }
    TwinLayerMotion.set(glyph, "transform.scale", to: scale, animation: animation)
  }

  /// The key at `editScale` about its middle (the layer's anchor is its corner, as `TwinLocalProjects`' press).
  private func scaleKey(animation: Animation?) {
    guard let layer else { return }
    let c = CGPoint(x: bounds.midX, y: bounds.midY)
    let t = CATransform3DConcat(CATransform3DConcat(CATransform3DMakeTranslation(-c.x, -c.y, 0), CATransform3DMakeScale(editScale, editScale, 1)),
                                CATransform3DMakeTranslation(c.x, c.y, 0))
    TwinLayerMotion.replace(layer, "sublayerTransform", to: NSValue(caTransform3D: t), animation: animation)
  }

  // Pointer action: button-right-click
  override func menu(for event: NSEvent) -> NSMenu? { contextMenu?() ?? super.menu(for: event) }
  /// The same menu to an assistive app (Show Menu), as today's button under the bar's `.contextMenu`; only with one.
  override func accessibilityPerformShowMenu() -> Bool { TwinAccessibility.showContextMenu(of: self) }
  override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
    selector == #selector(accessibilityPerformShowMenu) ? contextMenu != nil : super.isAccessibilitySelectorAllowed(selector)
  }

  private let glyph = TwinStillLayer()
  /// The glyph's mask while it's a `LayerSymbol` (`layerSymbolFont`).
  private let glyphMask = TwinStillLayer()
  /// Drawn as today's `LayerSymbol` (focus mode's button): the font's key in `TwinLayerSymbols`' table (`system16`:
  /// `.system(size: Metrics.topBarSymbolSize)`); nil: a plain symbol.
  var layerSymbolFont: String? { didSet { if layerSymbolFont != oldValue { updateLook(animated: false) } } }
  /// The glyph and, under it, a progress bar (`DownloadsGlyph`): scaled together on hover.
  private let content = TwinStillLayer()
  private let track = TwinStillLayer()
  private let bar = TwinStillLayer()
  /// A 25 × 2 pt capsule 2 pt under the glyph, grey at 40 %, filled to `progress` in `progressTint`; nil: none.
  var progress: Double? { didSet { if progress != oldValue { needsLayout = true } } }
  var progressTint: NSColor = .controlAccentColor { didSet { if progressTint != oldValue { needsLayout = true } } }
  /// The fill's E2E id (`DownloadsGlyph`'s `.e2eFrame("topbar.downloads.progress")` on the fill capsule): a view over the
  /// fill carries it while the bar shows, made under E2E only (`UIAnchors.underE2E`); nil: none.
  var progressFrameID: String?
  private var progressProbe: NSView?
  private var glyphSize = CGSize(width: 16, height: 16)
  private var hovering = false
  private var tracking: NSTrackingArea?
  /// The asset name `updateImage` gave as the name (a caller's own name stays).
  private var assetLabel: String?

  init(symbol: String, identifier: String, action: (() -> Void)? = nil) {
    self.symbol = symbol
    self.action = action
    super.init(frame: NSRect(x: 0, y: 0, width: Metrics.topBarButtonMaxWidth, height: Metrics.topBarButtonHeight))
    wantsLayer = true
    addGestureRecognizer(TwinTitlebarClickClaim(target: nil, action: nil))
    layer?.cornerRadius = Metrics.topBarButtonCornerRadius
    layer?.cornerCurve = .continuous
    layer?.masksToBounds = true
    for l in [glyph, content, track, bar] {
      l.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull(), "backgroundColor": NSNull(), "frame": NSNull()]
    }
    layer?.addSublayer(content)
    content.addSublayer(glyph)
    // Today's `Capsule().fill`s: Core Animation's continuous corner at half the height (TwinShapes.fill).
    for l in [track, bar] { content.addSublayer(l) }
    setAccessibilityIdentifier(identifier)
    setAccessibilityRole(.button)
    setAccessibilityElement(true)
    updateImage()
    E2EViewFramesTwin.tag(self, identifier)
    TwinPointer.button(self) { [weak self] in self?.isEnabled ?? false }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// Moved without a new size, its glyph snaps to the pixels again (`TwinPixelSnap` depends on where it is).
  override func setFrameOrigin(_ newOrigin: NSPoint) {
    let moved = newOrigin != frame.origin
    super.setFrameOrigin(newOrigin)
    if moved { needsLayout = true }
  }

  /// Its width: the glyph's plus 5 pt on each side, at most 35 pt; on its key, the words' (or the glyph's) and the key's
  /// inset each side, as wide as that is.
  override var intrinsicContentSize: NSSize {
    if keyTitle != nil { return NSSize(width: keyWidth(compact: keyCompact), height: Metrics.topBarButtonHeight) }
    let width = min(Metrics.topBarButtonMaxWidth, glyphSize.width + 10)
    return NSSize(width: width, height: Metrics.topBarButtonHeight)
  }

  private func updateImage(animated: Bool = false) {
    // SwiftUI's `Button { } label: { Image(systemName:) }` reads as the symbol's own name ("Split View Horizontally
    // Left"); one of Dew's own symbols (`Image("dew.sparkle")`) as its asset's name ("dew.sparkle": the twin's had none, axdump at
    // 16011266d), unless its caller named it.
    let spoken = TwinSymbols.spokenName(symbol)
    if let name = spoken.name {
      setAccessibilityLabel(name)
      assetLabel = nil
    } else if !spoken.isSymbol, (accessibilityLabel() ?? "").isEmpty || accessibilityLabel() == assetLabel {
      setAccessibilityLabel(symbol)
      assetLabel = symbol
    }
    updateLook(animated: animated)
    invalidateIntrinsicContentSize()
    needsLayout = true
  }

  /// The glyph, drawn in the ink resolved in this view's appearance (a layer's contents don't follow it by themselves).
  private func updateLook(animated: Bool) {
    let ink: NSColor = tint ?? (self.ink?.strong == true ? .labelColor : .secondaryLabelColor)
    keyLabel?.textColor = ink
    // `TopBarItemButton`'s `IconGlyph(size: icon.isIconLike ? nil : 16)`: a glyph (a symbol, an emoji) at its own size, in
    // no box; an image in a 16 pt one. Its width is the button's ideal width, which decides what folds into the "…" (a
    // 20 pt box made each of the person's own commands 30 pt or more, not today's 23 or so: at 760 pt the twin folded one
    // more of them).
    let box: CGFloat = icon?.isIconLike == true ? 0 : 16
    // In the primary ink, not the band's: today's `IconGlyph` sets `.foregroundColor(color)` with no colour, which puts
    // the glyph back in the primary over the button style's secondary (the person's own Lock page glyph was near-black in
    // today's, grey here), a tint too (Dew Agent moved here is primary even while its chat
    // shows). A built-in at home draws its symbol below, in the band's ink or its tint.
    if let icon, let drawn = TwinIconGlyph.draw(icon, .init(color: .labelColor, fontSize: Metrics.topBarSymbolSize, size: box, height: box,
                                                           imageCornerRadius: 3),
                                                cache: nil, offline: true, appearance: effectiveAppearance, scale: window?.backingScaleFactor ?? 2) {
      glyph.removeAnimation(forKey: "twin.contents")
      leaveLayerSymbol()
      TwinSymbols.clear(glyph)
      drawn.apply(to: glyph)
      glyph.contentsScale = window?.backingScaleFactor ?? 2
      glyphSize = drawn.frame.size
      alphaValue = isEnabled ? 1 : StandardButtonMetrics.disabledOpacity
      return
    }
    if let image = TwinSymbols.image(symbol, pointSize: keyTitle != nil ? Metrics.dewAgentKeyGlyphSize : Metrics.topBarSymbolSize, color: ink, appearance: effectiveAppearance,
                                     scale: window?.backingScaleFactor ?? 2) {
      // LayerSymbol (focus mode): today's mask under the ink, from the table.
      if let frame = showLayerSymbol(image, ink: ink, animated: animated) {
        glyphSize = frame
        alphaValue = isEnabled ? 1 : StandardButtonMetrics.disabledOpacity
        return
      }
      leaveLayerSymbol()
      // LayerSymbol: a new symbol or ink fades over on the change's curve, in the render server (the bitmap fades); else
      // at once, as SwiftUI draws it (`apply(to:)`: a shape layer for most).
      if animated, let motion = changeMotion, glyph.contents != nil {
        TwinSymbols.clear(glyph)
        TwinLayerMotion.replace(glyph, "contents", to: image.image, animation: motion)
        glyph.contentsScale = image.scale
      } else {
        glyph.removeAnimation(forKey: "twin.contents")
        image.apply(to: glyph)
      }
      glyphSize = image.size
    }
    alphaValue = isEnabled ? 1 : StandardButtonMetrics.disabledOpacity
  }

  /// Today's `LayerSymbol` (focus mode's glyph): a layer filled with the ink under a mask, the mask SwiftUI's
  /// `ImageRenderer` bitmap of the symbol at the window's scale times the hover's 1.2, fitted into the glyph's frame
  /// (`resizeAspect`). The masks come from the build-time table (`TwinLayerSymbols`); false when it doesn't carry this
  /// one, and the symbol is drawn as before. A new symbol's mask and a new ink move on `changeMotion`. Returns the glyph's
  /// frame: the hidden `Image`'s, which the window-scale mask fills 1:1 (`ImageRenderer` renders that frame); the symbol
  /// image's own size is a point smaller on macOS 27 (18 against 19 pt for circle.circle), and the mask fitted into it drew
  /// focus mode's rings 5 % small at rest and hovered (the hover guard: ring radius 13.8 against 14.6 px).
  private func showLayerSymbol(_ image: TwinSymbols.Rendered, ink: NSColor, animated: Bool) -> CGSize? {
    guard let font = layerSymbolFont else { return nil }
    let windowScale = window?.backingScaleFactor ?? 2
    let scale = windowScale * (hovering ? 1.2 : 1)
    guard let mask = TwinLayerSymbols.mask(symbol, font: font, scale: scale) else { return nil }
    let rest = TwinLayerSymbols.mask(symbol, font: font, scale: windowScale) ?? mask
    let frame = CGSize(width: CGFloat(rest.width) / windowScale, height: CGFloat(rest.height) / windowScale)
    let color = ink.cgColor(in: effectiveAppearance)
    let motion = animated && glyph.mask === glyphMask ? changeMotion : nil
    glyph.removeAnimation(forKey: "twin.contents")
    TwinSymbols.clear(glyph)
    glyph.contents = nil
    glyphMask.contentsGravity = .resizeAspect
    glyphMask.contentsScale = scale
    glyphMask.frame = glyph.bounds
    glyph.mask = glyphMask
    TwinLayerMotion.replace(glyphMask, "contents", to: mask, animation: motion)
    TwinLayerMotion.replace(glyph, "backgroundColor", to: color, animation: motion)
    return frame
  }

  /// Back to a plain glyph layer (the table lacks the symbol, or the button isn't a `LayerSymbol` any more).
  private func leaveLayerSymbol() {
    guard glyph.mask === glyphMask else { return }
    glyph.mask = nil
    glyph.backgroundColor = nil
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    // A move to a band of the other scheme under a shell change fades on its curve, as its ink would (LayerSymbol).
    updateLook(animated: changeMotion != nil)
    // The progress bar's tint resolves again in the new appearance (`progressTint` compares first).
    needsLayout = true
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    updateLook(animated: false)
  }

  override func layout() {
    super.layout()
    if let keyFace {
      let face = CGRect(x: 0, y: (bounds.height - Metrics.dewAgentKeyHeight) / 2, width: bounds.width, height: Metrics.dewAgentKeyHeight)
      keyFace.frame = face
      if let keyLabel {
        let size = keyLabel.intrinsicContentSize
        keyLabel.frame = CGRect(x: face.midX - size.width / 2, y: face.midY - size.height / 2, width: size.width, height: size.height)
      }
      if editScale != 1 { scaleKey(animation: nil) }   // its middle moves when its width does (words, glyph)
    }
    // Centred; it scales about its centre.
    let showsBar = progress != nil
    let size = CGSize(width: showsBar ? max(glyphSize.width, 25) : glyphSize.width, height: glyphSize.height + (showsBar ? 4 : 0))
    content.bounds = CGRect(origin: .zero, size: size)
    content.position = CGPoint(x: bounds.midX, y: bounds.midY)
    // The glyph's bitmap 1:1 on the pixels SwiftUI draws today's on (`TwinPixelSnap`), not resampled half a pixel over.
    let contentOrigin = CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2)
    TwinPixelSnap.place(glyph, CGRect(x: contentOrigin.x + (size.width - glyphSize.width) / 2, y: contentOrigin.y,
                                      width: glyphSize.width, height: glyphSize.height), in: self, offset: contentOrigin)
    if glyph.mask === glyphMask { glyphMask.frame = glyph.bounds }
    track.isHidden = !showsBar
    bar.isHidden = !showsBar
    if let progress {
      let x = (size.width - 25) / 2
      TwinShapes.fill(track, CGRect(x: x, y: glyphSize.height + 2, width: 25, height: 2), radius: 1)
      // `Color.gray.opacity(0.4)`: the system grey (SwiftUI's `Color.gray`), resolved in this view's appearance.
      track.backgroundColor = NSColor.systemGray.opacity(0.4).cgColor(in: effectiveAppearance)
      TwinShapes.fill(bar, CGRect(x: x, y: glyphSize.height + 2, width: 25 * max(0, min(1, progress)), height: 2), radius: 1)
      bar.backgroundColor = progressTint.cgColor(in: effectiveAppearance)
    }
    placeProgressProbe(showsBar: showsBar, contentSize: size)
  }

  /// The fill's frame in this view, for its E2E id (`progressFrameID`): gone with the bar.
  private func placeProgressProbe(showsBar: Bool, contentSize size: CGSize) {
    guard let id = progressFrameID, showsBar, UIAnchors.underE2E else {
      progressProbe?.removeFromSuperview()
      progressProbe = nil
      return
    }
    let probe: NSView
    if let progressProbe {
      probe = progressProbe
    } else {
      probe = ProbeHost()
      addSubview(probe)
      progressProbe = probe
      E2EViewFramesTwin.tag(probe, id)
    }
    let origin = CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2)
    probe.frame = bar.frame.offsetBy(dx: origin.x, dy: origin.y)
  }

  /// Holds the fill's E2E probe: draws nothing, takes no clicks.
  private final class ProbeHost: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }

  // MARK: Hover and click

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: none — the hover look
    let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
    TwinHoverMoves.install()
  }

  // Pointer action: none — the hover look
  // Not where the app's last move says the pointer is elsewhere (`TwinHoverMoves.lastMoveIsOn`): AppKit's enter from the
  // hardware pointer, which a posted move left on the button.
  override func mouseEntered(with event: NSEvent) { if TwinHoverMoves.lastMoveIsOn(self) { setHovering(true) } }
  // Pointer action: none — the hover look (a move on it: an enter held back above takes now)
  override func mouseMoved(with event: NSEvent) {
    guard !hovering, visibleRect.contains(convert(event.locationInWindow, from: nil)) else { return }
    setHovering(true)
  }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) { setHovering(false) }

  private func setHovering(_ on: Bool) {
    let grown = on && isEnabled
    guard grown != hovering else { return }
    hovering = grown
    TwinHoverMoves.watch(self, hovered: grown) { [weak self] in self?.setHovering(false) }
    // LayerSymbol's mask is drawn finer while the button is grown (`hoverScale`), at once.
    if layerSymbolFont != nil { updateLook(animated: false) }
    // On its key: the wash, at once (no growing: a word grows past its key).
    if keyTitle != nil {
      updateKeyFace()
      return
    }
    let scale: CGFloat = grown ? 1.2 : 1
    TwinLayerMotion.set(content, "transform.scale", to: scale, animation: AnimationPolicy.app(.interactiveSpring()))
  }

  // Pointer action: none — a button (its key goes flat while held)
  override func mouseDown(with event: NSEvent) {
    if keyTitle != nil, isEnabled { keyPressed = true }
  }

  // Pointer action: none — a button (its key goes flat while held, as `.buttonStyle`'s `isPressed`)
  override func mouseDragged(with event: NSEvent) {
    guard keyTitle != nil, isEnabled else { return }
    keyPressed = bounds.contains(convert(event.locationInWindow, from: nil))
  }

  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    keyPressed = false
    guard isEnabled, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
    action?()
  }

  override func accessibilityPerformPress() -> Bool {
    guard isEnabled else { return false }
    action?()
    return true
  }
}

/// A top-bar button's hover goes by where the app's mouse events say the pointer is, as SwiftUI's does: today's hover
/// follows each event's place in its hosting view, while an AppKit tracking area also follows the hardware pointer. A
/// move posted elsewhere with the hardware pointer left on the button (a test's, or an inactive app's) gave the twin an
/// exit at the posted place and then an enter again at the hardware pointer's, so the button stayed lit where today's
/// was at rest. In one run, focus mode's ◎ stayed in its hovered look from the tooltips test on, through "Your
/// buttons"' own-new-page and editor captures (237 / 241 px), parks on the page and all; `pixel-topbar-hover` checks it.
/// So: a hovered button lets go on the first move in its window that isn't on it, and an enter counts only where the
/// last move in its window was on it (or none was seen there); a move on it then hovers it (its area asks for moves).
/// One monitor for the app.
@MainActor
enum TwinHoverMoves {
  private final class Entry {
    weak var view: NSView?
    let off: () -> Void
    init(_ view: NSView, _ off: @escaping () -> Void) {
      self.view = view
      self.off = off
    }
  }

  private static var entries: [ObjectIdentifier: Entry] = [:]
  private static var monitor: Any?
  /// The last move the app was given: its window's number and its place there.
  private static var last: (window: Int, point: NSPoint)?

  /// Once, with the first button's tracking area.
  static func install() {
    guard monitor == nil else { return }
    // Pointer action: none — the hover look (where the pointer is, by the app's own moves)
    monitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { event in
      nonisolated(unsafe) let e = event
      MainActor.assumeIsolated { moved(e) }
      return event
    }
  }

  /// `view` hovered (until `off`) or not any more.
  static func watch(_ view: NSView, hovered: Bool, off: @escaping () -> Void) {
    entries[ObjectIdentifier(view)] = hovered ? Entry(view, off) : nil
  }

  /// Whether an enter on `view` stands: the last move in its window was on it, or the app has seen none there.
  static func lastMoveIsOn(_ view: NSView) -> Bool {
    guard let window = view.window, let last, last.window == window.windowNumber else { return true }
    return view.visibleRect.contains(view.convert(last.point, from: nil))
  }

  private static func moved(_ event: NSEvent) {
    guard let window = event.window else { return }
    last = (window.windowNumber, event.locationInWindow)
    for (key, entry) in entries {
      guard let view = entry.view else {
        entries[key] = nil
        continue
      }
      guard view.window === window, !view.visibleRect.contains(view.convert(event.locationInWindow, from: nil)) else { continue }
      entry.off()
    }
  }
}

/// `StandardButtonStyle.disabledOpacity`, without SwiftUI.
enum StandardButtonMetrics {
  static let disabledOpacity: CGFloat = 0.5
}

/// A press on a top-bar button is the button's, as on an NSButton or a SwiftUI button there: the title bar's own
/// double-click recognizer (`NSTitledFrame`'s, which zooms the window on two quick presses anywhere in the title-bar
/// strip, whatever view takes them) waits for this one to fail, which it doesn't. It takes no events from the view.
@MainActor
final class TwinTitlebarClickClaim: NSClickGestureRecognizer {
  override init(target: Any?, action: Selector?) {
    super.init(target: target, action: action)
    delaysPrimaryMouseButtonEvents = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func shouldBeRequiredToFail(by other: NSGestureRecognizer) -> Bool {
    guard let mine = view, let theirs = other.view else { return false }
    return !theirs.isDescendant(of: mine)
  }
}
