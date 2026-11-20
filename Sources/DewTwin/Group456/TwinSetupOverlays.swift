import AppKit
import CoreImage
import DewCore
import QuartzCore

// What a setup step puts beside the app preview (Onboarding/SetupPreviewOverlays.swift, in AppKit and Core Animation):
// the app in each look (Look's tiles, and the theme picker's) and the member card (Welcome). Lazy Search over the page
// and macOS's default-browser prompt are the app picture's own (`TwinSetupAppPreview`).

/// The app, small and real, in one look (SetupPreviewOverlays.swift's `SetupLookThumbnail`, in AppKit; Look's tiles, and
/// Settings › General › Theme's): the preview at about a quarter of its size (0.29 at 130 pt), its sidebar (what the
/// look changes) with its applets and title, the page's top and its search bar; no rows, so nothing is cut in half. A
/// 130 × 69 window (the height follows the width) with r6 continuous corners, on white 96.5 % (15 % dark) or the Custom
/// theme's own frame, the look's tint over it, a 1 pt edge (black 10 % / white 14 %) and a soft shadow (black 10 %, r3,
/// 1 down). System: split down the sidebar's middle (35 %), light on the left, dark on the right. The window is the app
/// picture's own (`TwinPreviewWindow`, drawn from its top left at the scale).
@MainActor
final class TwinSetupLookThumbnail: TwinSetupDecor {
  /// Magic's tint when there's no page colour to take (the setup, Settings): a violet.
  static let defaultMagicTint = NSColor(srgbRed: 0.36, green: 0.13, blue: 1.0, alpha: 1)

  private let app: AppState
  let look: ColorSchemeSetting
  var spec: SetupPreviewSpec { didSet { if spec != oldValue { needsLayout = true } } }
  /// Magic's tint (the page's colour).
  var magicTint: NSColor { didSet { needsLayout = true } }
  /// The picture's width (the setup's tiles: 130 pt); the height and the app's scale follow.
  let width: CGFloat
  private var windows: [TwinSetupThumbWindow] = []
  private let splitMask = TwinSetupLayers.quiet(TwinStillLayer())
  private var observation: TwinObservation?
  /// The Custom theme as `observation` last read it (the port rule: layout draws this, never the palette).
  private var customTheme: CustomTheme

  init(app: AppState, look: ColorSchemeSetting, spec: SetupPreviewSpec, magicTint: NSColor, width: CGFloat = 130) {
    self.app = app
    self.look = look
    self.spec = spec
    self.magicTint = magicTint
    self.width = width
    customTheme = app.palette.customTheme
    super.init(frame: .zero)
    for _ in 0..<(look == .system ? 2 : 1) {
      let window = TwinSetupThumbWindow(app: app, width: width)
      addSubview(window)
      windows.append(window)
    }
    splitMask.backgroundColor = NSColor.black.cgColor
    if look == .system { windows[1].layer?.mask = splitMask }
    if look == .custom {
      observation = TwinObservation(value: { [weak app] in app?.palette.customTheme }, changed: { [weak self, weak app] _ in
        guard let self, let app else { return }
        self.customTheme = app.palette.customTheme
        self.needsLayout = true
      })
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var intrinsicContentSize: NSSize { NSSize(width: width, height: width * 69 / 130) }

  override func layout() {
    super.layout()
    let dark = isDark
    for window in windows { window.frame = bounds }
    switch look {
    case .magic:
      windows[0].show(spec: spec, dark: dark, tint: magicTint.opacity(dark ? 0.3 : 0.26), fill: .plain)
    case .custom:
      // The Custom theme's own frame (its gradient and grain) round the little app, in its appearance.
      let theme = customTheme
      let themeDark = theme.appearance == .auto ? dark : theme.appearance == .dark
      windows[0].show(spec: spec, dark: themeDark, tint: nil, fill: .custom(theme))
    case .light:
      windows[0].show(spec: spec, dark: false, tint: nil, fill: .plain)
    case .dark:
      windows[0].show(spec: spec, dark: true, tint: nil, fill: .plain)
    case .system:
      windows[0].show(spec: spec, dark: false, tint: nil, fill: .plain)
      // Split down the sidebar's middle, so each half shows a real half sidebar.
      windows[1].show(spec: spec, dark: true, tint: nil, fill: .plain)
      splitMask.frame = CGRect(x: bounds.width * 0.35, y: 0, width: bounds.width * 0.65, height: bounds.height)
    }
  }
}

/// One little window of a look's thumbnail: its fill and the look's tint over it, the app's window (`TwinPreviewWindow`)
/// at its scale in its appearance, clipped to r6 (scaled), its edge and its shadow.
@MainActor
private final class TwinSetupThumbWindow: TwinSetupDecor {
  enum Fill { case plain, custom(CustomTheme) }

  private let app: AppState
  private let width: CGFloat
  private let glowShadow = TwinSetupLayers.quiet(TwinStillLayer())
  private let clip = TwinSetupDecor()
  private let base = TwinSetupLayers.quiet(TwinStillLayer())
  private let gradient = TwinSetupLayers.quiet(TwinStillGradientLayer())
  private let tintLayer = TwinSetupLayers.quiet(TwinStillLayer())
  /// The Custom theme's grain over its gradient (`CustomThemeSwatch`: `ThemeGrain().opacity(theme.grainOpacity)`, the tile at
  /// 2×, tiled).
  private let grainLayer = TwinSetupLayers.quiet(TwinStillLayer())
  /// The tile repeated over `size` at the screen's `scale`, one tile pixel to one screen pixel at 2× (today's
  /// `Image(decorative: tile, scale: 2)` tiled), nearest-neighbour so the specks stay crisp.
  private static func tiledGrain(size: CGSize, scale: CGFloat) -> CGImage? {
    guard let tile = TwinThemeGrain.tile, size.width > 0, size.height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: Int(ceil(size.width * scale)), height: Int(ceil(size.height * scale)),
                                  bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.interpolationQuality = .none
    let side = CGFloat(tile.width) / 2 * scale
    context.draw(tile, in: CGRect(x: 0, y: 0, width: side, height: side), byTiling: true)
    return context.makeImage()
  }

  private let edge = TwinSetupLayers.quiet(TwinStillShapeLayer())
  private var preview: TwinPreviewWindow?

  init(app: AppState, width: CGFloat) {
    self.app = app
    self.width = width
    super.init(frame: .zero)
    glowShadow.shadowColor = NSColor.black.cgColor
    glowShadow.shadowOpacity = 0.1
    glowShadow.shadowRadius = 3
    layer?.addSublayer(glowShadow)
    glowShadow.shadowOffset = TwinShadow.offset(down: 1, for: glowShadow)
    clip.layer?.masksToBounds = true
    clip.layer?.cornerCurve = .continuous
    clip.layer?.addSublayer(base)
    gradient.startPoint = CGPoint(x: 0, y: 0)
    gradient.endPoint = CGPoint(x: 1, y: 1)
    clip.layer?.addSublayer(gradient)
    clip.layer?.addSublayer(grainLayer)
    clip.layer?.addSublayer(tintLayer)
    addSubview(clip)
    edge.fillColor = nil
    edge.lineWidth = 1
    layer?.addSublayer(edge)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// The window in `dark` or light, the look's `tint` over its fill.
  func show(spec: SetupPreviewSpec, dark: Bool, tint: NSColor?, fill: Fill) {
    let radius = 6 * width / 130
    let scale: CGFloat = 0.29 * width / 130
    let shape = TwinShapes.continuous(bounds, radius: radius)
    glowShadow.frame = bounds
    glowShadow.shadowPath = shape
    clip.frame = bounds
    clip.layer?.cornerRadius = radius
    base.frame = clip.bounds
    gradient.frame = clip.bounds
    switch fill {
    case .plain:
      base.isHidden = false
      gradient.isHidden = true
      grainLayer.isHidden = true
      base.backgroundColor = NSColor(white: dark ? 0.15 : 0.965, alpha: 1).cgColor
    case .custom(let theme):
      base.isHidden = true
      gradient.isHidden = false
      let colors = (theme.frameGradient(dark: dark) ?? [theme.frameColor(dark: dark)]).map { NSColor.theme($0).cgColor }
      gradient.colors = colors.count > 1 ? colors : colors + colors
      grainLayer.frame = clip.bounds
      grainLayer.isHidden = theme.grain <= 0
      let scale = window?.backingScaleFactor ?? 2
      grainLayer.contents = theme.grain > 0 ? Self.tiledGrain(size: clip.bounds.size, scale: scale) : nil
      grainLayer.contentsScale = scale
      grainLayer.opacity = Float(theme.grainOpacity)
    }
    tintLayer.frame = clip.bounds
    tintLayer.isHidden = tint == nil
    if let tint { tintLayer.backgroundColor = tint.cgColor(in: NSAppearance(named: dark ? .darkAqua : .aqua) ?? effectiveAppearance) }
    var shown = spec
    shown.frameTint = tint.map { SetupPreviewColor($0) }
    shown.highlights = []
    shown.overlay = nil
    shown.toast = nil
    shown.items = []
    shown.pageVeil = 0
    let size = SetupPreviewSpec.windowSize
    let frame = CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale)
    let picture: TwinPreviewWindow
    if let preview {
      picture = preview
      if picture.spec != shown { picture.spec = shown }
    } else {
      picture = TwinPreviewWindow(app: app, spec: shown)
      clip.addSubview(picture)
      preview = picture
    }
    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    if picture.appearance?.name != appearance?.name { picture.appearance = appearance }
    picture.scale = scale
    picture.frame = frame
    edge.frame = bounds
    edge.path = TwinSetupLayers.border(bounds, radius: radius, lineWidth: 1)
    edge.strokeColor = (dark ? NSColor.white.withAlphaComponent(0.14) : NSColor.black.withAlphaComponent(0.1)).cgColor
  }
}

/// The member card (SetupPreviewOverlays.swift's `SetupMemberCard`, in AppKit; Welcome's right side), 450 × 284, r22.
/// Upright, so it's real Liquid Glass: the brand's colours glow under the glass (three discs blurred 50 pt on a cream base;
/// dark: a deep violet base, the coral drawn additively so it glows amber instead of going brown; drawn once per look and
/// screen scale into a picture, `bakeGlows`, so no Core Image filter runs at rest), a thin veil of paper
/// (12 %) or ink (8 %) in the glass, a rim catching the light (white, top left to bottom right) and a black 10 % hairline
/// just outside; a soft shadow in the card's grape (30 % / 45 %, r34, 22 down) and a tight dark one (12 % / 35 %, r6,
/// 4 down). SwiftUI draws the second `.shadow` under the first, and gives the card's glows and its glass each their own
/// grape shadow (a `.shadow` on a ZStack shadows its children one by one): the glow around the card is two of them
/// stacked (measured on today's dark welcome: 1.85 × one shadow's strength under the card, two give 1.8 ×). Inside, 28 pt in: the small logo, then at the bottom the name (the brand font 42 bold, down to 60 %), and "Member
/// since" (when the account has a first sign-in date) and the number (when it has one). Glass needs macOS 26; before,
/// the veil alone.
@MainActor
final class TwinSetupMemberCard: TwinSetupDecor {
  static let size = CGSize(width: 450, height: 284)

  private let app: AppState
  private(set) var name: String
  private(set) var memberSince: Date?
  private(set) var number: String?
  private let shadowGrape = TwinSetupLayers.quiet(TwinStillLayer())
  /// The glass's grape shadow, over the glows' one.
  private let shadowGrapeGlass = TwinSetupLayers.quiet(TwinStillLayer())
  private let shadowDark = TwinSetupLayers.quiet(TwinStillLayer())
  private let glows = TwinSetupDecor()
  /// The glows' picture (`bakeGlows`), and the look and scale it was drawn for.
  private let glowPicture = TwinSetupLayers.quiet(TwinStillLayer())
  private var glowKey: String?
  private let glass: NSView
  private let veil = TwinGlassFillView()
  private let logo = TwinSetupMiniLogo(tile: 22, nameSize: 18, spacing: 7)
  private let nameLabel = TwinSetupText.line("", font: TwinSignInFonts.display(42, bold: true))
  private let sinceCaption = TwinSetupText.line("", font: .systemFont(ofSize: 10, weight: .bold))
  private let sinceValue = TwinSetupText.line("", font: .systemFont(ofSize: 15, weight: .semibold))
  private let numberCaption = TwinSetupText.line("", font: .systemFont(ofSize: 10, weight: .bold))
  private let numberValue = TwinSetupText.line("", font: .monospacedDigitSystemFont(ofSize: 15, weight: .semibold))
  private let rims = TwinSetupDecor()
  private let rim = TwinSetupLayers.quiet(TwinStillGradientLayer())
  private let rimMask = TwinSetupLayers.quiet(TwinStillShapeLayer())
  private let hairline = TwinSetupLayers.quiet(TwinStillShapeLayer())
  private let nameTag = TwinSetupDecor()

  init(app: AppState, name: String, memberSince: Date? = nil, number: String? = nil) {
    self.app = app
    self.name = name
    self.memberSince = memberSince
    self.number = number
    if #available(macOS 26, *) {
      let view = TwinGlassView()
      view.cornerRadius = 22
      glass = view
    } else {
      glass = NSView()
    }
    super.init(frame: .zero)
    // Bottom up: the dark one (the outer `.shadow`, drawn first), then the grape ones.
    layer?.addSublayer(shadowDark)
    layer?.addSublayer(shadowGrape)
    layer?.addSublayer(shadowGrapeGlass)
    for l in [shadowGrape, shadowGrapeGlass, shadowDark] { l.shadowOpacity = 1 }
    glows.layer?.masksToBounds = true
    glows.layer?.cornerCurve = .continuous
    glows.layer?.cornerRadius = 22
    glowPicture.contentsGravity = .resize
    glows.layer?.addSublayer(glowPicture)
    addSubview(glows)
    veil.wantsLayer = true
    veil.layer?.cornerCurve = .continuous
    veil.layer?.cornerRadius = 22
    if #available(macOS 26, *), let view = glass as? TwinGlassView {
      view.contentView = veil
    } else {
      glass.addSubview(veil)
    }
    addSubview(glass)
    addSubview(logo)
    addSubview(nameLabel)
    for label in [sinceCaption, sinceValue, numberCaption, numberValue] { addSubview(label) }
    rim.colors = []
    rim.startPoint = CGPoint(x: 0, y: 0)
    rim.endPoint = CGPoint(x: 1, y: 1)
    rimMask.fillColor = nil
    rimMask.lineWidth = 1.2
    rimMask.strokeColor = NSColor.black.cgColor
    rim.mask = rimMask
    hairline.fillColor = nil
    hairline.lineWidth = 0.5
    hairline.strokeColor = NSColor.black.withAlphaComponent(0.1).cgColor
    rims.layer?.addSublayer(rim)
    rims.layer?.addSublayer(hairline)
    addSubview(rims)
    addSubview(nameTag)
    E2EViewFramesTwin.tag(nameTag, "setup.memberName")
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    apply()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var intrinsicContentSize: NSSize { Self.size }

  /// Another screen's scale: the glows are drawn again for it.
  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    needsLayout = true
  }

  /// A glow: `Circle().fill(color).frame(width:)` offset by `dx, dy` (y down) from the card's middle, blurred 50 pt, at
  /// `opacity`, added (`.plusLighter`) or laid over.
  private struct Disc {
    var width: CGFloat
    var dx: CGFloat
    var dy: CGFloat
    var color: NSColor
    var opacity: CGFloat
    var additive = false
  }

  private static func base(dark: Bool) -> NSColor {
    dark ? NSColor(srgbRed: 0.165, green: 0.137, blue: 0.314, alpha: 1) : NSColor(srgbRed: 1, green: 0.97, blue: 0.96, alpha: 1)
  }

  private static func discs(dark: Bool) -> [Disc] {
    let rose = Disc(width: 310, dx: 145, dy: 90, color: NSColor(srgbRed: 0.91, green: 0.34, blue: 0.44, alpha: 1), opacity: 0.85)
    let violet = Disc(width: 270, dx: dark ? 145 : 185, dy: -110, color: NSColor(srgbRed: 0.48, green: 0.36, blue: 0.88, alpha: 1),
                      opacity: dark ? 0.85 : 0.7)
    // Dark: drawn additively in a bright coral, so it glows amber over the dark glass instead of going brown.
    let coral = dark
      ? Disc(width: 380, dx: -145, dy: -80, color: NSColor(srgbRed: 1, green: 0.48, blue: 0.31, alpha: 1), opacity: 0.7, additive: true)
      : Disc(width: 340, dx: -165, dy: -80, color: NSColor(srgbRed: 0.96, green: 0.6, blue: 0.31, alpha: 1), opacity: 0.95)
    return [coral, rose, violet]
  }

  /// Core Image in the colours' own space (sRGB, as the layers composite), for `bakeGlows`.
  private static let glowContext: CIContext = {
    let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    return CIContext(options: [.workingColorSpace: srgb, .outputColorSpace: srgb])
  }()

  /// The glows as one picture of `size` at `scale`: the base, then each disc blurred 50 pt, at its opacity, the dark
  /// coral added; drawn once per look and scale (no Core Image filter on a layer at rest). Each disc is the circle inside
  /// its `frame(width:)` and the card's 284 pt height, as SwiftUI draws a `Circle` in a box that isn't square.
  private static func bakeGlows(size: CGSize, scale: CGFloat, dark: Bool) -> CGImage? {
    let extent = CGRect(x: 0, y: 0, width: ceil(size.width * scale), height: ceil(size.height * scale))
    guard extent.width > 0, extent.height > 0 else { return nil }
    var image = CIImage(color: CIColor(cgColor: base(dark: dark).cgColor))
    for disc in discs(dark: dark) {
      let radius = min(disc.width, size.height) / 2 * scale
      // Core Image's y runs up: the middle less `dy`.
      let centre = CIVector(x: (size.width / 2 + disc.dx) * scale, y: (size.height / 2 - disc.dy) * scale)
      guard let circle = CIFilter(name: "CIRadialGradient", parameters: [
        "inputCenter": centre, "inputRadius0": max(0, radius - 0.5), "inputRadius1": radius + 0.5,
        "inputColor0": CIColor(cgColor: disc.color.withAlphaComponent(disc.opacity).cgColor), "inputColor1": CIColor(red: 0, green: 0, blue: 0, alpha: 0),
      ])?.outputImage else { continue }
      let glow = circle.applyingGaussianBlur(sigma: Double(50 * scale))
      image = disc.additive ? glow.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: image])
        : glow.composited(over: image)
    }
    return glowContext.createCGImage(image.cropped(to: extent), from: extent)
  }

  func update(name: String, memberSince: Date?, number: String? = nil) {
    guard name != self.name || memberSince != self.memberSince || number != self.number else { return }
    self.name = name
    self.memberSince = memberSince
    self.number = number
    apply()
    needsLayout = true
  }

  private func apply() {
    nameLabel.stringValue = name
    let caption: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10, weight: .bold), .kern: 1.2]
    sinceCaption.attributedStringValue = NSAttributedString(string: "MEMBER SINCE", attributes: caption)
    numberCaption.attributedStringValue = NSAttributedString(string: "NO.", attributes: caption)
    sinceValue.stringValue = memberSince.map { $0.formatted(.dateTime.month(.wide).year()) } ?? ""
    numberValue.stringValue = number ?? ""
    for label in [sinceCaption, sinceValue] { label.isHidden = memberSince == nil }
    for label in [numberCaption, numberValue] { label.isHidden = number == nil }
    setAccessibilityLabel([name, memberSince.map { "Member since \($0.formatted(.dateTime.month(.wide).year()))" }, number.map { "No. \($0)" }]
      .compactMap { $0 }.joined(separator: ", "))
  }

  override func layout() {
    super.layout()
    let dark = isDark
    let card = CGRect(x: (bounds.width - Self.size.width) / 2, y: (bounds.height - Self.size.height) / 2, width: Self.size.width,
                      height: Self.size.height)
    let shape = TwinShapes.continuous(card, radius: 22)
    // The shadows: one tinted by the card's own colours, then a tight dark one to seat it.
    for grape in [shadowGrape, shadowGrapeGlass] {
      grape.frame = bounds
      grape.shadowPath = shape
      grape.shadowColor = TwinSetupColors.grape.withAlphaComponent(dark ? 0.45 : 0.3).cgColor
      grape.shadowRadius = 34
      grape.shadowOffset = TwinShadow.offset(down: 22, for: grape)
    }
    shadowDark.frame = bounds
    shadowDark.shadowPath = shape
    shadowDark.shadowColor = NSColor.black.withAlphaComponent(dark ? 0.35 : 0.12).cgColor
    shadowDark.shadowRadius = 6
    shadowDark.shadowOffset = TwinShadow.offset(down: 4, for: shadowDark)
    // The glows, clipped to the card: their picture, drawn again only for another look or screen scale.
    glows.frame = card
    glowPicture.frame = glows.bounds
    let key = "\(dark)|\(scale)"
    if key != glowKey {
      glowKey = key
      glowPicture.contents = Self.bakeGlows(size: card.size, scale: scale, dark: dark)
      glowPicture.contentsScale = scale
    }
    // A thin veil under the glass: the glows show through at full strength.
    glass.frame = card
    veil.frame = glass.bounds
    veil.layer?.backgroundColor = (dark ? TwinSetupColors.ink : TwinSetupColors.paper).withAlphaComponent(dark ? 0.08 : 0.12).cgColor
    // The type, 28 pt in.
    let inner = card.insetBy(dx: 28, dy: 28)
    let ls = logo.intrinsicContentSize
    logo.frame = CGRect(x: inner.minX, y: inner.minY, width: ls.width, height: ls.height)
    let primary = NSColor.labelColor
    nameLabel.font = TwinSetupText.fitting([name], font: TwinSignInFonts.display(42, bold: true), width: inner.width, minimumScale: 0.6)
    nameLabel.textColor = primary
    let captionColor = primary.opacity(0.6)
    for caption in [sinceCaption, numberCaption] {
      let text = caption.attributedStringValue.string
      caption.attributedStringValue = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .bold), .kern: 1.2,
                                                                                 .foregroundColor: captionColor])
    }
    sinceValue.textColor = primary
    numberValue.textColor = primary
    var bottom = inner.maxY
    if memberSince != nil || number != nil {
      // HStack(alignment: .bottom): each side's caption 3 pt over its value.
      let rowH = max(memberSince == nil ? 0 : TwinSetupText.size(sinceCaption).height + 3 + TwinSetupText.size(sinceValue).height,
                     number == nil ? 0 : TwinSetupText.size(numberCaption).height + 3 + TwinSetupText.size(numberValue).height)
      if memberSince != nil {
        let vs = TwinSetupText.size(sinceValue), cs = TwinSetupText.size(sinceCaption)
        TwinSetupText.place(sinceValue, x: inner.minX, y: inner.maxY - vs.height, width: vs.width)
        TwinSetupText.place(sinceCaption, x: inner.minX, y: inner.maxY - vs.height - 3 - cs.height, width: cs.width)
      }
      if number != nil {
        let vs = TwinSetupText.size(numberValue), cs = TwinSetupText.size(numberCaption)
        TwinSetupText.place(numberValue, x: inner.maxX - vs.width, y: inner.maxY - vs.height, width: vs.width)
        TwinSetupText.place(numberCaption, x: inner.maxX - cs.width, y: inner.maxY - vs.height - 3 - cs.height, width: cs.width)
      }
      bottom -= rowH + 10
    }
    let ns = TwinSetupText.size(nameLabel)
    TwinSetupText.place(nameLabel, x: inner.minX, y: bottom - ns.height, width: min(ns.width, inner.width))
    nameTag.frame = CGRect(x: inner.minX, y: bottom - ns.height, width: min(ns.width, inner.width), height: ns.height)
    // The rim: light catching the top left edge, fading along it, and a fainter one on the bottom right.
    rims.frame = bounds
    rim.frame = card
    rimMask.frame = rim.bounds
    rimMask.path = TwinSetupLayers.border(rim.bounds, radius: 22, lineWidth: 1.2)
    rim.colors = [NSColor.white.withAlphaComponent(dark ? 0.6 : 1), NSColor.white.withAlphaComponent(0), NSColor.white.withAlphaComponent(0),
                  NSColor.white.withAlphaComponent(dark ? 0.2 : 0.45)].map(\.cgColor)
    hairline.frame = bounds
    hairline.path = TwinSetupLayers.border(card.insetBy(dx: -0.5, dy: -0.5), radius: 22.5, lineWidth: 0.5)
  }
}

/// The Dew logo at a size of its own (Account/SignInCard.swift's `SignInLogo(tile:nameSize:spacing:)`; the card's is
/// `TwinSignInLogo`): the picked icon's tile (r22.5 %, a 0.5 pt edge, black 7 % / white 14 %, and a soft shadow) and
/// "Dew" in the brand font semibold, `spacing` after it, its capitals' middle on the tile's.
@MainActor
final class TwinSetupMiniLogo: TwinSetupDecor {
  let tile: CGFloat
  let nameSize: CGFloat
  let spacing: CGFloat
  private let picture = TwinSetupLayers.quiet(TwinStillLayer())
  private let edge = TwinSetupLayers.quiet(TwinStillShapeLayer())
  private let label: NSTextField
  private var observation: TwinObservation?

  init(tile: CGFloat, nameSize: CGFloat, spacing: CGFloat) {
    self.tile = tile
    self.nameSize = nameSize
    self.spacing = spacing
    label = TwinSetupText.line("Dew", font: TwinSignInFonts.display(nameSize, semibold: true))
    super.init(frame: .zero)
    picture.contentsGravity = .resizeAspect
    layer?.addSublayer(picture)
    edge.fillColor = nil
    edge.lineWidth = 0.5
    layer?.addSublayer(edge)
    addSubview(label)
    setAccessibilityElement(true)
    setAccessibilityLabel("Dew")
    // The picked icon's tile, set here (the port rule: not in `layout()`).
    picture.contents = TwinSetupLogo.image()
    observation = TwinObservation(value: { TwinSetupLogo.shown }, changed: { [weak self] _ in
      self?.picture.contents = TwinSetupLogo.image()
      self?.needsLayout = true
    })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var intrinsicContentSize: NSSize { NSSize(width: tile + spacing + TwinSetupText.size(label).width, height: tile) }

  override func layout() {
    super.layout()
    let dark = isDark
    picture.frame = CGRect(x: 0, y: 0, width: tile, height: tile)
    picture.shadowColor = NSColor.black.cgColor
    picture.shadowOpacity = dark ? 0.3 : 0.12
    picture.shadowRadius = tile / 24 + 0.6
    picture.shadowOffset = TwinShadow.offset(down: tile / 40 + 0.3, for: picture)
    edge.frame = bounds
    edge.path = TwinSetupLayers.border(CGRect(x: 0, y: 0, width: tile, height: tile), radius: tile * 0.225, lineWidth: 0.5)
    edge.strokeColor = (dark ? NSColor.white.withAlphaComponent(0.14) : NSColor.black.withAlphaComponent(0.07)).cgColor
    label.textColor = .labelColor
    let font = label.font ?? TwinSignInFonts.display(nameSize, semibold: true)
    let s = TwinSetupText.size(label)
    // The baseline where the capitals' middle meets the tile's (as `TwinSignInLogo`).
    let baseline = tile / 2 + font.capHeight / 2
    TwinSetupText.place(label, x: tile + spacing, y: baseline - font.ascender - 1, width: s.width)
  }
}
