import AppKit
import CoreImage
import DewCore

// Group 3's frosted surfaces from before macOS 26, where today's draws them: the password and address
// suggestion lists' accent panel (Passwords/Views/OldGlassPanel.swift's `OnboardingGlassPanel`) and the "New extension!"
// popover's blur (Modals/Design/CommandSurfaces.swift's `GlassPanelSurface(blendingMode: .behindWindow)`). From macOS 26
// both use Liquid Glass instead.

/// `GlassEffectNSView`: the system's full-screen-UI material, its backdrop blurred `blurRadius` (no other backdrop
/// filters), its tone a light grey at 30 % in lighten blend (or none), nothing else of the material's.
@MainActor
final class TwinG3GlassEffectView: NSVisualEffectView {
  var toned = true
  var blurRadius: CGFloat = 30

  init(blendingMode: NSVisualEffectView.BlendingMode, toned: Bool, blurRadius: CGFloat) {
    super.init(frame: .zero)
    self.toned = toned
    self.blurRadius = blurRadius
    material = .fullScreenUI
    self.blendingMode = blendingMode
    state = .active
    isEmphasized = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func updateLayer() {
    super.updateLayer()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    guard let activeLayer = layer?.sublayers?.first, activeLayer.name?.hasPrefix("kCUIVariant") == true else { return }
    for sublayer in activeLayer.sublayers ?? [] {
      switch sublayer.name {
      case "backdrop":
        for filter in sublayer.filters ?? [] {
          let object = filter as AnyObject
          if object.value(forKey: "name") as? String == "gaussianBlur" {
            object.setValue(blurRadius, forKey: "inputRadius")
          } else {
            sublayer.filters?.removeAll { ($0 as AnyObject).isEqual(object) }
          }
        }
      case "tone":
        guard toned else { activeLayer.sublayers?.removeAll { $0.name == "tone" }; continue }
        sublayer.compositingFilter = CIFilter(name: "lightenBlendMode")
        sublayer.backgroundColor = CGColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 0.3)
      default:
        activeLayer.sublayers?.removeAll { $0.name == sublayer.name }
      }
    }
  }
}

/// `OnboardingGlassPanel(overrideBackground:)`: the colour from 60 % at the bottom to 90 % at the top (all of it at 60 %
/// with Magic), the full-screen-UI material in the window (saturated 1.8×), and the specular glass gradient at 33 %.
@MainActor
final class TwinG3OnboardingGlassPanel: NSView {
  private let app: AppState
  var background: NSColor { didSet { needsLayout = true } }
  private let wash = TwinStillGradientLayer()
  /// The material, in a plain view that carries the saturation (a filter on the material's own layer could leave its
  /// backdrop nothing to sample).
  private let saturated = NSView()
  private let effect = NSVisualEffectView()
  private let shine = TwinStillGradientLayer()

  init(app: AppState, background: NSColor) {
    self.app = app
    self.background = background
    super.init(frame: .zero)
    wantsLayer = true
    layer?.addSublayer(wash)
    effect.material = .fullScreenUI
    effect.blendingMode = .withinWindow
    effect.state = .active
    // `.saturation(1.8)` on the material.
    saturated.wantsLayer = true
    saturated.layerUsesCoreImageFilters = true
    if let filter = CIFilter(name: "CIColorControls") {
      filter.setValue(1.8, forKey: kCIInputSaturationKey)
      saturated.layer?.filters = [filter]
    }
    saturated.addSubview(effect)
    addSubview(saturated)
    // `OnboardingGlass.gradient`: white at 30 %, 1 %, 1 %, 10 % (0, 0.4, 0.6, 1), from (0.1, 0) to (0.25, 1.25); at 33 %.
    shine.colors = [0.3, 0.01, 0.01, 0.1].map { NSColor.white.withAlphaComponent($0).cgColor }
    shine.locations = [0, 0.4, 0.6, 1]
    shine.startPoint = CGPoint(x: 0.1, y: 0)
    shine.endPoint = CGPoint(x: 0.25, y: 1.25)
    shine.opacity = 0.33
    shine.zPosition = 2
    layer?.addSublayer(shine)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    wash.frame = bounds
    // `LinearGradient(colors: [60 %, 90 %], startPoint: .bottom, endPoint: .top)`, top-down here.
    wash.colors = [background.opacity(0.9).cgColor(in: appearance), background.opacity(0.6).cgColor(in: appearance)]
    wash.startPoint = CGPoint(x: 0.5, y: 0)
    wash.endPoint = CGPoint(x: 0.5, y: 1)
    wash.opacity = app.palette.setting == .magic ? 0.6 : 1
    saturated.frame = bounds
    effect.frame = saturated.bounds
    shine.frame = bounds
  }
}

/// `GlassPanelSurface(blendingMode: .behindWindow)`: the desktop behind the window blurred 30 with the grey tone, then the
/// background colour over it: in luminosity (at 60-80 %, more at the extremes) when it's near white or black and hardly
/// saturated, else at 40 % in hard light and 30 % in colour.
@MainActor
final class TwinG3GlassPanelSurface: NSView {
  private let app: AppState
  private let effect = TwinG3GlassEffectView(blendingMode: .behindWindow, toned: true, blurRadius: 30)
  private let luminosity = TwinStillLayer()
  private let hardLight = TwinStillLayer()
  private let colour = TwinStillLayer()

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(effect)
    luminosity.compositingFilter = "luminosityBlendMode"
    hardLight.compositingFilter = "hardLightBlendMode"
    colour.compositingFilter = "colorBlendMode"
    for tint in [luminosity, hardLight, colour] {
      tint.zPosition = 2
      layer?.addSublayer(tint)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  /// `luminosityOpacity`: only for a near-white or near-black background that's hardly saturated.
  static func luminosityOpacity(_ background: NSColor, appearance: NSAppearance) -> Double? {
    let hpluv = background.rgba(for: appearance).hpluv
    guard hpluv.pastelSaturation < 100, hpluv.lightness < 15 || hpluv.lightness > 90 else { return nil }
    return 0.6 + (0.8 - 0.6) * pow(abs((2 * hpluv.lightness / 100) - 1), 0.5)
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let background = app.palette.background
    effect.frame = bounds
    for tint in [luminosity, hardLight, colour] { tint.frame = bounds }
    if let opacity = Self.luminosityOpacity(background, appearance: appearance) {
      luminosity.isHidden = false
      luminosity.backgroundColor = background.opacity(opacity).cgColor(in: appearance)
      hardLight.isHidden = true
      colour.isHidden = true
    } else {
      luminosity.isHidden = true
      hardLight.isHidden = false
      colour.isHidden = false
      hardLight.backgroundColor = background.opacity(0.4).cgColor(in: appearance)
      colour.backgroundColor = background.opacity(0.3).cgColor(in: appearance)
    }
  }
}
