import AppKit
import QuartzCore
import SwiftUI

/// The twin's stand-ins for the AppKit blur materials Dew uses (`NSVisualEffectView` and SwiftUI's `.regularMaterial`),
/// rebuilt layer for layer on our own backdrop layer from what macOS 27 builds for them (probe on a
/// development Mac): a backdrop with `sdrNormalize`, a gaussian blur and a saturation boost, a fill, and a
/// tone layer blended darken (light) or lighten (dark). Within the window they sample only Dew's own layers, in Dew's
/// process, as the system's do; behind the window, WindowServer samples what's behind.
public enum MaxGlassMaterial: Sendable, Equatable {
  /// `NSVisualEffectView.Material.fullScreenUI`.
  case fullScreenUI
  /// `NSVisualEffectView.Material.popover`.
  case popover
  /// SwiftUI's `.regularMaterial`.
  case regular
  /// Dew's `GlassEffect` (CommandSurfaces.swift): the material's backdrop blur alone at `radius`, with or without its
  /// grey 50 % at 30 % lighten tone.
  case blurOnly(radius: Double, toned: Bool)

  struct Recipe {
    var scale: Double
    var saturation: Double?
    var blurRadius: Double
    /// Saturation before the blur (SwiftUI's material) or after it (AppKit's).
    var saturateFirst = false
    var normalize = true
    var fill: CGColor?
    var tone: CGColor?
    var toneBlend: String?
  }

  func recipe(dark: Bool) -> Recipe {
    func grey(_ v: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: v, green: v, blue: v, alpha: a) }
    let lightFill = CGColor(srgbRed: 0.9646, green: 0.9648, blue: 0.9646, alpha: 1)
    switch self {
    case .fullScreenUI:
      return Recipe(scale: 0.125, saturation: dark ? 1.8 : 1.9, blurRadius: 30,
                    fill: dark ? grey(0.1569, 0.5) : lightFill.copy(alpha: 0.48), tone: dark ? grey(0.095) : grey(0.96),
                    toneBlend: dark ? "lightenBlendMode" : "darkenBlendMode")
    case .popover:
      return Recipe(scale: 0.125, saturation: 2, blurRadius: 30,
                    fill: dark ? grey(0.1569, 0.6) : lightFill.copy(alpha: 0.6), tone: dark ? grey(0.11) : grey(0.945),
                    toneBlend: dark ? "lightenBlendMode" : "darkenBlendMode")
    case .regular:
      return Recipe(scale: 0.25, saturation: 2, blurRadius: 60, saturateFirst: true, normalize: false,
                    fill: dark ? grey(0.1569, 0.6) : lightFill.copy(alpha: 0.6), tone: dark ? grey(0.11) : grey(0.945),
                    toneBlend: dark ? "lightenBlendMode" : "darkenBlendMode")
    case let .blurOnly(radius, toned):
      return Recipe(scale: 0.125, saturation: nil, blurRadius: radius, normalize: false, fill: nil,
                    tone: toned ? grey(0.5, 0.3) : nil, toneBlend: toned ? "lightenBlendMode" : nil)
    }
  }
}

/// An AppKit view drawing a `MaxGlassMaterial`. `behindWindow` samples what's behind the window (WindowServer), else
/// only Dew's own layers under it; fixed when it's made. With Reduce Transparency or on a macOS without the private
/// classes (`MaxGlassRecipe.drawsFlat`) it draws its fill opaque, no backdrop; in the lab's `--dew-glass=offall`, the
/// fill and tone without a backdrop. With Increase Contrast its fill is denser (`MaxGlassRecipe.contrastFill`), as the
/// system's materials go; `blurOnly` has no fill and stays as it is (Dew's blur covers behind a modal, with no text on them).
///
/// Unlike `MaxGlassView`, a `behindWindow` material doesn't follow its window turning opaque over the desktop picture
/// (`MaxGlassView.matchWindowOpacity`): it keeps sampling behind the window. Dormant: the ones made
/// `behindWindow` (`ShellChrome`'s and `GlassEffect`'s, by blending mode) sit in see-through windows today; one put in a
/// main window with wallpaper glass would need it.
public final class MaxGlassMaterialView: NSView {
  public var material: MaxGlassMaterial { didSet { if material != oldValue { apply() } } }
  public let behindWindow: Bool
  /// Its shape (the system views took a mask image for rounded corners; a free path takes a mask layer).
  public var outline: MaxGlassOutline = .rect(radius: 0, continuous: true) { didSet { needsLayout = true } }
  /// Takes no clicks (the Dew Agent report's glass).
  public var passesClicks = false

  private let root = CALayer()
  private let backdrop: CALayer
  private let fill = CALayer()
  private let tone = CALayer()
  /// A free path's cut (`MaxGlassOutline.path`); nil for the corner-radius shapes.
  private var shapeMask: CAShapeLayer?

  public init(material: MaxGlassMaterial, behindWindow: Bool = false) {
    self.material = material
    self.behindWindow = behindWindow
    backdrop = MaxGlassRecipe.makeBackdrop(windowServerAware: behindWindow && !MaxGlass.tests.contains("noaware"))
    super.init(frame: .zero)
    layer = root
    wantsLayer = true
    root.addSublayer(backdrop)
    root.addSublayer(fill)
    root.addSublayer(tone)
    apply()
    // A selector observer: the notification centre drops it when the view goes.
    NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(displayOptionsChanged),
                                                      name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
  }

  @objc private func displayOptionsChanged() { apply() }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

  public override var isFlipped: Bool { true }
  public override func hitTest(_ point: NSPoint) -> NSView? { passesClicks ? nil : super.hitTest(point) }

  /// Under another superview or in another window the layers above may flip otherwise: a free path's cut is laid out
  /// again.
  public override func viewDidMoveToSuperview() {
    super.viewDidMoveToSuperview()
    if case .path = outline { needsLayout = true }
  }

  public override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if case .path = outline { needsLayout = true }
  }

  public override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    apply()
  }

  public override func layout() {
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for layer in [backdrop, fill, tone] { layer.frame = bounds }
    if case let .path(shape) = outline {
      // A free path: cut by a mask (its corner radius alone would draw it as a plain rectangle), the right way up
      // whatever the layers above flip (`MaxGlassOutline.mask`, as `MaxGlassView` cuts it).
      root.cornerRadius = 0
      root.masksToBounds = false
      let mask = shapeMask ?? CAShapeLayer()
      mask.frame = bounds
      mask.path = MaxGlassOutline.mask(shape, in: bounds, for: root)
      if shapeMask == nil { shapeMask = mask; root.mask = mask }
    } else {
      if shapeMask != nil { root.mask = nil; shapeMask = nil }
      let (radius, curve) = outline.corner(in: bounds.size)
      root.cornerRadius = radius
      root.cornerCurve = curve
      root.masksToBounds = radius > 0
    }
    CATransaction.commit()
  }

  private func apply() {
    let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    let recipe = material.recipe(dark: dark)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    fill.backgroundColor = MaxGlass.increasesContrast
      ? MaxGlassRecipe.contrastFill(recipe.fill) : recipe.fill
    tone.backgroundColor = recipe.tone
    tone.compositingFilter = recipe.toneBlend
    // Our flat colour (Reduce Transparency, or a macOS without the private classes): the fill, opaque, no backdrop.
    let flat = MaxGlassRecipe.drawsFlat
    #if DEW_MAX_GLASS_LAB
    let floor = MaxGlass.mode == .offAll   // the lab's all-backdrop floor: the fill and tone, no backdrop
    #else
    let floor = false
    #endif
    guard !flat, !floor else {
      backdrop.filters = nil
      MaxGlassRecipe.setEnabled(backdrop, false)
      // Opaque, so nothing under it reads through; a material without a fill of its own (`blurOnly`) takes the grey.
      if flat { fill.backgroundColor = recipe.fill?.copy(alpha: 1) ?? MaxGlassRecipe.reducedFill(dark: dark) }
      return
    }
    MaxGlassRecipe.setEnabled(backdrop, true)
    backdrop.setValue(recipe.scale, forKey: "scale")
    var filters: [NSObject] = []
    if recipe.normalize, let f = MaxGlassRecipe.filter("sdrNormalize") { filters.append(f) }
    let saturate = recipe.saturation.flatMap { amount in
      MaxGlassRecipe.filter("colorSaturate").map { $0.setValue(amount, forKey: "inputAmount"); return $0 }
    }
    if recipe.saturateFirst, let saturate { filters.append(saturate) }
    if let blur = MaxGlassRecipe.filter("gaussianBlur") {
      blur.setValue(recipe.blurRadius, forKey: "inputRadius")
      blur.setValue(true, forKey: "inputNormalizeEdges")
      filters.append(blur)
    }
    if !recipe.saturateFirst, let saturate { filters.append(saturate) }
    backdrop.filters = filters
  }
}

/// SwiftUI's side of `MaxGlassMaterialView`.
public struct MaxGlassMaterialBackground: NSViewRepresentable {
  public let material: MaxGlassMaterial
  /// Fixed when the view is made (`MaxGlassMaterialView.behindWindow`).
  public let behindWindow: Bool
  public var outline: MaxGlassOutline
  public var passesClicks = false

  public init(_ material: MaxGlassMaterial, behindWindow: Bool = false, outline: MaxGlassOutline, passesClicks: Bool = false) {
    self.material = material
    self.behindWindow = behindWindow
    self.outline = outline
    self.passesClicks = passesClicks
  }

  public func makeNSView(context: Context) -> MaxGlassMaterialView {
    let view = MaxGlassMaterialView(material: material, behindWindow: behindWindow)
    view.outline = outline
    view.passesClicks = passesClicks
    return view
  }

  public func updateNSView(_ view: MaxGlassMaterialView, context: Context) {
    view.material = material
    view.outline = outline
    view.passesClicks = passesClicks
  }
}

public extension View {
  /// Our `.fill(.regularMaterial)` in `shape`; the lab's Apple's arm keeps the system's.
  @ViewBuilder func maxGlassRegularMaterial(in shape: some Shape) -> some View {
    #if DEW_MAX_GLASS_LAB   // APPLE-ARM
    if MaxGlass.drawsOwnMaterials {
      background { MaxGlassMaterialBackground(.regular, outline: MaxGlassOutline(shape)).allowsHitTesting(false) }
    } else {
      background(shape.fill(.regularMaterial))
    }
    #else
    background { MaxGlassMaterialBackground(.regular, outline: MaxGlassOutline(shape)).allowsHitTesting(false) }
    #endif
  }
}
