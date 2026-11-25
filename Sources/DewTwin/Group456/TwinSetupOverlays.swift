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
    // Today's `app(_:spec:width:)`: `spec.customTheme = face.custom`. Personal's window shows its theme's new page (plain
    // peach by default), the others the day's; left as the step's, Personal showed the day's cloud picture.
    switch fill {
    case .plain: shown.customTheme = nil
    case .custom(let theme): shown.customTheme = theme
    }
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
