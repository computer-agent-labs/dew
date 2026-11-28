import AppKit
import DewCore

// The cards at a window's top right (Content/Feedback/NeedsYouCornerLayer.swift's `NeedsYouCard` and `CornerPageCard`,
// in AppKit; one look): the floating tip card at the toast's
// width, reused (design rule K1). `HintA2StripBody` on the tip's own surface (`HintCardShape(side: nil, tip: nil)`, radius 14: live
// glass over the page with the rows' emboss, design rule G7's outline), 11 x 9 in: the 12 pt icon (the accent ✋ for an agent's ask,
// the site's favicon or the Dew mark for a page's), the title in the brand font 13.5 bold, the toast's ✕ (design rule X10), the 12 pt body
// (up to 3 lines on a needs-you card); then the card's answers. No shadow but the emboss's, no backdrop (design rules G17, G18).
// Every control is the person's alone.

/// The card's surface (`HintCardSurface(shape:outline:lightFillOpacity:lightTintDarken:lightTintHueShift:darkOutline:)`):
/// Dew's Liquid Glass cut to the card's shape, tinted with the theme's background (light: 92 %, three HSLuv levels under
/// the theme's and its hue turned 8° toward cream, design rule C11; dark: the app's 85 %; Ink glass in incognito), the rows' emboss on
/// its outline, design rule G7's outline (1 pt primary 5 %) in light and as dark's hairline. In full screen, with Reduce Transparency,
/// or where our glass can't draw: the theme's solid background with the tips' hairline (light 0.5 pt at 30 %).
@MainActor
final class TwinCornerSurface: NSView {
  private let app: AppState
  let shape = HintCardShape(side: nil, tip: nil)
  private let glassClip = HintLayerView()
  private let glassMask = CAShapeLayer()
  private let glass = MaxGlassView()
  private let veilView = HintLayerView()
  private let veil = CAShapeLayer()
  private let surfaceView = HintLayerView()
  private let surface = TwinStillLayer()
  private let edgeView = HintLayerView()
  private let edge = CAShapeLayer()
  private let edgeClip = CAShapeLayer()
  private var colors: TwinPaletteColors
  private var increaseContrast = false
  private var reduceTransparency = false
  private var observations: [TwinObservation] = []
  private var styledFor: String?

  init(app: AppState) {
    self.app = app
    colors = TwinPaletteColors(app.palette)
    super.init(frame: .zero)
    wantsLayer = true
    layer?.masksToBounds = false
    let still: [String: CAAction] = ["path": NSNull(), "fillColor": NSNull(), "strokeColor": NSNull(), "lineWidth": NSNull(),
                                     "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
    for shapeLayer in [glassMask, veil, edge, edgeClip] { shapeLayer.actions = still }
    glass.outline = .rect(radius: 0, continuous: false)
    glassClip.layer?.mask = glassMask
    glassClip.addSubview(glass)
    veil.fillColor = nil
    veilView.layer?.addSublayer(veil)
    surfaceView.layer?.addSublayer(surface)
    edge.fillColor = nil
    edge.mask = edgeClip
    edgeView.layer?.addSublayer(edge)
    for view in [glassClip, veilView, surfaceView, edgeView] as [NSView] { addSubview(view) }
    let flags = MaxGlassDisplay.shared
    increaseContrast = flags.increaseContrast
    reduceTransparency = flags.reduceTransparency
    observations.append(TwinObservation(value: { [flags.increaseContrast, flags.reduceTransparency] }, changed: { [weak self] _ in
      guard let self else { return }
      self.increaseContrast = flags.increaseContrast
      self.reduceTransparency = flags.reduceTransparency
      self.restyle(force: true)
    }))
    observations.append(TwinPaletteColors.observe({ [weak app] in app?.palette }) { [weak self] colors in
      self?.colors = colors
      self?.restyle(force: true)
    })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func isAccessibilityElement() -> Bool { false }

  private var usesGlass: Bool {
    if #available(macOS 26, *) { return colors.glassFrame && !reduceTransparency && !MaxGlass.drawsFlat }
    return false
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle(force: true)
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    restyle(force: true)
  }

  override func layout() {
    super.layout()
    restyle(force: false)
  }

  private func restyle(force: Bool) {
    let size = bounds.size
    guard size.width > 0, size.height > 0 else { return }
    let appearance = effectiveAppearance
    let dark = ColorMath.isDark(appearance)
    let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    let liveGlass = usesGlass
    let key = "\(size)|\(dark)|\(scale)|\(liveGlass)|\(increaseContrast)"
    guard force || key != styledFor else { return }
    styledFor = key
    let reach = HintArt.surfaceReach
    let cardRect = CGRect(origin: .zero, size: size)
    let outlinePath = shape.path(in: cardRect)
    let alpha: Double = liveGlass
      ? (colors.incognito ? InkGlass.glassFillOpacity : dark ? Palette.glassFillOpacity(dark: true) : NeedsYouCornerLook.lightFillOpacity)
      : 1
    let tint = liveGlass && !dark && !colors.incognito
      ? colors.background.darken(by: NeedsYouCornerLook.lightTintDarken, invertInDarkMode: false)
        .rotateHue(by: NeedsYouPlacement.lightTintHueShift(on: colors.background.rgba(for: NSAppearance(named: .aqua)!), NeedsYouCornerLook.lightTintHueShift))
      : colors.background
    let fill = tint.opacity(alpha).cgColor(in: appearance)
    let lightHairline: CGColor? = (!liveGlass && !dark) ? NSColor.labelColor.opacity(0.3).cgColor(in: appearance) : nil
    let outline: CGColor? = liveGlass && !dark ? NSColor.labelColor.opacity(0.05).cgColor(in: appearance) : nil
    let rim: (opacity: CGFloat, width: CGFloat) = liveGlass ? (0.05, 2) : (0.16, 1.5)
    let contrastLook = liveGlass && MaxGlassRimView.drawsNow
      ? MaxGlassContrastLook.make(increase: increaseContrast, dark: dark, reduceTransparency: reduceTransparency)
      : nil
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    glassClip.isHidden = !liveGlass
    if liveGlass {
      glassClip.frame = cardRect
      glassMask.frame = cardRect
      glassMask.path = outlinePath
      glass.frame = cardRect
      glass.dark = dark
    }
    veilView.frame = cardRect
    veil.frame = cardRect
    veil.path = outlinePath
    veil.fillColor = contrastLook?.veil
    veil.isHidden = contrastLook?.veil == nil
    surfaceView.frame = cardRect
    if let image = HintArt.surface(size: size, shape: shape, fill: fill, dark: dark, scale: scale, lightHairline: lightHairline,
                                   darkRim: rim, lightOutline: outline) {
      surface.contents = image
      surface.contentsScale = scale
    }
    surface.frame = CGRect(x: -reach, y: -reach, width: size.width + 2 * reach, height: size.height + 2 * reach)
    edgeView.frame = cardRect
    edge.frame = cardRect
    edgeClip.frame = cardRect
    edge.path = outlinePath
    edgeClip.path = outlinePath
    edge.isHidden = contrastLook == nil
    if let contrastLook {
      edge.strokeColor = contrastLook.edge
      edge.lineWidth = contrastLook.edgeWidth * 2
    }
    CATransaction.commit()
  }
}

/// The corner cards' look (`NeedsYouCard`'s statics): the light glass's tint and the accent ink's contrast.
@MainActor
enum NeedsYouCornerLook {
  /// Insets.
  static let insets = CGSize(width: 11, height: 9)
  /// The glass's light-mode tint: the theme's tint at 0.92, as a raised face on a floating panel (design rule G13; design rule C11).
  static let lightFillOpacity = 0.92
  /// The tint's step under the theme's in light mode (design rule C11; the corner cards' climb).
  static let lightTintDarken = 4.0
  /// The tint's hue turned toward cream with that step.
  static let lightTintHueShift = 8.0
  /// The accent ink's contrast on the theme's background (the ✋, Go to it, +N more; design rule C10, fixed in the ink: design rule C11).
  static let accentInkContrast = 5.0

  static var increasedContrast: Bool { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }

  /// The accent as the card's ✋ and Go to it draw it.
  static func accentInk(_ colors: TwinPaletteColors) -> NSColor {
    colors.accent.readable(on: colors.background, minimum: increasedContrast ? 7 : accentInkContrast)
  }

  /// Every corner card's ink: the tip's on glass, its ✋ in the card's deeper accent.
  static func ink(_ colors: TwinPaletteColors) -> HintInk {
    let ic = increasedContrast
    return HintInk(title: .labelColor, body: NSColor.labelColor.opacity(ic ? 1 : 0.8), mainFill: colors.accent,
                   mainLabel: colors.background, quietLabel: NSColor.labelColor.opacity(ic ? 1 : 0.7), discInk: accentInk(colors))
  }

  /// A page's real favicon, as its row shows it: never fetched for a card (the Dew mark stands in, design rule I3).
  static func favicon(of tab: BrowserTab?) -> NSImage? {
    guard let tab else { return nil }
    let icon = FaviconLoader.shared.rowIcon(engineImage: tab.liveState.faviconImage, faviconURL: tab.faviconURL, pageURL: tab.url,
                                            isPrivate: tab.isPrivatePage, preferOffline: true)
    if case .image(let image) = icon { return image }
    return nil
  }
}

/// The toast's dismiss on a card's title line (design rule X10, `HintA2StripBody.Trailing.close`): `multiply` 13 semibold in the
/// secondary colour at 90 %, no plate, at the trailing edge of a 22 pt square (the buttons' edge below it).
@MainActor
final class TwinCornerClose: NSView {
  private let glyph = TwinStillLayer()
  var action: (() -> Void)?

  init(label: String, id: String) {
    super.init(frame: .zero)
    wantsLayer = true
    glyph.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(glyph)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityLabel(label)
    setAccessibilityIdentifier(id)
    E2EViewFramesTwin.tag(self, id)
    TwinPointer.button(self)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func accessibilityPerformPress() -> Bool { action?(); return true }

  override func layout() {
    super.layout()
    guard let image = TwinSymbols.image("multiply", pointSize: 13, weight: .semibold, color: NSColor.secondaryLabelColor.opacity(0.9),
                                        appearance: effectiveAppearance, scale: window?.backingScaleFactor ?? 2) else { return }
    image.apply(to: glyph)
    glyph.frame = CGRect(x: bounds.width - image.size.width, y: ((bounds.height - image.size.height) / 2 * 2).rounded() / 2,
                         width: image.size.width, height: image.size.height)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) {}
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
  }
}

/// A needs-you card's Go to it on its title's line, just left of the ✕ (`NeedsYouGoToArrow`): `arrow.up.forward`
/// 12 semibold in design rule K25's 24 x 24 squircle at radius 6, the secondary ink, the plate primary 8 % under the pointer and 14 %
/// pressed (design rule M2), Dew's tooltip "Go to it", VoiceOver's "Go to it". Another agent's click is refused.
@MainActor
final class TwinNeedsYouGoToArrow: NSView {
  static let size: CGFloat = 24
  private let plate = TwinStillLayer()
  private let glyph = TwinStillLayer()
  private let action: () -> Void
  private var hovering = false
  private var pressed = false
  private var tracking: NSTrackingArea?
  private var tip: TwinToolTip?

  init(app: AppState, id: String, action: @escaping () -> Void) {
    self.action = action
    super.init(frame: .zero)
    wantsLayer = true
    glyph.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(plate)
    layer?.addSublayer(glyph)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityLabel("Go to it")
    setAccessibilityIdentifier(id)
    E2EViewFramesTwin.tag(self, id)
    TwinPointer.button(self)
    tip = TwinToolTip(on: self, app: app, text: { "Go to it" }, side: .above)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private func press() {
    guard !AgentInput.refuse(NeedsYou.onlyYouAnswer) else { return }
    action()
  }

  override func accessibilityPerformPress() -> Bool { press(); return true }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    TwinShapes.fill(plate, bounds, radius: 6)
    let color = NSColor.labelColor.opacity(pressed ? 0.14 : hovering ? 0.08 : 0).cgColor(in: appearance)
    TwinLayerMotion.replace(plate, "backgroundColor", to: color, animation: AnimationPolicy.app(.easeOut(duration: 0.1)))
    guard let image = TwinSymbols.image("arrow.up.forward", pointSize: 12, weight: .semibold, color: .secondaryLabelColor,
                                        appearance: appearance, scale: window?.backingScaleFactor ?? 2) else { return }
    image.apply(to: glyph)
    glyph.frame = CGRect(x: ((bounds.width - image.size.width) / 2 * 2).rounded() / 2, y: ((bounds.height - image.size.height) / 2 * 2).rounded() / 2,
                         width: image.size.width, height: image.size.height)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: none — the hover plate (design rule K25)
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  // Pointer action: none — the hover plate (design rule K25)
  override func mouseEntered(with event: NSEvent) { hovering = true; needsLayout = true }
  // Pointer action: none — the hover plate (design rule K25)
  override func mouseExited(with event: NSEvent) { hovering = false; needsLayout = true }
  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) { pressed = true; needsLayout = true }
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    guard pressed else { return }
    pressed = false
    needsLayout = true
    if bounds.contains(convert(event.locationInWindow, from: nil)) { press() }
  }
}

/// One card at the corner (`HintA2StripBody` on `HintCardSurface`, 11 x 9 in): its icon, title and ✕ on one line (22 pt,
/// or the title's height when it wraps), 5 pt under it its body, 5 pt under that what it shows below (its answers).
@MainActor
final class TwinCornerCard: NSView {
  enum Icon {
    case symbol(String)
    case favicon(NSImage)
    case dewMark
  }

  let id: String
  let app: AppState
  private let surface: TwinCornerSurface
  /// The icon's layer, in a view of its own over the surface (a raw sublayer of the card's layer would sit under its
  /// subviews' layers, the glass included).
  private let iconView = HintLayerView()
  private let iconLayer = TwinStillLayer()
  private let icon: Icon
  private let title = TwinWrapLabel(wrappingLabelWithString: "")
  private let titleText: String
  private let titleLines: Int
  private let close: TwinCornerClose
  /// On the title's line just before the ✕ (a needs-you card's ↗ Go to it).
  private let accessory: NSView?
  private let bodyText: String?
  private let body = TwinWrapLabel(wrappingLabelWithString: "")
  private let bodyLines: Int
  let below: (any TwinCornerPart)?
  private var colors: TwinPaletteColors
  private var observation: TwinObservation?
  /// Parts drawn in the card's ink (Go to it, +N more's): restyled with it.
  var restyleParts: [(TwinPaletteColors) -> Void] = []

  static let headerHeight: CGFloat = 22

  init(app: AppState, id: String, icon: Icon, title: String, titleLines: Int = 1, titleID: String? = nil, body: String?,
       bodyLines: Int = 0, closeID: String, below: (any TwinCornerPart)?, accessory: NSView? = nil, close action: @escaping () -> Void) {
    self.app = app
    self.id = id
    self.icon = icon
    titleText = title
    self.titleLines = titleLines
    bodyText = body?.isEmpty == false ? body : nil
    self.bodyLines = bodyLines
    self.below = below
    self.accessory = accessory
    surface = TwinCornerSurface(app: app)
    close = TwinCornerClose(label: "Dismiss", id: closeID)
    colors = TwinPaletteColors(app.palette)
    super.init(frame: .zero)
    wantsLayer = true
    layer?.masksToBounds = false
    addSubview(surface)
    iconLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    iconLayer.contentsGravity = .resizeAspect
    iconView.layer?.addSublayer(iconLayer)
    addSubview(iconView)
    self.title.font = TwinSignInFonts.display(13.5, bold: true)
    self.title.stringValue = title
    self.title.maximumNumberOfLines = titleLines
    if titleLines == 1 {
      self.title.lineBreakMode = .byTruncatingTail
      self.title.cell?.truncatesLastVisibleLine = true
    }
    self.title.setAccessibilityRole(.staticText)
    addSubview(self.title)
    if let titleID { E2EViewFramesTwin.tag(self.title, titleID) }
    close.action = action
    addSubview(close)
    if let accessory { addSubview(accessory) }
    if let bodyText {
      self.body.attributedStringValue = Self.bodyWords(bodyText, ink: NSColor.labelColor)
      self.body.maximumNumberOfLines = bodyLines
      if bodyLines > 0 {
        self.body.lineBreakMode = .byTruncatingTail
        self.body.cell?.truncatesLastVisibleLine = true
      }
      addSubview(self.body)
    }
    if let below { addSubview(below) }
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel(title)
    observation = TwinPaletteColors.observe({ [weak app] in app?.palette }) { [weak self] colors in
      guard let self else { return }
      self.colors = colors
      self.restyle()
    }
    restyle()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// The body's 12 pt words on 17 pt lines (`HintBodyText`'s 18.5 at 13 pt, at 12: (12 × 1.42 × 2).rounded() / 2).
  static func bodyWords(_ text: String, ink: NSColor) -> NSAttributedString {
    let font = NSFont.systemFont(ofSize: 12)
    let lineHeight = (12 * 1.42 * 2).rounded() / 2
    let natural = ceil(font.ascender - font.descender + font.leading)
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineSpacing = max(0, lineHeight - natural)
    return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: ink, .paragraphStyle: paragraph])
  }

  private var ink: HintInk { NeedsYouCornerLook.ink(colors) }

  func restyle() {
    let ink = self.ink
    title.textColor = ink.title
    if let bodyText { body.attributedStringValue = Self.bodyWords(bodyText, ink: ink.body) }
    for part in restyleParts { part(colors) }
    needsLayout = true
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    needsLayout = true
  }

  /// The icon's size: a favicon or the Dew mark 14 pt (`size + 2`), a symbol its own at 12 pt semibold.
  private func iconSize(_ appearance: NSAppearance, _ scale: CGFloat) -> CGSize {
    switch icon {
    case .favicon, .dewMark: return CGSize(width: 14, height: 14)
    case .symbol(let name):
      return TwinSymbols.image(name, pointSize: 12, weight: .semibold, color: ink.discInk, appearance: appearance, scale: scale)?.size
        ?? CGSize(width: 12, height: 12)
    }
  }

  private func titleWidth(inner: CGFloat, icon: CGSize) -> CGFloat {
    // The stack's 6 pt thrice and the spacer's 4: the title's room beside the icon and the ✕ (and the ↗, 6 before it).
    max(0, inner - icon.width - 6 - 6 - 4 - 6 - 22 - (accessory == nil ? 0 : TwinNeedsYouGoToArrow.size + 6))
  }

  private func titleHeight(_ width: CGFloat) -> CGFloat {
    ceil(title.sizeThatFits(NSSize(width: width + 4, height: .greatestFiniteMagnitude)).height)
  }

  private func bodyHeight(_ width: CGFloat) -> CGFloat {
    guard bodyText != nil else { return 0 }
    return ceil(body.sizeThatFits(NSSize(width: width + 4, height: .greatestFiniteMagnitude)).height)
  }

  func height(width: CGFloat) -> CGFloat {
    let inner = width - 2 * NeedsYouCornerLook.insets.width
    let iconSize = iconSize(effectiveAppearance, window?.backingScaleFactor ?? 2)
    var h = NeedsYouCornerLook.insets.height
    h += max(Self.headerHeight, titleHeight(titleWidth(inner: inner, icon: iconSize)))
    if bodyText != nil { h += 5 + bodyHeight(inner) }
    if let below, !below.isHidden {
      let bh = below.height(width: inner)
      if bh > 0 { h += 5 + bh }
    }
    return ceil(h + NeedsYouCornerLook.insets.height)
  }

  override func layout() {
    super.layout()
    surface.frame = bounds
    iconView.frame = bounds
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    let x = NeedsYouCornerLook.insets.width
    let inner = bounds.width - 2 * x
    var y = NeedsYouCornerLook.insets.height
    let iconSize = iconSize(appearance, scale)
    let tw = titleWidth(inner: inner, icon: iconSize)
    let th = titleHeight(tw)
    let header = max(Self.headerHeight, th)
    // One line: as wide as its words (the ✕ stays at the end); wrapped: the room.
    let natural = ceil(title.attributedStringValue.size().width) + 1
    let titleX = x + iconSize.width + 6
    title.frame = CGRect(x: titleX - 2, y: y + ((header - th) / 2 * 2).rounded() / 2, width: min(natural, tw) + 4, height: th)
    let iconY = y + ((header - iconSize.height) / 2 * 2).rounded() / 2
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    switch icon {
    case .symbol(let name):
      TwinSymbols.clear(iconLayer)
      if let image = TwinSymbols.image(name, pointSize: 12, weight: .semibold, color: ink.discInk, appearance: appearance, scale: scale) {
        image.apply(to: iconLayer)
      }
      iconLayer.cornerRadius = 0
      iconLayer.masksToBounds = false
    case .favicon(let image):
      TwinSymbols.clear(iconLayer)
      iconLayer.contents = image.layerContents(forContentsScale: scale)
      iconLayer.contentsScale = scale
      iconLayer.cornerRadius = Metrics.faviconCornerRadius
      iconLayer.cornerCurve = .continuous
      iconLayer.masksToBounds = true
    case .dewMark:
      TwinSymbols.clear(iconLayer)
      iconLayer.contents = TwinDewMark.image(points: 14, icon: DewImage.logoChoice, appearance: appearance, scale: scale)
      iconLayer.contentsScale = scale
      iconLayer.cornerRadius = 0
      iconLayer.masksToBounds = false
    }
    iconLayer.frame = CGRect(x: x, y: iconY, width: iconSize.width, height: iconSize.height)
    CATransaction.commit()
    close.frame = CGRect(x: x + inner - 22, y: y + (header - 22) / 2, width: 22, height: 22)
    // The ↗ 6 before the ✕, its squircle 1 past the ✕'s line each way.
    accessory?.frame = CGRect(x: close.frame.minX - 6 - TwinNeedsYouGoToArrow.size, y: y + (header - TwinNeedsYouGoToArrow.size) / 2,
                              width: TwinNeedsYouGoToArrow.size, height: TwinNeedsYouGoToArrow.size)
    y += header
    if bodyText != nil {
      let bh = bodyHeight(inner)
      body.frame = CGRect(x: x - 2, y: y + 5, width: inner + 4, height: bh)
      y += 5 + bh
    }
    if let below, !below.isHidden {
      let bh = below.height(width: inner)
      below.frame = CGRect(x: x, y: y + (bh > 0 ? 5 : 0), width: inner, height: bh)
    }
  }
}

extension NSView {
  /// A part of a corner card changed its height (a reply's next line, a device found, a problem said): the column lays
  /// its cards out again.
  @MainActor func cornerCardResized() {
    var view: NSView? = self
    while let current = view {
      if let column = current as? TwinNeedsYouColumn {
        column.cardResized()
        return
      }
      current.needsLayout = true
      view = current.superview
    }
  }
}

// MARK: - The two kinds of card

@MainActor
enum TwinCornerCards {
  /// A needs-you card (`NeedsYouCard`): "<Agent> needs you" with the accent ✋, "<task>: <what it needs>", the ✕ (a held
  /// question's: the person's own dismissal, as on its page; a chat's ask's only hides its card). A quick ask (design rule A10): its
  /// answers under the body, every one the source offers (the rest in the main button's ⌄, design rule A9), Go to it the ↗ just left of
  /// the ✕ (design rule A7); a big ask: its line in one or two lines and one trailing filled Go to it (design rule A8).
  static func needsYou(app: AppState, entry: NeedsYou.Entry, host: NeedsYou.Host) -> TwinCornerCard {
    let needsYou = app.services.needsYou
    // A permission's task on a line of its own, cut alone, and what it needs whole under it. A T3
    // Code thread's: its name, then "Waiting for you in T3 Code" in the quiet ink.
    let split = entry.keepsNeedWhole
    let t3 = entry.kind == .t3Box
    let here = needsYou.answersInCard(entry)
    let below = NeedsYouBelow(app: app, entry: entry, host: host, need: split || t3 ? entry.need : nil, quiet: t3, here: here)
    // A T3 Code thread's card has one button, Open T3: no Go to it.
    let arrow = here && !t3 ? TwinNeedsYouGoToArrow(app: app, id: "needsYou.goTo.\(entry.id)") { [weak needsYou] in needsYou?.goTo(entry) } : nil
    let card = TwinCornerCard(app: app, id: entry.id, icon: .symbol("hand.raised.fill"), title: entry.title,
                              body: t3 ? entry.task ?? "" : split ? "\(entry.task ?? ""):" : entry.line, bodyLines: split ? 1 : here ? 3 : 2,
                              closeID: "needsYou.dismiss.\(entry.id)", below: below, accessory: arrow) { [weak needsYou] in
      guard let needsYou, !AgentInput.refuse(NeedsYou.onlyYouAnswer) else { return }
      if let modal = needsYou.heldModal(entry) {
        // An answer: not in the guard after the card came up.
        guard needsYou.answerable(entry, in: host) else { return }
        needsYou.answeredInCard(modal)
        ModalPresenter.answerDefault(modal)
      } else {
        needsYou.closeCard(entry.id)
        needsYou.keysBack(from: host, now: true)
      }
    }
    card.restyleParts.append { [weak below] colors in below?.restyle(colors) }
    card.setAccessibilityIdentifier("needsYou.card.\(entry.id)")
    E2EViewFramesTwin.tag(card, "needsYou.card.\(entry.id)")
    return card
  }

  /// A page question moved to the window's top right (`CornerPageCard`): the site's favicon (the Dew mark when it has
  /// none; an agent's box the accent ✋), its own question as the title (named whole), its line, then its answers in a K3
  /// row. ✕ is the question's safe answer. Its controls answer clicks only, the person's alone, and not in the
  /// double-click interval after it came up or moved.
  static func page(app: AppState, modal: ModalPresenter.Modal, presenter: ModalPresenter, host: NeedsYou.Host, namesPage: Bool) -> TwinCornerCard {
    let needsYou = app.services.needsYou
    let guardID = pageGuardID(modal)
    weak let presenter = presenter
    let answers: () -> Bool = { [weak needsYou] in
      guard let needsYou, let presenter else { return false }
      return !needsYou.inGuard(guardID) && presenter.corner.contains { $0.id == modal.id }
    }
    // The question is still this presenter's: it settles once, here.
    let settle: () -> Bool = { [weak needsYou] in
      guard let presenter, presenter.owns(modal.id) else { return false }
      presenter.remove(id: modal.id)
      needsYou?.keysBack(from: host)
      return true
    }
    let page = presenter?.asker(of: modal).flatMap(app.library.tab(withID:))
    let text = TwinCornerPageCopy.text(modal, app: app, page: page, namesPage: namesPage)
    let below: any TwinCornerPart
    if modal.isAgentQuestion {
      below = TwinCornerStack([TwinCornerAgentBox(app: app, modal: modal, answers: answers, settle: settle)], spacing: 8, top: 3)
    } else {
      below = TwinCornerStack([TwinCornerAnswers.make(app: app, modal: modal, idPrefix: "promptModal",
                                                      listsKinds: TwinCornerPageCopy.listsKinds(modal) || text?.hasSuffix(":") ?? true,
                                                      answers: answers, settle: settle)], spacing: 8, top: 3)
    }
    let icon: TwinCornerCard.Icon
    if modal.isAgentQuestion {
      icon = .symbol("hand.raised.fill")
    } else if let image = NeedsYouCornerLook.favicon(of: page) {
      icon = .favicon(image)
    } else {
      icon = .dewMark
    }
    let card = TwinCornerCard(app: app, id: guardID, icon: icon, title: TwinCornerPageCopy.title(modal, app: app),
                              titleLines: modal.isAgentQuestion ? 1 : 0, titleID: "corner.title.\(modal.id)", body: text,
                              closeID: "corner.dismiss.\(modal.id)", below: below) {
      guard !AgentInput.refuse(NeedsYou.onlyYouAnswer), answers(), settle() else { return }
      ModalPresenter.answerDefault(modal)
    }
    card.setAccessibilityIdentifier(TwinCornerPageCopy.accessibilityID(modal))
    E2EViewFramesTwin.tag(card, "corner.card.\(modal.id)")
    return card
  }

  /// A page card's place in the column, for the guard (`NeedsYou.placed`), apart from the needs-you cards' ids.
  static func pageGuardID(_ modal: ModalPresenter.Modal) -> String { "page.\(modal.id)" }
}

/// `CornerPageCard`'s words: its title, its line, which kinds list their rows, and its accessibility id.
@MainActor
enum TwinCornerPageCopy {
  static func agentAsk(_ modal: ModalPresenter.Modal) -> AgentAsk? {
    switch modal {
    case .agentPermission(let question): return question
    case .agentFiles(let question): return question
    case .agentSwitch(let question): return question
    default: return nil
    }
  }

  /// An agent's box: "<Agent> needs you"; a page's question: the centred card's own title.
  static func title(_ modal: ModalPresenter.Modal, app: AppState) -> String {
    if let ask = agentAsk(modal) { return "\(AppExtras.needsYouAgents?.agentName(ask) ?? "An agent") needs you" }
    switch modal {
    case .permission(let request, _): return PromptCopy.host(request.origin)
    case .mediaCapture(let request, _, _): return PromptCopy.host(request.origin)
    case .externalProtocol(let request): return "Open \(appName(request))?"
    // The site, as every permission card's title; "Wants to connect to:" is its line.
    case .deviceChooser(let request): return deviceAsk(request.state).site
    case .fileAccess(let question): return TwinFileAccessModal.title(question)
    default: return ""
    }
  }

  /// An agent's box: what it wants, as a needs-you card's line, under its task where it has one; a page's question: its
  /// line, which page asks named first in split view ("On White").
  static func text(_ modal: ModalPresenter.Modal, app: AppState, page: BrowserTab?, namesPage: Bool) -> String? {
    if let ask = agentAsk(modal) {
      var task: String?
      if let thread = ask.threadID, let chat: AgentThread = app.library.agentThread(thread) { task = chat.title }
      let need = AppExtras.needsYouAgents?.cardNeed(ask) ?? AgentPermissions.historyTitle(ask)
      return NeedsYou.Entry(id: modal.id, kind: .agentAsk, created: Date(), agent: "", task: task, need: need).line
    }
    guard namesPage, let page else { return text(modal) }
    let on = "On \(page.titleForTabRow)"
    return text(modal).map { "\(on): \($0)" } ?? on
  }

  static func text(_ modal: ModalPresenter.Modal) -> String? {
    switch modal {
    case .permission, .mediaCapture: return nil
    case .externalProtocol(let request): return "Do you want to allow this page to open “\(appName(request))”?"
    case .deviceChooser(let request): return deviceAsk(request.state).line
    // The files it opened before are listed whole under it, not cut at the body's end.
    case .fileAccess(let question) where question.kind == .restore: return "You allowed it before:"
    case .fileAccess(let question): return TwinFileAccessModal.text(question)
    default: return nil
    }
  }

  /// A site's permission and the camera show the rows of what they ask: they're its words.
  static func listsKinds(_ modal: ModalPresenter.Modal) -> Bool {
    switch modal {
    case .permission, .mediaCapture: return true
    default: return false
    }
  }

  /// The centred card's own id, so what VoiceOver and the AX checks find stays the same.
  static func accessibilityID(_ modal: ModalPresenter.Modal) -> String {
    switch modal {
    case .permission: return "modal.permission"
    case .mediaCapture: return "modal.mediaCapture"
    case .externalProtocol: return "modal.externalProtocol"
    case .deviceChooser: return "modal.deviceChooser"
    case .fileAccess: return "modal.fileAccess"
    case .agentPermission: return "modal.agentPermission"
    case .agentSwitch: return "modal.agentSwitch"
    case .agentFiles: return "modal.agentFiles"
    default: return "corner.card"
    }
  }

  /// Chromium's chooser title ("shop.example.com wants to connect") as a permission card's: the site, and its line.
  static func deviceAsk(_ state: DeviceChooserState) -> (site: String, line: String?) {
    let whole = TwinDeviceChooserModal.title(state)
    guard let range = whole.range(of: " wants to ") else { return (whole, nil) }
    let what = String(whole[range.upperBound...])
    return (String(whole[..<range.lowerBound]), what == "connect" ? "Wants to connect to:" : "Wants to \(what):")
  }

  static func appName(_ request: any ExternalProtocolRequest) -> String {
    PromptCopy.appName(at: NSWorkspace.shared.urlForApplication(toOpen: request.url)) ?? "another app"
  }
}

// MARK: - A needs-you card's answers

/// What a needs-you card shows under its body (`NeedsYouCardBelow`): a quick ask's (design rule A10) context to read before deciding
/// (an exact call whole in a carved well) and its answers, and why one didn't go (13 pt, the failure colour, design rule K27), 8
/// apart, 3 pt down; a big ask's one trailing filled Go to it (design rule A8).
@MainActor
final class NeedsYouBelow: NSView, TwinCornerPart {
  private let stack: TwinCornerStack
  private let problem: TwinCornerText
  private var observation: TwinObservation?

  /// `quiet`: the need in the card's quiet ink (a T3 Code thread's "Waiting for you in T3 Code"), not its body's.
  init(app: AppState, entry: NeedsYou.Entry, host: NeedsYou.Host, need: String? = nil, quiet: Bool = false, here: Bool = true) {
    let needsYou = app.services.needsYou
    problem = TwinCornerText("", font: .systemFont(ofSize: 13), color: .alert)
    problem.setAccessibilityIdentifier("needsYou.problem.\(entry.id)")
    E2EViewFramesTwin.tag(problem, "needsYou.problem.\(entry.id)")
    var parts: [any TwinCornerPart] = []
    if let need {
      // The body's own 12 pt words, 2 pt under the task's line, never cut.
      let ink = NeedsYouCornerLook.ink(TwinPaletteColors(app.palette))
      let words = TwinCornerText(TwinCornerCard.bodyWords(need, ink: quiet ? ink.quietLabel : ink.body))
      E2EViewFramesTwin.tag(words, "needsYou.need.\(entry.id)")
      parts.append(words)
    }
    if here {
      if let content = Self.content(app: app, entry: entry, host: host) { parts.append(content) }
      parts.append(problem)
    } else {
      // Design rule A8: its one main button, trailing, filled, at least 128 (design rule K3).
      parts.append(TwinCornerButtonRow(app: app, buttons: [
        TwinPromptCard.Button(title: "Go to it", role: .mainAction, testID: "needsYou.goTo.\(entry.id)", shortcutEnabled: false) { [weak needsYou] in
          guard let needsYou, !AgentInput.refuse(NeedsYou.onlyYouAnswer) else { return }
          needsYou.goTo(entry)
        },
      ]))
    }
    stack = TwinCornerStack(parts, spacing: 8, top: need == nil ? 3 : -3)
    super.init(frame: .zero)
    addSubview(stack)
    // Why an answer didn't go: the card's own (`problems`), or its outside prompt's lasting row (A11).
    let id = entry.id
    let promptProblem = AppExtras.needsYouAgents?.promptProblem(entry, needsYou: needsYou)
    let words: @MainActor @Sendable () -> String? = { [weak needsYou] in needsYou?.problems[id] ?? promptProblem?() }
    showProblem(here ? words() : nil)
    observation = TwinObservation(value: words, changed: { [weak self] _ in
      guard let self, here else { return }
      self.showProblem(words())
      self.cornerCardResized()
    })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private func showProblem(_ words: String?) {
    problem.isHidden = words == nil
    problem.label.attributedStringValue = NSAttributedString(string: words ?? "", attributes: [.font: NSFont.systemFont(ofSize: 13),
                                                                                                .foregroundColor: NSColor.alert])
    problem.needsLayout = true
  }

  func restyle(_ colors: TwinPaletteColors) {}

  func height(width: CGFloat) -> CGFloat { stack.height(width: width) }

  override func layout() {
    super.layout()
    stack.frame = bounds
  }

  /// The card's own answers by where its ask lives (design rule A3): a held page question's, an outside agent's Dew ask's, Dew Agent's
  /// question's, `dew ask-human`'s, an outside agent's own prompt's.
  private static func content(app: AppState, entry: NeedsYou.Entry, host: NeedsYou.Host) -> (any TwinCornerPart)? {
    let needsYou = app.services.needsYou
    let answers: () -> Bool = { [weak needsYou] in needsYou?.answerable(entry, in: host) ?? false }
    if let modal = needsYou.heldModal(entry) {
      // Its line already says what the site wants: no row saying it again.
      return TwinCornerAnswers.make(app: app, modal: modal, idPrefix: "needsYou", listsKinds: false, answers: answers) { [weak needsYou] in
        needsYou?.answeredInCard(modal) ?? false
      }
    }
    if let ask = needsYou.agentAsk(entry), let modal = ModalPresenter.Modal.agent(ask) {
      return TwinCornerAgentBox(app: app, modal: modal, answers: answers, settle: { true })
    }
    if let question = needsYou.pageAsk(entry), !question.isNotice, !question.allowsReply {
      return TwinCornerPageAskAnswers(app: app, entry: entry, host: host)
    }
    return nil
  }
}

extension NeedsYou {
  /// A source's button for a card (design rule A3): the same title, role, list and call, behind the card's checks (the person's
  /// alone, out of the guard, the same ask still this card's), no key, and its own id (`needsYou.<source's id>.<entry>`).
  func cardButton(_ button: TwinPromptCard.Button, entry: Entry, host: Host) -> TwinPromptCard.Button {
    var copy = button
    copy.shortcutEnabled = false
    copy.testID = "needsYou.\(button.testID ?? "button.\(button.title)").\(entry.id)"
    copy.action = { [weak self] in
      guard let self, self.mayAnswer(entry, in: host) else { return }
      button.action()
      self.keysBack(from: host, now: true)
      self.refreshSoon()
    }
    copy.more = button.more.map { cardItem($0, entry: entry, host: host) }
    return copy
  }

  private func cardItem(_ item: DewMenuItem, entry: Entry, host: Host) -> DewMenuItem {
    var copy = item
    switch item.kind {
    case .action(let perform):
      copy.kind = .action { [weak self] in
        guard let self, self.mayAnswer(entry, in: host) else { return }
        perform()
        self.refreshSoon()
      }
    case .submenu(let items): copy.kind = .submenu(items.map { cardItem($0, entry: entry, host: host) })
    case .section(let items): copy.kind = .section(items.map { cardItem($0, entry: entry, host: host) })
    case .divider: break
    }
    return copy
  }
}

/// A choice in a corner card's ⌄ list (`AgentDialogDropdown.item`): an unticked one carries a blank 16 pt image, so every
/// title starts after the tick's column.
@MainActor
enum TwinCornerMenu {
  static func item(_ title: String, checked: Bool, action: @escaping @MainActor () -> Void) -> DewMenuItem {
    DewMenuItem.button(title, image: checked ? nil : NSImage(size: NSSize(width: 16, height: 16)), checked: checked, action: action)
  }
}

/// `dew ask-human` asked without `--reply` on a page off screen (`NeedsYouPageAskAnswers`), answered as its banner does:
/// Skip (its "Can't") and Done; one it can't take keeps the card up with why.
@MainActor
final class TwinCornerPageAskAnswers: NSView, TwinCornerPart {
  private let stack: TwinCornerStack

  init(app: AppState, entry: NeedsYou.Entry, host: NeedsYou.Host) {
    let needsYou = app.services.needsYou
    let answer: (Bool) -> Void = { [weak needsYou] done in
      guard let needsYou else { return }
      needsYou.answerPageAsk(entry, done: done, in: host)
      if needsYou.problems[entry.id] == nil { needsYou.keysBack(from: host, now: true) }
    }
    stack = TwinCornerStack([TwinCornerButtonRow(app: app, buttons: [
      TwinPromptCard.Button(title: "Done", role: .mainAction, testID: "needsYou.agent.question.done.\(entry.id)", shortcutEnabled: false) { answer(true) },
      TwinPromptCard.Button(title: "Skip", role: .cancelAction, testID: "needsYou.agent.question.cant.\(entry.id)", shortcutEnabled: false) { answer(false) },
    ])], spacing: 8)
    super.init(frame: .zero)
    addSubview(stack)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  func height(width: CGFloat) -> CGFloat { stack.height(width: width) }

  override func layout() {
    super.layout()
    stack.frame = bounds
  }
}

// MARK: - A page question's answers

/// A page question's answers in a corner card (`CornerAnswers`: a moved page card's, or a held one's in its needs-you
/// card): what it asks (the page card's rows, a device list, the files) and its buttons in one row (design rule K3), the lasting
/// answers in their button's ⌄. `settle` takes the question from its owner first and says
/// whether it was still open there; only then is it answered (once). Every control is the person's alone.
@MainActor
enum TwinCornerAnswers {
  static func make(app: AppState, modal: ModalPresenter.Modal, idPrefix: String, listsKinds: Bool, answers: @escaping () -> Bool,
                   settle: @escaping () -> Bool) -> any TwinCornerPart {
    let only = NeedsYou.onlyYouAnswer
    /// Clicks only, the person's alone, not in the guard after the card came up, and once: its owner gives it up first.
    func button(_ title: String, role: ActionButtonRole, enabled: @escaping () -> Bool = { true }, _ action: @escaping () -> Void) -> TwinPromptCard.Button {
      TwinPromptCard.Button(title: title, role: role, testID: "\(idPrefix).button.\(title)", shortcutEnabled: false) {
        guard enabled(), !AgentInput.refuse(only), answers(), settle() else { return }
        action()
      }
    }
    func row(_ buttons: [TwinPromptCard.Button]) -> TwinCornerButtonRow { TwinCornerButtonRow(app: app, buttons: buttons, sharesRow: true) }
    /// A split button (design rule A9): its answer, and the source's other answers in its ⌄ list (nil: a divider), each behind the
    /// card's checks (`button`), its list's rows whole (A12).
    func split(_ title: String, role: ActionButtonRole, _ action: @escaping () -> Void, rows: [(String, Bool, () -> Void)?],
               label: String = "More ways to allow") -> TwinPromptCard.Button {
      var main = button(title, role: role, action)
      main.more = rows.map { row in
        guard let row else { return DewMenuItem.divider }
        let (title, checked, perform) = row
        let guarded = button(title, role: role, perform).action
        return TwinCornerMenu.item(title, checked: checked) { guarded() }
      }
      main.moreLabel = label
      main.morePersonOnly = only
      main.moreWholeRows = true
      return main
    }
    let bodyInk = NeedsYouCornerLook.ink(TwinPaletteColors(app.palette)).body
    /// The rows of what it asks and the macOS note, only when there's one of them. No Remember row: a lasting
    /// answer is in its button's ⌄ (design rules A9, K5).
    func rows(_ list: [PromptCopy.Row], note: String? = nil) -> TwinPermissionRows? {
      guard !list.isEmpty || note != nil else { return nil }
      let view = TwinPermissionRows(rows: list, remember: false, note: note, bodyInk: bodyInk)
      view.rememberPersonOnly = only
      return view
    }
    func part(_ rows: TwinPermissionRows) -> TwinCornerBox { TwinCornerBox(rows) { [weak rows] width in rows?.height(width: width) ?? 0 } }
    var parts: [any TwinCornerPart] = []
    switch modal {
    case .permission(let request, _):
      if let list = rows(listsKinds ? PromptCopy.rows(for: request.kinds) : []) { parts.append(part(list)) }
      if request.canAllowOnce {
        // Design rule A10: Don't allow asks again next visit, Never allow (its ⌄) is the lasting block (R7-1); Allow once, with Always
        // allow in its ⌄.
        parts.append(row([split("Don't allow", role: .cancelAction, { request.respond(.deny, remember: false) },
                                rows: [("Never allow", false, { request.respond(.deny, remember: true) })], label: "More ways to refuse"),
                          split("Allow once", role: .mainAction, { request.respond(.allow, remember: false) },
                                rows: [("Allow once", true, { request.respond(.allow, remember: false) }), nil,
                                       ("Always allow", false, { request.respond(.allow, remember: true) })])]))
      } else {
        // PromptCopy's labels and lengths: Not now (asked again), Always allow; no ⌄.
        let copy = PromptCopy.permissionAnswers(canAllowOnce: false)
        parts.append(row([button(copy.refuseTitle, role: .cancelAction) { request.respond(copy.refusal, remember: copy.remember(allow: false, toggle: false)) },
                          button(copy.allowTitle, role: .mainAction) { request.respond(.allow, remember: copy.remember(allow: true, toggle: false)) }]))
      }
    case .mediaCapture(let request, _, let isPrivate):
      let screen = PromptCopy.isScreenShare(request.kinds)
      // The centred camera card's System Settings note (D).
      if let list = rows(listsKinds ? PromptCopy.rows(for: request.kinds) : [], note: TwinMediaNote.note(for: request, screenShare: screen)) {
        parts.append(part(list))
      }
      if screen {
        // Plain Don't allow and Allow, neither kept; no ⌄ until the engine can keep what to share.
        parts.append(row([button("Don't allow", role: .cancelAction) { request.respond(allowed: [], remember: false) },
                          button("Allow", role: .mainAction) { request.respond(allowed: request.kinds, remember: false) }]))
      } else if request.canAllowOnce {
        parts.append(row([split("Don't allow", role: .cancelAction, { request.respond(allowed: [], remember: false) },
                                rows: [("Never allow", false, { request.respond(allowed: [], remember: true) })], label: "More ways to refuse"),
                          split("Allow once", role: .mainAction, { request.respond(allowed: request.kinds, remember: false) },
                                rows: [("Allow once", true, { request.respond(allowed: request.kinds, remember: false) }), nil,
                                       ("Always allow", false, { request.respond(allowed: request.kinds, remember: true) })])]))
      } else {
        let copy = PromptCopy.mediaAnswers(screenShare: false, canAllowOnce: false, isPrivate: isPrivate)
        parts.append(row([button(copy.refuseTitle, role: .cancelAction) { request.respond(allowed: [], remember: copy.remember(allow: false, toggle: false)) },
                          button(copy.allowTitle, role: .mainAction) { request.respond(allowed: request.kinds, remember: copy.remember(allow: true, toggle: false)) }]))
      }
    case .externalProtocol(let request):
      let name = TwinCornerPageCopy.appName(request)
      // Design rule A10: Cancel and Open asked again next time; Always open <App> (its ⌄) kept. The checkbox goes.
      parts.append(row([button("Cancel", role: .cancelAction) { request.respond(open: false, remember: false) },
                        split("Open \(name)", role: .mainAction, { request.respond(open: true, remember: false) },
                              rows: [("Open \(name)", true, { request.respond(open: true, remember: false) }), nil,
                                     ("Always open \(name)", false, { request.respond(open: true, remember: true) })])]))
    case .fileAccess(let question):
      if question.kind == .restore {
        parts.append(TwinCornerWell(app: app, text: question.files.map(\.name).joined(separator: "\n"), id: "\(idPrefix).fileAccess.files"))
      } else if question.kind == .access, let name = question.files.first?.name {
        parts.append(TwinCornerText(name, font: .systemFont(ofSize: 12), color: .secondaryLabelColor, lines: 1, middle: true))
      }
      let made = TwinFileAccessModal.buttons(question) { [weak question] answer in question?.respond(answer) }.map { source -> TwinPromptCard.Button in
        let respond = source.action
        return button(source.title, role: source.role, respond)
      }
      // Three don't sit in one row at 128 each (design rule K3): a restore's this time is the main answer, every visit the rarer
      // one in its list, as an agent's Allow carries its lengths.
      if question.kind == .restore, let every = made.first(where: { $0.role == .mainAction }),
         var main = made.first(where: { $0.role == .secondaryAction }), let deny = made.first(where: { $0.role == .cancelAction }) {
        main.role = .mainAction
        let everyVisit = every.action
        main.more = [DewMenuItem.button(every.title) { everyVisit() }]
        main.moreLabel = "More ways to allow"
        main.morePersonOnly = only
        parts.append(row([deny, main]))
      } else {
        parts.append(row(made))
      }
    case .deviceChooser(let request):
      parts.append(TwinCornerDevices(app: app, request: request, button: button))
    default:
      break
    }
    let stack = TwinCornerStack(parts, spacing: 10, top: listsKinds ? 0 : 2)
    return stack
  }
}

/// The chooser's list as it is now in a corner card (`CornerAnswers.deviceChooser`): it follows the engine's, its rows
/// clicked (the person's picks alone), never the arrow keys. With no list: its message (a small spinner before it
/// while scanning); else the rows (2 apart, up to 150 pt, then scrolling; their circles on the text edge the title and
/// buttons share, their highlight 6 pt past it) and, while scanning, a spinner and its label; "Look again" when it can
/// look again; then Cancel and Connect (Connect once a device is picked, or always for a prompt).
@MainActor
final class TwinCornerDevices: NSView, TwinCornerPart {
  private let app: AppState
  private let request: any DeviceChooserRequest
  private let makeButton: (String, ActionButtonRole, @escaping () -> Bool, @escaping () -> Void) -> TwinPromptCard.Button
  private var state: DeviceChooserState
  private var selected: Set<Int> = []
  private let scroll = NSScrollView()
  private let list = TwinCornerWell.Flipped()
  private var rows: [TwinDeviceChooserModal.DeviceContent.Row] = []
  private let spinner = NSProgressIndicator()
  private let message = TwinCornerText("", font: .systemFont(ofSize: 12), color: .secondaryLabelColor)
  private let scanning = TwinLabel(labelWithString: "")
  private let again = NSButton(title: "Look again", target: nil, action: nil)
  private var buttons: TwinCornerButtonRow?

  static let listMax: CGFloat = 150

  init(app: AppState, request: any DeviceChooserRequest,
       button: @escaping (String, ActionButtonRole, @escaping () -> Bool, @escaping () -> Void) -> TwinPromptCard.Button) {
    self.app = app
    self.request = request
    makeButton = button
    state = request.state
    super.init(frame: .zero)
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.verticalScrollElasticity = .none
    scroll.documentView = list
    addSubview(scroll)
    spinner.style = .spinning
    spinner.controlSize = .small
    spinner.isIndeterminate = true
    addSubview(spinner)
    addSubview(message)
    scanning.font = .systemFont(ofSize: 12)
    scanning.textColor = .secondaryLabelColor
    addSubview(scanning)
    again.isBordered = false
    again.font = .systemFont(ofSize: 13)
    again.contentTintColor = .linkColor
    TwinAccessibility.setIdentifier("modal.deviceChooser.rescan", on: again)
    TwinG3Action.attach(again) { [weak request] in
      guard !AgentInput.refuse(NeedsYou.onlyYouAnswer) else { return }
      request?.rescan()
    }
    TwinPointer.button(again) { [weak self] in self?.again.isEnabled ?? false }
    addSubview(again)
    request.onChange = { [weak self] in self?.refresh() }
    show()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private func refresh() {
    let previous = state.options
    state = request.state
    selected = TwinDeviceChooserModal.keep(selected, from: previous, in: state)
    show()
    cornerCardResized()
  }

  private func toggle(_ index: Int) {
    guard !state.isPrompt, !AgentInput.refuse(AgentPresence.onlyYouAnswer) else { return }
    if state.allowsMultiple {
      if selected.contains(index) { selected.remove(index) } else { selected.insert(index) }
    } else {
      selected = [index]
    }
    show()
  }

  private var text: String? { TwinDeviceChooserModal.message(state) }

  private func show() {
    let words = text
    message.isHidden = words == nil
    message.label.stringValue = words ?? ""
    message.label.font = .systemFont(ofSize: 12)
    message.label.textColor = .secondaryLabelColor
    while rows.count < state.options.count {
      let index = rows.count
      let row = TwinDeviceChooserModal.DeviceContent.Row(app: app, index: index)
      row.tap = { [weak self] in self?.toggle(index) }
      list.addSubview(row)
      rows.append(row)
    }
    while rows.count > state.options.count { rows.removeLast().removeFromSuperview() }
    for (index, option) in state.options.enumerated() { rows[index].show(option, selected: selected.contains(index), prompt: state.isPrompt) }
    scroll.isHidden = words != nil
    let spins = (words != nil && state.isScanning && TwinDeviceChooserModal.note(state) == nil) || (words == nil && state.isScanning)
    spinner.isHidden = !spins
    if spins { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    scanning.stringValue = state.scanningLabel
    scanning.isHidden = !(words == nil && state.isScanning)
    again.isHidden = !(state.canRescan && !state.isScanning)
    buttons?.removeFromSuperview()
    let request = self.request
    let picked = selected
    let isPrompt = state.isPrompt
    let canConnect = { [weak self] in (self?.state.isPrompt ?? false) || !(self?.selected.isEmpty ?? true) }
    var specs = [makeButton(state.cancelLabel, .cancelAction, { true }) { request.cancel() }]
    if state.isPrompt || !state.options.isEmpty {
      specs.append(makeButton(state.okLabel, .mainAction, canConnect) { request.select(isPrompt ? [] : picked.sorted()) })
    }
    let row = TwinCornerButtonRow(app: app, buttons: specs, sharesRow: true)
    addSubview(row)
    buttons = row
    needsLayout = true
  }

  private var rowsHeight: CGFloat { rows.isEmpty ? 0 : CGFloat(rows.count) * (TwinDeviceChooserModal.DeviceContent.Row.height + 2) - 2 }

  private func place(width: CGFloat, apply: Bool) -> CGFloat {
    var y: CGFloat = 0
    var any = false
    func gap() { if any { y += 10 }; any = true }
    if let words = text {
      _ = words
      gap()
      let lead: CGFloat = spinner.isHidden ? 0 : 16 + 6
      let h = message.height(width: width - lead)
      if apply {
        if !spinner.isHidden { spinner.frame = CGRect(x: 0, y: y + max(0, (h - 16) / 2), width: 16, height: 16) }
        message.frame = CGRect(x: lead, y: y, width: width - lead, height: h)
      }
      y += max(h, spinner.isHidden ? 0 : 16)
    } else {
      gap()
      // 2 pt down, as today's list sits under the card's line (measured against today's capture, look-device).
      y += 2
      let lh = min(rowsHeight, Self.listMax)
      if apply {
        scroll.frame = CGRect(x: -6, y: y, width: width + 12, height: lh)
        var ry: CGFloat = 0
        for row in rows {
          row.frame = CGRect(x: 0, y: ry, width: width + 12, height: TwinDeviceChooserModal.DeviceContent.Row.height)
          ry += TwinDeviceChooserModal.DeviceContent.Row.height + 2
        }
        list.frame = CGRect(x: 0, y: 0, width: width + 12, height: max(lh, ry - 2))
      }
      y += lh
      if state.isScanning {
        y += 8
        if apply {
          spinner.frame = CGRect(x: 0, y: y, width: 16, height: 16)
          let s = scanning.intrinsicContentSize
          scanning.frame = CGRect(x: 16 + 6 - 2, y: y + (16 - s.height) / 2, width: min(s.width, width - 22), height: s.height)
        }
        y += 16
      }
    }
    if !again.isHidden {
      y += 8
      let s = again.intrinsicContentSize
      if apply { again.frame = CGRect(x: 0, y: y, width: s.width, height: s.height) }
      y += ceil(s.height)
    }
    if let buttons {
      let bh = buttons.height(width: width)
      if bh > 0 {
        gap()
        if apply { buttons.frame = CGRect(x: 0, y: y, width: width, height: bh) }
        y += bh
      }
    }
    return y
  }

  func height(width: CGFloat) -> CGFloat { place(width: width, apply: false) }

  override func layout() {
    super.layout()
    _ = place(width: bounds.width, apply: true)
  }
}

// MARK: - An agent's box

/// An agent's box in a corner card (`AgentDialogCard` drawn bare inside a corner card; the corner cards' climb): no icon tile or title of its own (the card's title says who asks), what an answer lets it do in the card's 12 pt
/// (the primary at 85 %, 1 pt between lines, **bold** for the broad parts), a notice first (12 pt medium), a list in its
/// well, the footnote (12 pt grey, 12 down); then 10 pt down at the trailing end, the way out and the main answer at one
/// width filling the row, never under the wider one's words or 128, 8 apart, as tall (design rule K3, `NeedsYouPlacement.pairWidths`). Where an answer applies (this site or every site) ends the main answer's list. Clicks
/// only, once its owner gives it up (`settle`), the person's alone.
@MainActor
final class TwinCornerAgentBox: NSView, TwinCornerPart {
  private let app: AppState
  private let modal: ModalPresenter.Modal
  private let answers: () -> Bool
  private let settle: () -> Bool
  private var everySite = false
  private var parts: [NSView] = []
  private var decline: TwinAgentDialogDecline?
  private var main: (any TwinPromptCardButtonView)?
  private var tips: [TwinToolTip] = []
  /// Gaps above each shown part, in order.
  private var gaps: [CGFloat] = []

  init(app: AppState, modal: ModalPresenter.Modal, answers: @escaping () -> Bool, settle: @escaping () -> Bool) {
    self.app = app
    self.modal = modal
    self.answers = answers
    self.settle = settle
    super.init(frame: .zero)
    // The box's own anchor, as today's bare box and the centred dialog keep it.
    if case .agentPermission = modal { E2EViewFramesTwin.tag(self, "agentPermission.card") }
    build()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private var permissions: AgentPermissions? { (NSApp.delegate as? AppDelegate)?.agentPermissions }

  /// The person's, out of the guard, once.
  private func go(_ body: () -> Void) {
    guard !AgentInput.refuse(AgentPermissionModalView.onlyYou), answers(), settle() else { return }
    body()
  }

  private func build() {
    for view in parts { view.removeFromSuperview() }
    decline?.removeFromSuperview()
    main?.removeFromSuperview()
    parts = []
    gaps = []
    tips = []
    var notice: String?, text: String?, list: AgentDialogList?, footnote: String?
    var buttons: [TwinPromptCard.Button] = []
    switch modal {
    case .agentPermission(let question):
      let only = AgentPermissionModalView.onlyYou
      let asksScope = question.allowsLastingAnswers && question.allowsEverySite
      let wide = everySite && question.allowsEverySite
      let lengths = AgentPermissionModalView.lengths(question, everySite: wide)
      let mainLength = AgentPermissionModalView.mainLength(lengths)
      let dewAgent = AgentPermissions.isDewAgent(question.agent)
      let answer: (AgentAnswer, Bool) -> Void = { [weak self] answer, every in self?.go { self?.permissions?.answer(question, answer, everySite: every) } }
      let row = { (length: AgentPermissionModalView.Length) in
        TwinAgentDialogDropdown.item(AgentPermissionModalView.allowTitle(length, everySite: wide, dewAgent: dewAgent, inList: true),
                                     checked: length == mainLength) { answer(AgentPermissionModalView.answer(length), wide) }
      }
      let lengthRows = lengths.count < 2 ? [] : [row(mainLength)] + lengths.filter { $0 != mainLength && $0 != .always }.map(row)
        + (lengths.contains(.always) ? [DewMenuItem.divider, row(.always)] : [])
      let scope = [
        TwinAgentDialogDropdown.item("This site", checked: !wide) { [weak self] in
          guard let self, !AgentInput.refuse(only) else { return }
          self.everySite = false
          self.build()
          self.cornerCardResized()
        },
        TwinAgentDialogDropdown.item("Every site", checked: wide) { [weak self] in
          guard let self, !AgentInput.refuse(only) else { return }
          self.everySite = true
          self.build()
          self.cornerCardResized()
        },
      ]
      // Where it applies ends the list ("Where": this site or every site), ticked as its button was.
      let more = asksScope ? lengthRows + (lengthRows.isEmpty ? [] : [.divider]) + [DewMenuItem.section("Where", scope)] : lengthRows
      let hint = dewAgent && mainLength == .session ? AgentPermissionModalView.sessionHint : nil
      buttons = [
        TwinPromptCard.Button(title: AgentPermissionModalView.allowTitle(mainLength, everySite: wide, dewAgent: dewAgent), role: .mainAction,
                              shortcutEnabled: false, more: more, moreLabel: "More ways to allow", morePersonOnly: more.isEmpty ? nil : only,
                              toolTip: hint, hint: hint) { answer(AgentPermissionModalView.answer(mainLength), wide) },
        TwinPromptCard.Button(title: "Don't allow", role: .cancelAction, shortcutEnabled: false) { answer(.deny, false) },
      ]
      notice = AgentPermissionModalView.signerText(question.agent)
      text = AgentPermissionModalView.allowsText(question, everySite: wide)
      footnote = AgentPermissionModalView.durationText(question)
    case .agentFiles(let question):
      buttons = [
        TwinPromptCard.Button(title: question.files.count == 1 ? "Send 1 file" : "Send \(question.files.count) files", role: .mainAction,
                              shortcutEnabled: false) { [weak self] in self?.go { self?.permissions?.answer(question, allow: true) } },
        TwinPromptCard.Button(title: "Don't allow", role: .cancelAction, shortcutEnabled: false) { [weak self] in
          self?.go { self?.permissions?.answer(question, allow: false) }
        },
      ]
      list = AgentFileModalView.listed(question)
    case .agentSwitch(let question):
      buttons = [
        TwinPromptCard.Button(title: "Turn on AI agents", role: .mainAction, shortcutEnabled: false) { [weak self] in
          self?.go { self?.permissions?.answer(question, allow: true) }
        },
        TwinPromptCard.Button(title: "Not now", role: .cancelAction, shortcutEnabled: false) { [weak self] in
          self?.go { self?.permissions?.answer(question, allow: false) }
        },
      ]
      text = AgentSwitchModalView.text
    default:
      break
    }
    if let notice {
      add(TwinCornerText(notice, font: .systemFont(ofSize: 12, weight: .medium), color: .labelColor), gap: 0, id: "agentDialog.notice")
    }
    if let text {
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineSpacing = 1
      let marked = NSMutableAttributedString(attributedString: TwinPromptCard.markdown(text, strong: .bold))
      let all = NSRange(location: 0, length: marked.length)
      marked.addAttribute(.paragraphStyle, value: paragraph, range: all)
      marked.addAttribute(.foregroundColor, value: NSColor.labelColor.opacity(0.85), range: all)
      marked.enumerateAttribute(.font, in: all) { value, range, _ in
        let bold = (value as? NSFont)?.fontDescriptor.symbolicTraits.contains(.bold) == true
        marked.addAttribute(.font, value: NSFont.systemFont(ofSize: 12, weight: bold ? .bold : .regular), range: range)
      }
      let words = TwinCornerText(marked)
      words.maxWidth = TwinAgentDialogCard.textWidth
      add(words, gap: notice == nil ? 0 : 6, id: "agentDialog.text")
    }
    if let list { add(TwinCornerAgentList(list: list), gap: text == nil ? 14 : 10, id: "agentDialog.list") }
    if let footnote {
      add(TwinCornerText(footnote, font: .systemFont(ofSize: 12), color: .secondaryLabelColor), gap: 12, id: "agentDialog.footnote")
    }
    if let way = buttons.first(where: { $0.role == .cancelAction }) {
      let view = TwinAgentDialogDecline(app: app, spec: way)
      addSubview(view)
      decline = view
    } else {
      decline = nil
    }
    if let spec = buttons.first(where: { $0.role == .mainAction }) {
      let view = TwinPromptCard.makeButton(app: app, spec: spec, splitPadding: NeedsYouPlacement.splitPadding)
      view.showsKeys = false
      addSubview(view)
      main = view
      if let text = spec.toolTip {
        let host = (view as? TwinPromptCard.SplitButton)?.answerView ?? view
        tips.append(TwinToolTip(on: host, app: app, text: { text }, side: .above))
      }
    } else {
      main = nil
    }
    needsLayout = true
  }

  private func add(_ part: NSView & TwinCornerPart, gap: CGFloat, id: String) {
    E2EViewFramesTwin.tag(part, id)
    addSubview(part)
    parts.append(part)
    gaps.append(gap)
  }

  private var rowHeight: CGFloat { max(main?.fittingSize.height ?? 0, 28) }

  private func place(width: CGFloat, apply: Bool) -> CGFloat {
    var y: CGFloat = 0
    for (part, gap) in zip(parts, gaps) {
      guard let part = part as? (any TwinCornerPart) else { continue }
      y += gap
      let h = part.height(width: width)
      if apply { part.frame = CGRect(x: 0, y: y, width: width, height: h) }
      y += h
    }
    guard main != nil || decline != nil else { return y }
    y += parts.isEmpty ? 0 : 10
    let bh = rowHeight
    if apply {
      // Design rule K3: one width filling the row, at least 128 each, 8 apart, its ⌄ inside the main answer (the look round's K3 break).
      let widths = NeedsYouPlacement.pairWidths(decline: decline.map { $0.fittingSize.width }, main: main.map { $0.idealWidth }, in: width)
      var right = width
      if let main {
        main.frame = CGRect(x: right - widths.main, y: y, width: widths.main, height: bh)
        right -= widths.main + NeedsYouPlacement.buttonSpacing
      }
      if let decline {
        decline.frame = CGRect(x: right - widths.decline, y: y, width: widths.decline, height: bh)
      }
    }
    return y + bh
  }

  func height(width: CGFloat) -> CGFloat { place(width: width, apply: false) }

  override func layout() {
    super.layout()
    _ = place(width: bounds.width, apply: true)
  }
}

/// `AgentDialogCard.list` in a corner card: its heading (12 pt grey, 2 pt more under it), its items (13 pt, one line each
/// cut in the middle) and how many more (12 pt grey), 3 apart, 10 x 8 pt in, on the primary at 5 % (r8).
@MainActor
final class TwinCornerAgentList: NSView, TwinCornerPart {
  private let well = TwinStillLayer()
  private var labels: [TwinLabel] = []
  private let hasHeading: Bool

  init(list: AgentDialogList) {
    hasHeading = list.heading != nil
    super.init(frame: .zero)
    wantsLayer = true
    well.cornerRadius = 8
    well.cornerCurve = .continuous
    well.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]
    layer?.addSublayer(well)
    func add(_ words: String, size: CGFloat, grey: Bool, middle: Bool) {
      let label = TwinLabel(labelWithString: words)
      label.font = .systemFont(ofSize: size)
      label.textColor = grey ? .secondaryLabelColor : .labelColor
      label.lineBreakMode = middle ? .byTruncatingMiddle : .byTruncatingTail
      label.maximumNumberOfLines = 1
      addSubview(label)
      labels.append(label)
    }
    if let heading = list.heading { add(heading, size: 12, grey: true, middle: false) }
    for item in list.items { add(item, size: 13, grey: false, middle: true) }
    if let more = list.more { add(more, size: 12, grey: true, middle: false) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func height(width: CGFloat) -> CGFloat {
    guard !labels.isEmpty else { return 0 }
    var h: CGFloat = 16 + (hasHeading ? 2 : 0)
    for (k, label) in labels.enumerated() {
      if k > 0 { h += 3 }
      h += ceil(label.intrinsicContentSize.height)
    }
    return h
  }

  override func layout() {
    super.layout()
    well.frame = bounds
    well.backgroundColor = NSColor.labelColor.opacity(0.05).cgColor(in: effectiveAppearance)
    var y: CGFloat = 8
    for (k, label) in labels.enumerated() {
      if k > 0 { y += 3 }
      let s = label.intrinsicContentSize
      label.frame = CGRect(x: 10 - 2, y: y, width: min(s.width, bounds.width - 20 + 4), height: s.height)
      y += ceil(s.height) + (k == 0 && hasHeading ? 2 : 0)
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }
}
