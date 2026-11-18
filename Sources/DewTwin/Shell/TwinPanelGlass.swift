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
  #if DEW_MAX_GLASS
  /// The max glass twin: this panel is the window, right on the desktop (the sign-in and setup cards), so over the desktop
  /// picture it's clear (`TwinMaxGlassView.overDesktop`, today's `maxGlassOverDesktop`).
  var maxGlassOverDesktop = false {
    didSet { if #available(macOS 26, *) { (glass as? TwinGlassView)?.overDesktop = maxGlassOverDesktop } }
  }
  #endif
  private let fill = TwinGlassFillView()
  /// The view the glass's fill is: what's drawn over it blends with the fill, as SwiftUI's views over a `PanelGlass` do.
  var contentView: NSView { fill }
  private var glass: NSView?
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
      addSubview(glassView)
      glass = glassView
    } else {
      addSubview(fill)
    }
    for layer in [darkRim, lightRim, lightRimMask] as [CALayer] {
      layer.actions = ["path": NSNull(), "bounds": NSNull(), "position": NSNull(), "colors": NSNull(), "strokeColor": NSNull()]
    }
    darkRim.fillColor = nil
    darkRim.lineWidth = 0.75
    lightRimMask.fillColor = nil
    lightRimMask.lineWidth = 1
    lightRimMask.strokeColor = NSColor.black.cgColor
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

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let dark = ColorMath.isDark(appearance)
    if #available(macOS 26.0, *), let glass = glass as? TwinGlassView {
      glass.frame = bounds
      glass.cornerRadius = cornerRadius
      #if DEW_MAX_GLASS
      // Our glass's Increase Contrast edge on the edge the clip leaves (today's `.maxGlassEdgeInset(rimInset)`, 6f65a1c88).
      glass.edgeInset = rimInset
      #endif
      fill.frame = glass.bounds
      fill.layer?.cornerRadius = cornerRadius
      fill.layer?.cornerCurve = .continuous
      let opacity = incognito ? InkGlass.glassFillOpacity : Palette.glassFillOpacity(dark: dark)
      fill.layer?.backgroundColor = (fillColor ?? background).cgColor(in: appearance)
      fill.alphaValue = opacity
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
    // `strokeBorder`: the line inside the shape.
    let outer = bounds.insetBy(dx: rimInset, dy: rimInset)
    darkRim.frame = bounds
    darkRim.path = TwinShapes.continuous(outer.insetBy(dx: 0.375, dy: 0.375), radius: max(0, cornerRadius - rimInset - 0.375))
    darkRim.strokeColor = NSColor.black.withAlphaComponent(dark ? 0.3 : 0.14).cgColor
    let inner = outer.insetBy(dx: 0.75, dy: 0.75)
    lightRim.frame = bounds
    lightRimMask.frame = bounds
    lightRimMask.path = TwinShapes.continuous(inner.insetBy(dx: 0.5, dy: 0.5), radius: max(0, cornerRadius - rimInset - 1.25))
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
