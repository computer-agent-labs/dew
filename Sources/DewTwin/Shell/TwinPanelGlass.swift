import AppKit
import DewCore

/// A panel's glass (LiquidGlass.swift's `PanelGlass`: `FrameGlass` + `GlassRim`, in AppKit): Apple's Liquid Glass in the
/// panel's continuous corners, the theme's frame colour inside it at the appearance's glass fill (incognito's 94 %), and
/// the rim: a 0.75 pt dark line on the edge (black 14 % light / 30 % dark) and a 1 pt light line just inside it, white
/// fading down (90 / 45 / 20 / 35 % light, 32 % at the peak dark). Before macOS 26: the frame colour, solid. No noise
/// texture, and its rims are layers: nothing of the glass is in VoiceOver's tree (today's noise tile is decorative,
/// 9323ccb5e).
@MainActor
final class TwinPanelGlass: NSView {
  /// Fading out on its close (`TwinRootView.fadeOutSidePanel`): still drawn, but the pointer goes through it and
  /// VoiceOver doesn't find it, as today's card leaving the tree. Keys are left alone: the
  /// chat's field keeps the keyboard until the fade ends on purpose.
  var leaving = false
  override func hitTest(_ point: NSPoint) -> NSView? { leaving ? nil : super.hitTest(point) }
  override func accessibilityChildren() -> [Any]? { leaving ? [] : super.accessibilityChildren() }
  override func accessibilityHitTest(_ point: NSPoint) -> Any? { leaving ? nil : super.accessibilityHitTest(point) }

  private let app: AppState
  var cornerRadius: CGFloat = 14 { didSet { if cornerRadius != oldValue { needsLayout = true } } }
  var rimInset: CGFloat = 0 { didSet { if rimInset != oldValue { needsLayout = true } } }
  /// The colour inside the glass instead of the theme's frame colour (the sign-in card's: the static background).
  var fillColor: NSColor? { didSet { if fillColor != oldValue { needsLayout = true } } }
  /// Without the rim (`PageFrost`: the frame's glass over a stuck page, a plain rectangle).
  var showsRim = true { didSet { if showsRim != oldValue { needsLayout = true } } }
  /// The max glass twin: this panel is the window, right on the desktop (the sign-in and setup cards), so over the desktop
  /// picture it's clear (`TwinMaxGlassView.overDesktop`, today's `maxGlassOverDesktop`).
  var maxGlassOverDesktop = false {
    didSet { if #available(macOS 26, *) { (glass as? TwinGlassView)?.overDesktop = maxGlassOverDesktop } }
  }
  private let fill = TwinGlassFillView()
  /// The view the glass's fill is: what's drawn over it blends with the fill, as SwiftUI's views over a `PanelGlass` do.
  var contentView: NSView { fill }
  private var glass: NSView?
  /// `panelOverlay`'s clip (`smoothCornerRadius(_, insetBy: 1)`) round the glass while `rimInset` is set: the glass and
  /// what's on it end on the rim's edge, as today's `PanelGlass` under it. Without it the glass painted the panel's outer
  /// point too, where today's shows only the outline over what's behind (Shelves, the workspace overview: light 211
  /// against today's 153 on the edge's pixel). Callers that clip themselves (Settings, Lazy Search) clip the same rect.
  private let glassClip = NSView()
  private let darkRim = TwinStillShapeLayer()
  private let lightRim = TwinStillGradientLayer()
  private let lightRimMask = TwinStillShapeLayer()
  private var observation: TwinObservation?
  /// The palette's background and incognito, read in its observation: `layout()` reads only these (port rule 1).
  private var background: NSColor
  private var incognito: Bool

  /// A colour equal across appearances (a dynamic one) resolves again in the new one: its setter compares first.
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  init(app: AppState) {
    self.app = app
    background = app.palette.background
    incognito = app.palette.incognito
    super.init(frame: .zero)
    wantsLayer = true
    fill.wantsLayer = true
    if #available(macOS 26, *) {
      let glassView = TwinGlassView()
      glassView.contentView = fill
      glassClip.wantsLayer = true
      glassClip.layer?.cornerCurve = .continuous
      addSubview(glassClip)
      glassClip.addSubview(glassView)
      glass = glassView
    } else {
      addSubview(fill)
    }
    for layer in [darkRim, lightRim, lightRimMask] as [CALayer] {
      layer.actions = ["path": NSNull(), "bounds": NSNull(), "position": NSNull(), "colors": NSNull(), "strokeColor": NSNull()]
    }
    // Both lines are filled bands (`Self.rimBands`), so each edge's can land where today's does.
    darkRim.strokeColor = nil
    darkRim.fillRule = .evenOdd
    lightRimMask.strokeColor = nil
    lightRimMask.fillRule = .evenOdd
    lightRimMask.fillColor = NSColor.black.cgColor
    lightRim.mask = lightRimMask
    lightRim.startPoint = CGPoint(x: 0.5, y: 0)
    lightRim.endPoint = CGPoint(x: 0.5, y: 1)
    lightRim.locations = [0, 0.25, 0.7, 1]
    // Over the glass: it's a subview, and a layer added by hand to this view's own layer is drawn under its subviews'
    // layers, so the rim sat under the glass and never showed (today's confirmation card has
    // its 1 pt lighter line, +11 in dark, and a dark one at its edge; the twin's had neither, nor had ⌘K's). As the toast's
    // icon (`TwinToasts.Card`). Unlike today's, it's over what's in `contentView` too: only on the panel's outer 3 pt.
    darkRim.zPosition = 1
    lightRim.zPosition = 1
    layer?.addSublayer(darkRim)
    layer?.addSublayer(lightRim)
    observation = TwinObservation(value: { [weak self] () -> TwinReads in
      var r = TwinReads()
      r.add(self?.app.palette.background)
      r.add(self?.app.palette.incognito)
      return r
    }, changed: { [weak self] _ in
      guard let self else { return }
      self.background = self.app.palette.background
      self.incognito = self.app.palette.incognito
      self.needsLayout = true
    })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    needsLayout = true
  }

  /// How far in from the rim's edge (`rimInset` in from the bounds) each line's sides lie, in points, per edge.
  struct RimInsets: Equatable {
    var top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat
    static let zero = RimInsets(all: 0)
    init(top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat) {
      self.top = top
      self.left = left
      self.bottom = bottom
      self.right = right
    }
    init(all: CGFloat) { self.init(top: all, left: all, bottom: all, right: all) }
    func inset(_ rect: CGRect) -> CGRect {
      CGRect(x: rect.minX + left, y: rect.minY + top, width: max(0, rect.width - left - right),
             height: max(0, rect.height - top - bottom))
    }
    var mean: CGFloat { (top + left + bottom + right) / 4 }
  }

  /// `GlassRim`'s two lines (`strokeBorder` 0.75 pt dark on the edge, 1 pt light 0.75 pt in) where today's SwiftUI rim
  /// lands on screen, edge by edge. At 2x its rasterizer doesn't cover the half device pixels the strokes reach into the
  /// same way on every side (Lazy Search's panel on a test Mac against today's on a test Mac, macOS 27, IC
  /// off and on, light and dark): its dark line covers 0.75 pt at the top and on the right and 0.5 pt (one device pixel)
  /// on the left and at the bottom; its light line starts 1 pt in at the top and left, 0.75 pt on the right and at the
  /// bottom, and ends 1.75 pt in everywhere. So the edge's inner device pixel shows the glass on the left (251 light, 34
  /// dark), half the dark line alone at the top (232 / 27) and half of each on the right, as the twin's strokes drew
  /// everywhere before (236 / 40 on the left). Checked on a test Mac at 2x: left, right and bottom within 1 level
  /// of today's in all four states. At 1x (Settings, under `panelOverlay`'s 1 pt clip) the light line
  /// starts on the next whole pixel, 1 pt in, on every side: the edge's pixel is 0.75 of the dark line alone (light 222 /
  /// 224 / 225 on the left, top and right, the twin's 0.25 of light over it read 225 / 231 / 228), and the light line's
  /// 0.75 lands on the pixel inside. Other scales keep the strokes' own geometry (nothing measured there): dark 0 to 0.75,
  /// light 0.75 to 1.75 on every side.
  static func rimBands(scale: CGFloat) -> (darkInner: RimInsets, lightOuter: RimInsets, lightInner: RimInsets) {
    if scale == 1 { return (RimInsets(all: 0.75), RimInsets(all: 1), RimInsets(all: 1.75)) }
    guard scale == 2 else { return (RimInsets(all: 0.75), RimInsets(all: 0.75), RimInsets(all: 1.75)) }
    return (RimInsets(top: 0.75, left: 0.5, bottom: 0.5, right: 0.75),
            RimInsets(top: 1, left: 1, bottom: 0.75, right: 0.75),
            RimInsets(all: 1.75))
  }

  /// The band between `outer` inset by `from` and by `to` (even-odd), in continuous corners `radius` less each inset.
  static func band(_ outer: CGRect, from: RimInsets, to: RimInsets, radius: CGFloat) -> CGPath {
    let path = CGMutablePath()
    path.addPath(TwinShapes.continuous(from.inset(outer), radius: max(0, radius - from.mean)))
    path.addPath(TwinShapes.continuous(to.inset(outer), radius: max(0, radius - to.mean)))
    return path
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let dark = ColorMath.isDark(appearance)
    if #available(macOS 26.0, *), let glass = glass as? TwinGlassView {
      // A panel narrower or shorter than its rim (laid out at zero before it's sized) insets to the null rect, whose
      // infinite origin AppKit lays the clip at (2^44, 2^44): an empty clip at its corner instead.
      let clip = bounds.insetBy(dx: rimInset, dy: rimInset)
      glassClip.frame = clip.isNull ? CGRect(x: rimInset, y: rimInset, width: 0, height: 0) : clip
      glassClip.layer?.cornerRadius = rimInset > 0 ? max(0, cornerRadius - rimInset) : 0
      glassClip.layer?.masksToBounds = rimInset > 0
      glass.frame = CGRect(x: -rimInset, y: -rimInset, width: bounds.width, height: bounds.height)
      glass.cornerRadius = cornerRadius
      // Our glass's Increase Contrast edge on the edge the clip leaves (today's `.maxGlassEdgeInset(rimInset)`, 6f65a1c88).
      glass.edgeInset = rimInset
      fill.frame = glass.bounds
      fill.layer?.cornerRadius = cornerRadius
      fill.layer?.cornerCurve = .continuous
      let opacity = incognito ? InkGlass.glassFillOpacity : Palette.glassFillOpacity(dark: dark)
      // The opacity in the colour, as today's `FrameGlass` (`shape.fill(fill.opacity(a))`): a view faded by `alphaValue`
      // rounds its premultiplied channels the other way at a half (1 level off).
      fill.layer?.backgroundColor = (fillColor ?? background).opacity(opacity).cgColor(in: appearance)
      fill.alphaValue = 1
      darkRim.isHidden = !showsRim
      lightRim.isHidden = !showsRim
    } else {
      fill.frame = bounds
      fill.layer?.backgroundColor = (fillColor ?? background).cgColor(in: appearance)
      fill.alphaValue = 1
      darkRim.isHidden = true
      lightRim.isHidden = true
      return
    }
    // `strokeBorder`: the lines inside the shape, each edge's where today's lands on screen (`Self.rimBands`).
    let outer = bounds.insetBy(dx: rimInset, dy: rimInset)
    let radius = max(0, cornerRadius - rimInset)
    let bands = Self.rimBands(scale: window?.backingScaleFactor ?? 2)
    // Narrower or shorter than its rim, as before it's sized: `outer` is the null rect, whose paths aren't finite, so no
    // rim until it has room (the bands clamp at zero once `outer` is a real rect).
    guard !outer.isNull else {
      darkRim.path = nil
      lightRimMask.path = nil
      return
    }
    darkRim.frame = bounds
    darkRim.path = Self.band(outer, from: .zero, to: bands.darkInner, radius: radius)
    darkRim.fillColor = NSColor.black.withAlphaComponent(dark ? 0.3 : 0.14).cgColor
    lightRim.frame = bounds
    lightRimMask.frame = bounds
    lightRimMask.path = Self.band(outer, from: bands.lightOuter, to: bands.lightInner, radius: radius)
    let peak = dark ? 0.32 : 0.9
    lightRim.colors = [peak, peak * 0.45, peak * 0.2, peak * 0.35].map { NSColor.white.withAlphaComponent($0).cgColor }
  }
}

/// A Liquid Glass content view (an `NSGlassEffectView`'s `contentView`, and what's in it) that changes with the theme at
/// once. On an appearance change the glass view crossfades its content for 0.6 s: a `CATransition` on the content view's
/// layer under "transition" (a layer probe, dew-agent-hindsight "taken at once": 22 of 45 points changed 0.5 s after
/// a theme switch). Today's SwiftUI glass (`FrameGlass`, `PanelGlass`) has no animation on the colour scheme: the fill is
/// the new one on the next frame.
///
/// The glass doesn't add it through `-[CALayer addAnimation:forKey:]` (runs at 396e5f0b0, 5023cc988 and
/// 9d0605c00: an override there never fired, a swizzle of CALayer's never saw it, yet the layer had the transition each
/// of 28 times), so refusing it in `add` did nothing. It is on the layer by the time this view hears of the appearance
/// change (the glass view hears first, as its parent): it's taken off there, in the same turn, so Core Animation never
/// commits it. Once more on the next turn, for one added later in that turn. Explicit fades under the twin's own keys
/// (`twin.*`) still run: only "transition" goes.
class TwinGlassFillView: NSView {
  override func makeBackingLayer() -> CALayer { TwinGlassFillLayer() }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    dropCrossfade()
    DispatchQueue.main.async { [weak self] in
      MainActor.assumeIsolated { self?.dropCrossfade() }
    }
  }

  private func dropCrossfade() {
    guard let layer, layer.animation(forKey: kCATransition) is CATransition else { return }
    layer.removeAnimation(forKey: kCATransition)
  }
}

/// `TwinGlassFillView`'s layer: no "transition" action (the implicit crossfade's key) and a `CATransition` under it refused
/// when it does come through `add`, whoever asks; the view takes off one that reaches the layer another way.
final class TwinGlassFillLayer: CALayer {
  override func add(_ anim: CAAnimation, forKey key: String?) {
    if key == kCATransition, anim is CATransition { return }
    super.add(anim, forKey: key)
  }

  override func action(forKey event: String) -> (any CAAction)? {
    if event == kCATransition { return NSNull() }
    return super.action(forKey: event)
  }
}
