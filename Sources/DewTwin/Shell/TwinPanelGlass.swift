import AppKit
import DewCore

/// A panel's glass (LiquidGlass.swift's `PanelGlass`: `FrameGlass` + `GlassRim`, in AppKit): Apple's Liquid Glass in the
/// panel's continuous corners, the theme's frame colour inside it at the appearance's glass fill (incognito's 94 %), and
/// the rim: a 0.75 pt dark line on the edge (black 14 % light / 30 % dark) and a 1 pt light line just inside it, white
/// fading down (90 / 45 / 20 / 35 % light, 32 % at the peak dark). Before macOS 26: the frame colour, solid.
@MainActor
final class TwinPanelGlass: NSView {
  private let app: AppState
  var cornerRadius: CGFloat = 14 { didSet { if cornerRadius != oldValue { needsLayout = true } } }
  var rimInset: CGFloat = 0 { didSet { if rimInset != oldValue { needsLayout = true } } }
  /// The colour inside the glass instead of the theme's frame colour (the sign-in card's: the static background).
  var fillColor: NSColor? { didSet { if fillColor != oldValue { needsLayout = true } } }
  /// Without the rim (`PageFrost`: the frame's glass over a stuck page, a plain rectangle).
  var showsRim = true { didSet { if showsRim != oldValue { needsLayout = true } } }
  private let fill = NSView()
  /// The view the glass's fill is: what's drawn over it blends with the fill, as SwiftUI's views over a `PanelGlass` do.
  var contentView: NSView { fill }
  private var glass: NSView?
  private let darkRim = TwinStillShapeLayer()
  private let lightRim = TwinStillGradientLayer()
  private let lightRimMask = TwinStillShapeLayer()
  private var observation: TwinObservation?

  /// A colour equal across appearances (a dynamic one) resolves again in the new one: its setter compares first.
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    fill.wantsLayer = true
    if #available(macOS 26, *) {
      let glassView = NSGlassEffectView()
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
    layer?.addSublayer(darkRim)
    layer?.addSublayer(lightRim)
    observation = TwinObservation(read: { [weak self] in
      _ = self?.app.palette.background
      _ = self?.app.palette.incognito
    }, changed: { [weak self] _ in self?.needsLayout = true })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let dark = ColorMath.isDark(appearance)
    if #available(macOS 26.0, *), let glass = glass as? NSGlassEffectView {
      glass.frame = bounds
      glass.cornerRadius = cornerRadius
      fill.frame = glass.bounds
      fill.layer?.cornerRadius = cornerRadius
      fill.layer?.cornerCurve = .continuous
      let opacity = app.palette.incognito ? InkGlass.glassFillOpacity : Palette.glassFillOpacity(dark: dark)
      fill.layer?.backgroundColor = (fillColor ?? app.palette.background).cgColor(in: appearance)
      fill.alphaValue = opacity
      darkRim.isHidden = !showsRim
      lightRim.isHidden = !showsRim
    } else {
      fill.frame = bounds
      fill.layer?.backgroundColor = (fillColor ?? app.palette.background).cgColor(in: appearance)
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
