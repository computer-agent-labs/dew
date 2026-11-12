import AppKit
import DewCore

/// The window's frame behind the cards (LiquidGlass.swift's `FrameBackground`, in AppKit): Apple's Liquid Glass in the
/// window's corners with the theme's frame colour inside it at `frameGlassFillOpacity` (macOS 26+, not in full screen),
/// else the solid frame colour. The same glass as SwiftUI's `.glassEffect(.regular)`: the twin's glass spike measured
/// them pixel-identical.
///
/// Not built yet: focus mode's accent-tinted glass, the Custom theme's gradient and grain (`TwinStub`).
///
/// `DEW_TWIN_BARE=1` in the environment: no glass, the frame's colour solid (scored bare and with
/// glass; the gap between the two is AppKit glass's cost). A measuring switch only.
@MainActor
final class TwinFrameBackground: NSView {
  private let app: AppState
  private let fill = NSView()
  private var glass: NSView?
  private var observation: TwinObservation?

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    fill.wantsLayer = true
    observation = TwinObservation(read: { [weak self] in self?.readInputs() }, changed: { [weak self] _ in
      self?.needsLayout = true
    })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  private var cornerRadius: CGFloat = 16
  private static let bare = ProcessInfo.processInfo.environment["DEW_TWIN_BARE"] == "1"

  func update(windowCornerRadius: CGFloat) {
    cornerRadius = windowCornerRadius
    needsLayout = true
  }

  private func readInputs() {
    let palette = app.palette
    _ = palette.glassFrame
    _ = palette.background
    _ = palette.incognito
    _ = palette.frameGradient
    _ = palette.frameGrain
    _ = palette.frameGlassBoost
  }

  override func layout() {
    super.layout()
    let palette = app.palette
    if palette.frameGradient != nil || palette.frameGrain > 0 { TwinStub.notBuilt("Custom theme frame gradient and grain") }
    let dark = ColorMath.isDark(effectiveAppearance)
    if palette.glassFrame, !Self.bare, #available(macOS 26, *) {
      let glassView: NSGlassEffectView
      if let existing = glass as? NSGlassEffectView {
        glassView = existing
      } else {
        glass?.removeFromSuperview()
        fill.removeFromSuperview()
        glassView = NSGlassEffectView()
        glassView.contentView = fill
        addSubview(glassView)
        glass = glassView
      }
      glassView.frame = bounds
      glassView.cornerRadius = cornerRadius
      fill.frame = glassView.bounds
      fill.layer?.cornerRadius = cornerRadius
      fill.layer?.cornerCurve = WindowCorners.layerCurve
      fill.layer?.backgroundColor = palette.background.cgColor(in: effectiveAppearance)
      fill.alphaValue = palette.frameGlassFillOpacity(dark: dark)
    } else {
      if glass != nil {
        glass?.removeFromSuperview()
        glass = nil
      }
      if fill.superview !== self { addSubview(fill) }
      fill.frame = bounds
      fill.layer?.cornerRadius = 0
      fill.layer?.backgroundColor = palette.background.cgColor(in: effectiveAppearance)
      fill.alphaValue = 1
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }
}
