import AppKit
import DewCore

/// The window's frame behind the cards (LiquidGlass.swift's `FrameBackground`, in AppKit): Apple's Liquid Glass in the
/// window's corners with the theme's frame colour inside it at `frameGlassFillOpacity` (macOS 26+, not in full screen),
/// else the solid frame colour. The same glass as SwiftUI's `.glassEffect(.regular)`: the twin's glass spike measured
/// them pixel-identical.
///
/// In Magic + focus mode with the chrome hidden (`focusGlass`), it fades (slowSmooth) to the accent at 35 % in Liquid
/// Glass: on the glass frame the frame colour fades out under it; on a solid frame the glass comes in behind the colour as
/// it fades. A Custom theme's gradient and grain are in the frame colour, in the glass or solid (`ThemeFrameFill`).
///
/// Not built yet: focus glass before macOS 26 (`TwinStub`).
///
/// `DEW_TWIN_BARE=1` in the environment: no glass, the frame's colour solid (scored bare and with
/// glass; the gap between the two is AppKit glass's cost). A measuring switch only.
@MainActor
final class TwinFrameBackground: NSView {
  private let app: AppState
  private let fill = TwinGlassFillView()
  private var glass: NSView?
  /// The accent at 35 % over the frame colour, inside the glass frame (focus glass).
  private let accent = TwinStillLayer()
  /// The glass frame's content: the frame colour and the accent over it. It and the fills are `TwinGlassFillView`s: on a
  /// theme switch they change at once, with no 0.6 s crossfade of the glass's (today's `FrameBackground`).
  private let glassContent = TwinGlassFillView()
  /// A solid frame's focus glass, behind the colour.
  private var focusGlassView: NSView?
  private let focusAccent = TwinGlassFillView()
  private var focusGlass = false
  private var motion: Animation?
  /// The change's own animation (RootView's transaction): a solid frame's focus glass has no `animationWrapper` of its
  /// own, so it comes and goes on that (fastSnap when the sidebar or top bar brings it, none for a theme pick).
  private var glassMotion: Animation?
  /// `focusGlass` changed since the last layout: only then is a faded-out glass's removal timed (a later layout pass, with
  /// no motion, removed it at once, mid-fade).
  private var glassChanged = false
  private var observation: TwinObservation?

  /// The palette's frame, read in its observation: `layout()` reads only this (port rule 1).
  struct Look: Equatable {
    var glassFrame = false
    var background: NSColor = .windowBackgroundColor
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
    observation = TwinObservation(value: { [weak self] in self.map { Look($0.app.palette) } ?? Look() }, changed: { [weak self] _ in
      guard let self else { return }
      self.look = Look(self.app.palette)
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
  private static let bare = ProcessInfo.processInfo.environment["DEW_TWIN_BARE"] == "1"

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

  /// The glass frame or the solid one (`look.glassFrame`), and the Custom theme's gradient and grain in the frame colour
  /// (`TwinThemeFrameFill`, which reads the palette): on a change of the palette or the appearance, not in layout.
  private func arrange() {
    if look.glassFrame, !Self.bare, #available(macOS 26, *) {
      if !(glass is TwinGlassView) {
        glass?.removeFromSuperview()
        fill.removeFromSuperview()
        let glassView = TwinGlassView()
        glassView.overDesktop = true   // the frame sits right on the desktop (today's RootView)
        glassView.clipsContent = false   // today's fill and accent aren't cut to the glass's shape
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
    // Once `fill` is in its place: which way its sublayers run depends on it.
    TwinThemeFrameFill.apply(app.palette, to: fill.layer, appearance: effectiveAppearance)
  }

  /// The size it was last laid out at (a window resized lays it out again).
  private var laidSize = CGSize.zero

  override func layout() {
    super.layout()
    laidSize = bounds.size
    let look = look
    let dark = ColorMath.isDark(effectiveAppearance)
    if #available(macOS 26, *), let glassView = glass as? TwinGlassView {
      glassView.frame = bounds
      glassView.cornerRadius = cornerRadius
      glassContent.frame = glassView.bounds
      fill.frame = glassContent.bounds
      // Square, as today's `ThemeFrameFill` and accent under `liquidGlass(in:)`: the window's corner mask rounds them.
      fill.layer?.cornerRadius = 0
      // A plain frame colour carries the glass's fill opacity in the colour, as SwiftUI draws `ThemeFrameFill().opacity(a)`
      // over one colour: an opaque layer faded by its opacity rounds the premultiplied channels the other way at a half,
      // 1 level off over the whole frame. A gradient or grain fades as one picture, as today's
      // ZStack does: there the layer's group opacity stays.
      let fillOpacity = dark ? look.darkFill : look.lightFill
      let plain = (look.gradient?.isEmpty ?? true) && look.grain <= 0
      fill.layer?.backgroundColor = (plain ? look.background.opacity(fillOpacity) : look.background).cgColor(in: effectiveAppearance)
      accent.zPosition = 1
      accent.frame = glassContent.bounds
      accent.cornerRadius = 0
      accent.backgroundColor = look.accent.opacity(0.35).cgColor(in: effectiveAppearance)
      TwinLayerMotion.set(fill.layer!, "opacity", to: focusGlass ? 0 : (plain ? 1 : fillOpacity), animation: motion)
      TwinLayerMotion.set(accent, "opacity", to: focusGlass ? 1 : 0, animation: motion)
      removeFocusGlassView()
    } else {
      fill.frame = bounds
      fill.layer?.cornerRadius = 0
      fill.layer?.backgroundColor = look.background.cgColor(in: effectiveAppearance)
      layOutSolidFocusGlass(look)
      TwinLayerMotion.set(fill.layer!, "opacity", to: focusGlass ? 0 : 1, animation: motion)
    }
    // Once `fill` is in its frame: the theme's gradient and grain (`TwinThemeFrameFill`'s sublayers, made by `arrange`)
    // fill its bounds.
    if let layer = fill.layer {
      for sub in layer.sublayers ?? [] where sub.name?.hasPrefix("twin.themeFrame.") == true && sub.frame != layer.bounds {
        sub.frame = layer.bounds
      }
    }
    motion = nil
    glassMotion = nil
    glassChanged = false
  }

  /// A solid frame's focus glass: the accent at 35 % in Liquid Glass behind the frame colour, faded in with it, gone once
  /// faded out.
  private func layOutSolidFocusGlass(_ look: Look) {
    guard focusGlass || focusGlassView != nil else { return }
    guard !Self.bare, #available(macOS 26, *) else {
      if focusGlass { TwinStub.notBuilt("focus glass before macOS 26") }
      return
    }
    let view: TwinGlassView
    if let existing = focusGlassView as? TwinGlassView {
      view = existing
    } else {
      view = TwinGlassView()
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
    focusAccent.layer?.backgroundColor = look.accent.opacity(0.35).cgColor(in: effectiveAppearance)
    if let layer = view.layer { TwinLayerMotion.set(layer, "opacity", to: focusGlass ? 1 : 0, animation: glassMotion) }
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

  /// Which way the theme fill's sublayers run depends on the layers above it: set again once it's in the window.
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { TwinThemeFrameFill.apply(app.palette, to: fill.layer, appearance: effectiveAppearance) }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    // The gradient's colours resolve in the appearance.
    TwinThemeFrameFill.apply(app.palette, to: fill.layer, appearance: effectiveAppearance)
    needsLayout = true
  }
}
