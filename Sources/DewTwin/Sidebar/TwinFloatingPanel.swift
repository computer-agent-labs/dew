import AppKit
import DewCore

/// The floating sidebar panel's ground (LiquidGlass.swift's `FloatingSidebarBackground`, in AppKit): on the glass frame,
/// the frame colour at the frame's glass fill in Liquid Glass; else the frame colour; either way in the window's corner
/// style, with a 1 pt primary 5 % line just inside the edge; a Custom theme's gradient and grain in the frame colour
/// (`ThemeFrameFill`). Takes the panel's clicks (`contentShape`).
@MainActor
final class TwinFloatingPanel: NSView {
  private let app: AppState
  private var glass: NSView?
  private let fill = TwinGlassFillView()
  private let outline = TwinStillShapeLayer()
  private var observation: TwinObservation?
  var cornerRadius: CGFloat = 16 { didSet { if cornerRadius != oldValue { needsLayout = true } } }

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    fill.wantsLayer = true
    outline.fillColor = nil
    outline.lineWidth = 1
    outline.actions = ["path": NSNull(), "strokeColor": NSNull(), "bounds": NSNull(), "position": NSNull()]
    observation = TwinObservation(read: { [weak self] in
      _ = self?.app.palette.glassFrame
      _ = self?.app.palette.background
      _ = self?.app.palette.frameGradient
      _ = self?.app.palette.frameGrain
    }, changed: { [weak self] _ in self?.sync() })
    sync()
  }

  /// The glass (or not) and the frame colour, set from the palette here (from the observation), not in layout: `layout()`
  /// lays out only frames.
  private func sync() {
    let appearance = effectiveAppearance
    let palette = app.palette
    if palette.glassFrame, #available(macOS 26, *) {
      if !(glass is TwinGlassView) {
        let view = TwinGlassView()
        fill.removeFromSuperview()
        view.contentView = fill
        addSubview(view, positioned: .below, relativeTo: nil)
        glass = view
      }
      // A plain frame colour carries the glass's fill opacity in the colour, as SwiftUI draws `ThemeFrameFill().opacity(a)`
      // over one colour (an opaque view faded by `alphaValue` is 1 level off). A gradient or
      // grain fades as one picture, as today's ZStack.
      let fillOpacity = palette.frameGlassFillOpacity(dark: ColorMath.isDark(appearance))
      let plain = (palette.frameGradient?.isEmpty ?? true) && palette.frameGrain <= 0
      fill.alphaValue = plain ? 1 : fillOpacity
      fill.layer?.backgroundColor = (plain ? palette.background.opacity(fillOpacity) : palette.background).cgColor(in: appearance)
    } else {
      glass?.removeFromSuperview()
      glass = nil
      if fill.superview !== self { addSubview(fill, positioned: .below, relativeTo: nil) }
      fill.alphaValue = 1
      fill.layer?.backgroundColor = palette.background.cgColor(in: appearance)
    }
    // The gradient and grain (they resize with the fill's layer).
    TwinThemeFrameFill.apply(palette, to: fill.layer, appearance: appearance)
    needsLayout = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    if #available(macOS 26, *), let view = glass as? TwinGlassView {
      view.frame = bounds
      view.cornerRadius = cornerRadius
      fill.frame = view.bounds
    } else {
      fill.frame = bounds
    }
    fill.layer?.cornerRadius = cornerRadius
    fill.layer?.cornerCurve = WindowCorners.layerCurve
    fill.layer?.masksToBounds = true
    // The theme's gradient and grain (set by `sync`) fill the fill's new bounds.
    if let host = fill.layer {
      for sub in host.sublayers ?? [] where sub.name?.hasPrefix("twin.themeFrame.") == true && sub.frame != host.bounds { sub.frame = host.bounds }
    }
    if outline.superlayer == nil { layer?.addSublayer(outline) }
    outline.zPosition = 5
    outline.frame = bounds
    outline.path = TwinShapes.continuous(bounds.insetBy(dx: 0.5, dy: 0.5), radius: max(0, cornerRadius - 0.5))
    outline.strokeColor = NSColor.labelColor.opacity(0.05).cgColor(in: appearance)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    sync()
  }

  // The panel takes its clicks (nothing falls through to the page under it).
  // Pointer action: none — the panel takes its clicks
  override func mouseDown(with event: NSEvent) {}
}
