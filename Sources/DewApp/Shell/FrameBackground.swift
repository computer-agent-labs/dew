import AppKit
import DewCore

/// The window's frame behind the cards: Apple's Liquid Glass (regular) in the window's corners with the theme's frame
/// color inside it at `frameGlassFillOpacity` (macOS 26+, not in full screen), else the solid frame color
/// (docs/app-ui.md).
///
/// In Magic + focus mode with the chrome hidden (`focusGlass`), it fades (slowSmooth) to the accent at 35 % in Liquid
/// Glass: on the glass frame the frame color fades out under it; on a solid frame the glass comes in behind the color
/// as it fades. A Custom theme's gradient and grain are in the frame color, in the glass or solid (`ThemeFrameFill`).
///
/// `DEW_BARE=1` in the environment: no glass, the frame's color solid (the gap between bare and glass is AppKit
/// glass's cost). A measuring switch only.
@MainActor
final class FrameBackground: NSView {
  private let app: AppState
  private let fill = GlassFillView()
  private var glass: NSView?
  /// The accent at 35 % over the frame color, inside the glass frame (focus glass).
  private let accent = StillLayer()
  /// The glass frame's content: the frame color and the accent over it. It and the fills are `GlassFillView`s: on a
  /// theme switch they change at once, with no 0.6 s crossfade of the glass's.
  private let glassContent = GlassFillView()
  /// A solid frame's focus glass, behind the color.
  private var focusGlassView: NSView?
  private let focusAccent = GlassFillView()
  private var focusGlass = false
  private var motion: Animation?
  /// The change's own animation (RootView's transaction): a solid frame's focus glass has no `animationWrapper` of its
  /// own, so it comes and goes on that (fastSnap when the sidebar or top bar brings it, none for a theme pick).
  private var glassMotion: Animation?
  /// `focusGlass` changed since the last layout: only then is a faded-out glass's removal timed (a later layout pass, with
  /// no motion, removed it at once, mid-fade).
  private var glassChanged = false
  private var observation: StateObservation?

  /// The palette's frame, read in its observation: `layout()` reads only this.
  struct Look: Equatable {
    var glassFrame = false
    // color: no theme here: init(_:) supplies the palette's background before drawing.
    var background: NSColor = .background1
    var accent: NSColor = .accentMain
    /// `frameGlassFillOpacity(dark:)`, light and dark (incognito's and a bold Custom theme's boost in it).
    var lightFill = 0.65
    var darkFill = 0.85
    var gradient: [NSColor]?
    var grain: Double = 0

    init() {}

    @MainActor init(_ palette: Palette) {
      glassFrame = palette.glassFrame
      background = palette.background
      accent = palette.accent
      lightFill = palette.frameGlassFillOpacity(dark: false)
      darkFill = palette.frameGlassFillOpacity(dark: true)
      gradient = palette.frameGradient
      grain = palette.frameGrain
    }
  }

  private var look = Look()

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    fill.wantsLayer = true
    accent.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull(), "opacity": NSNull()]
    accent.opacity = 0
    focusAccent.wantsLayer = true
    glassContent.wantsLayer = true
    glassContent.layer?.addSublayer(accent)
    look = Look(app.palette)
    observation = StateObservation(value: { [weak self] in self.map { Look($0.app.palette) } ?? Look() }, onChange: { [weak self] next, _ in
      guard let self else { return }
      self.look = next
      self.arrange()
      self.needsLayout = true
    })
    arrange()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  private var cornerRadius: CGFloat = 16
  private static let bare = ProcessInfo.processInfo.environment["DEW_BARE"] == "1"

  func update(windowCornerRadius: CGFloat, focusGlass: Bool, motion: Animation?) {
    // Laid out again only for a change: the root calls this on each of its layouts.
    let changed = cornerRadius != windowCornerRadius || focusGlass != self.focusGlass || bounds.size != laidSize
    cornerRadius = windowCornerRadius
    if focusGlass != self.focusGlass {
      self.focusGlass = focusGlass
      // `animationWrapper(.slowSmooth, value: focusGlass)`.
      self.motion = AnimationPolicy.app(.slowSmooth)
      glassMotion = motion
      glassChanged = true
    }
    if changed { needsLayout = true }
  }

  private var hasThemeFrameFill = false

  /// The glass frame or the solid one (`look.glassFrame`), and the Custom theme's gradient and grain in the frame color
  /// (`ThemeFrameFill`, which reads the palette): on a change of the palette or the appearance, not in layout.
  private func arrange() {
    if look.glassFrame, !Self.bare {
      if !(glass is GlassView) {
        glass?.removeFromSuperview()
        fill.removeFromSuperview()
        let glassView = GlassView()
        glassView.overDesktop = true   // the frame sits right on the desktop
        glassView.clipsContent = false   // the fill and accent aren't cut to the glass's shape
        glassContent.addSubview(fill)
        glassView.contentView = glassContent
        addSubview(glassView, positioned: .above, relativeTo: focusGlassView)
        glass = glassView
      }
    } else {
      if glass != nil {
        glass?.removeFromSuperview()
        glass = nil
      }
      if fill.superview !== self { addSubview(fill) }
    }
    // Once `fill` is in its place: skip `ThemeFrameFill.apply` when neither gradient nor grain is active and none
    // was applied before (Magic/Light/Dark frame color flips).
    let wantsFill = (look.gradient?.isEmpty == false) || look.grain > 0
    if wantsFill || hasThemeFrameFill {
      ThemeFrameFill.apply(app.palette, to: fill.layer, appearance: effectiveAppearance)
      hasThemeFrameFill = wantsFill
    }
  }

  /// The size it was last laid out at (a window resized lays it out again).
  private var laidSize = CGSize.zero

  override func layout() {
    super.layout()
    laidSize = bounds.size
    let look = look
    let dark = ColorMath.isDark(effectiveAppearance)
    if let glassView = glass as? GlassView {
      glassView.frame = bounds
      glassView.cornerRadius = cornerRadius
      glassContent.frame = glassView.bounds
      fill.frame = glassContent.bounds
      // Square: the window's corner mask rounds them.
      fill.layer?.cornerRadius = 0
      // A blend's color and opacity stay until it ends (`endBlend` lays it out again): a palette taking the held pages'
      // colors at a chain's landing, or a resize, mid-blend would put the frame off the blend for a frame or more.
      if !isBlending { fill.layer?.backgroundColor = look.background.cgColor(in: effectiveAppearance) }
      accent.zPosition = 1
      accent.frame = glassContent.bounds
      accent.cornerRadius = 0
      accent.backgroundColor = look.accent.tint(.strong).cgColor(in: effectiveAppearance)
      // The opacity on the layer, not in the color: the frame fill's opacity (`ThemeFrameFill`) is a view's, which
      // rounds the way a layer's does. The color carrying it (right for `shape.fill(color.opacity(a))`) put every
      // dark frame 1 level off (1x: sidebar-column dark 243,060 → 12,016,787 px).
      if !isBlending || focusGlass {
        LayerMotion.set(fill.layer!, "opacity", to: focusGlass ? 0 : (dark ? look.darkFill : look.lightFill), animation: motion)
      }
      LayerMotion.set(accent, "opacity", to: focusGlass ? 1 : 0, animation: motion)
      removeFocusGlassView()
    } else {
      fill.frame = bounds
      fill.layer?.cornerRadius = 0
      if !isBlending { fill.layer?.backgroundColor = look.background.cgColor(in: effectiveAppearance) }
      layOutSolidFocusGlass(look)
      LayerMotion.set(fill.layer!, "opacity", to: focusGlass ? 0 : 1, animation: motion)
    }
    // Once `fill` is in its frame: the theme's gradient and grain (`ThemeFrameFill`'s sublayers, made by `arrange`)
    // fill its bounds.
    if let layer = fill.layer { ThemeFrameFill.fit(layer) }
    motion = nil
    glassMotion = nil
    glassChanged = false
  }

  /// A solid frame's focus glass: the accent at 35 % in Liquid Glass behind the frame color, faded in with it, gone once
  /// faded out.
  private func layOutSolidFocusGlass(_ look: Look) {
    guard focusGlass || focusGlassView != nil else { return }
    guard !Self.bare else { return }
    let view: GlassView
    if let existing = focusGlassView as? GlassView {
      view = existing
    } else {
      view = GlassView()
      view.overDesktop = true   // the frame's focus glass: right on the desktop too
      view.wantsLayer = true  // its layer is nil until it's in a layer tree; the fade below sets that layer's opacity
      view.contentView = focusAccent
      view.alphaValue = 0
      addSubview(view, positioned: .below, relativeTo: fill)
      focusGlassView = view
    }
    view.frame = bounds
    view.cornerRadius = cornerRadius
    focusAccent.frame = view.bounds
    focusAccent.layer?.backgroundColor = look.accent.tint(.strong).cgColor(in: effectiveAppearance)
    if let layer = view.layer { LayerMotion.set(layer, "opacity", to: focusGlass ? 1 : 0, animation: glassMotion) }
    if !focusGlass, glassChanged {
      let duration = glassMotion?.duration ?? 0
      DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
        guard let self, !self.focusGlass else { return }
        self.removeFocusGlassView()
      }
    }
  }

  private func removeFocusGlassView() {
    focusGlassView?.removeFromSuperview()
    focusGlassView = nil
  }

  // MARK: The swipe's blended background

  /// Each window's frame, for the swipe view (`WorkspaceSwipeView.blendBackground`).
  static let byWindow = NSMapTable<NSWindow, FrameBackground>.weakToWeakObjects()
  private static let blendSpace = CGColorSpace(name: CGColorSpace.extendedSRGB)!
  /// The ends as resolved (each in its own appearance), worked out only when an end changes: per frame only a mix.
  private var blendEnds: (from: NSColor, fromDark: Bool, to: NSColor, toDark: Bool, a: CGColor, b: CGColor, ac: [CGFloat], bc: [CGFloat])?
  private(set) var isBlending = false

  /// One end of the blend: a frame color, its light or dark, and how much of it fills the glass there
  /// (`Palette.frameGlassFillOpacity`: incognito's and a bold Custom theme's differ from the frame's own).
  struct End {
    var color: NSColor
    var dark: Bool
    var glassFill: Double
    /// The window's levels with it (`Palette.levels`), for a face drawn from them on the frame (Ask Dew's key); nil:
    /// the palette's.
    var levels: ThemeLevels?
  }

  /// The frame's color `progress` of the way from `from` (nil: its own now) to `to`, each with its light or dark: one
  /// layer color (and the glass fill's opacity, each end's own), set with no animation. Not with a theme's gradient or
  /// the focus glass.
  func blend(from: End?, to: End, progress: CGFloat) {
    guard let layer = fill.layer, !focusGlass, look.gradient?.isEmpty != false, look.grain == 0 else { return }
    let started = CACurrentMediaTime()
    defer { SwitchCost.add("blend.frame", ms: (CACurrentMediaTime() - started) * 1000) }
    let ownDark = ColorMath.isDark(effectiveAppearance)
    let from = from ?? End(color: look.background, dark: ownDark, glassFill: ownDark ? look.darkFill : look.lightFill)
    let known = blendEnds.map { $0.from === from.color && $0.fromDark == from.dark && $0.to === to.color && $0.toDark == to.dark }
    if known != true {
      func resolve(_ color: NSColor, _ dark: Bool) -> (CGColor, [CGFloat]) {
        let cg = color.cgColor(in: NSAppearance(named: dark ? .darkAqua : .aqua)!)
        let c = cg.converted(to: Self.blendSpace, intent: .defaultIntent, options: nil)?.components ?? [0, 0, 0, 1]
        return (cg, c.count == 4 ? c : [0, 0, 0, 1])
      }
      let (a, ac) = resolve(from.color, from.dark)
      let (b, bc) = resolve(to.color, to.dark)
      blendEnds = (from.color, from.dark, to.color, to.dark, a, b, ac, bc)
    }
    guard let e = blendEnds else { return }
    let p = min(1, max(0, progress))
    let color: CGColor
    if p <= 0 { color = e.a } else if p >= 1 { color = e.b } else {
      let mixed = zip(e.ac, e.bc).map { $0 + ($1 - $0) * p }
      // color: a mix of the two ends' own colors, which already come from the palette.
      color = CGColor(colorSpace: Self.blendSpace, components: mixed) ?? e.b
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.backgroundColor = color
    if glass is GlassView {
      layer.opacity = Float(from.glassFill + (to.glassFill - from.glassFill) * Double(p))
    }
    CATransaction.commit()
    isBlending = true
  }

  /// The light or dark of what lies under the frame color, ahead of the window's (nil: the window's): its glass and
  /// the window's desktop picture (`MaxGlassWallpaperView`, glazed for light or dark), which show through the color
  /// (`frameGlassFillOpacity`), so a blend to a light frame from a dark one ends on the landed frame only over the light
  /// picture. One change, at the swipe's halfway point (`WorkspaceSwipeView.blendBackground`).
  private var glassAhead: Bool?
  /// The frame with that look (the arriving workspace's), for what draws from it on the frame.
  private var frameAhead: End?
  /// The controls over the sidebar's top (the stoplights, the sidebar button, Ask Dew) switch with the glass under them
  /// (`TopBar.swipeLook`), and Ask Dew's raised key takes `frame`, the frame color it sits on with that look, and its
  /// levels.
  func glassLook(dark: Bool?, frame: End? = nil) {
    let frame = dark == nil ? nil : frame
    guard glassAhead != dark || frameAhead?.color !== frame?.color else { return }
    let lookChanged = glassAhead != dark
    glassAhead = dark
    frameAhead = frame
    let started = CACurrentMediaTime()
    let look = dark.map { NSAppearance(named: $0 ? .darkAqua : .aqua)! }
    if lookChanged {
      glass?.appearance = look
      for wallpaper in desktopPictures { wallpaper.lookAhead = dark }
    }
    for case let bar as TopBar in superview?.subviews ?? [] { bar.swipeLook(look, frame: frame) }
    SwitchCost.add("blend.underlay", ms: (CACurrentMediaTime() - started) * 1000)
  }

  /// The window's desktop pictures: on the root, under its shell views (`RootView.ShellViews`) where the frame is, or
  /// beside the frame in a window without them.
  private var desktopPictures: [MaxGlassWallpaperView] {
    let root = superview is RootView.ShellViews ? superview?.superview : superview
    return (root?.subviews ?? []).compactMap { $0 as? MaxGlassWallpaperView }
  }

  /// E2E: the light or dark the glass under the frame color shows: `window`, or `dark` or `light` ahead of it.
  var glassLookForTesting: String { glassAhead.map { $0 ? "dark" : "light" } ?? "window" }

  /// E2E: what draws the frame: its color and opacity, the glass's light or dark, the desktop picture's look ahead, and
  /// whether it's blending.
  var drawnForTesting: String {
    let glassLook = glass.map { ColorMath.isDark($0.effectiveAppearance) ? "dark" : "light" } ?? "none"
    let pictures = desktopPictures.map { $0.lookAhead.map { $0 ? "dark" : "light" } ?? "window" }
    return "\(colorForTesting) at \(String(format: "%.2f", fill.layer?.opacity ?? 0)), glass \(glassLook), picture " +
      "\(pictures.isEmpty ? "none" : pictures.joined(separator: "/"))\(isBlending ? ", blending" : "")"
  }

  /// E2E: the frame's color as drawn, in sRGB hex (`-` for none).
  var colorForTesting: String {
    fill.layer?.backgroundColor.flatMap { NSColor(cgColor: $0)?.usingColorSpace(.sRGB) }.map {
      // color: reads back the drawn color for tests; nothing is drawn with it.
      RGBA(r: Double($0.redComponent), g: Double($0.greenComponent), b: Double($0.blueComponent), a: Double($0.alphaComponent)).hex
    } ?? "-"
  }

  /// The frame as the palette has it again (its next layout).
  func endBlend() {
    glassLook(dark: nil)
    guard isBlending else { return }
    isBlending = false
    blendEnds = nil
    needsLayout = true
  }

  /// Which way the theme fill's sublayers run depends on the layers above it: set again once it's in the window.
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if let window { Self.byWindow.setObject(self, forKey: window) }
    if window != nil { ThemeFrameFill.apply(app.palette, to: fill.layer, appearance: effectiveAppearance) }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    // The gradient's colors resolve in the appearance.
    ThemeFrameFill.apply(app.palette, to: fill.layer, appearance: effectiveAppearance)
    needsLayout = true
  }
}
