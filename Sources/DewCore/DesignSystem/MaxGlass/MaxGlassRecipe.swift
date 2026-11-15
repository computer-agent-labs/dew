#if DEW_MAX_GLASS
import AppKit
import QuartzCore

/// What our glass asks WindowServer to draw, through the private Core Animation classes it uses (`CABackdropLayer`,
/// `CAFilter`; Dew already edits an NSVisualEffectView's backdrop filters, CommandSurfaces.swift).
///
/// Starting values come from Apple's `glassBackground` as SwiftUI sets it on macOS 27.0.1 (probe): blur radius 5
/// at half resolution; the face colour matrix white 0.96 / black 0.4 / saturation 1.2 with a white 20 % fill in light
/// glass, white 1.125 / black 0.08 / saturation 1.3 and a luma cap of 0.35 in dark glass. They are hints for our own
/// chain, not its parameters: the fit against system glass (step edge, colour patches) sets the numbers below.
enum MaxGlassRecipe {
  /// Whether this macOS has the private classes; without them the twin draws Apple's glass (`MaxGlass.mode`).
  static let isSupported: Bool = {
    let ok = NSClassFromString("CABackdropLayer") != nil && filterClass != nil
      && (NSClassFromString("CABackdropLayer") as? NSObject.Type)?.instancesRespond(to: NSSelectorFromString("setWindowServerAware:")) == true
    if !ok { MaxGlass.log("CABackdropLayer/CAFilter missing; this run draws Apple's glass (unsupported)") }
    return ok
  }()

  // MARK: The fitted values

  /// One appearance's glass: a gaussian blur, a colour matrix (each output channel = r, g, b weights + bias), then a
  /// curve per channel (`curves`: a cubic Bézier through 4 values at 0, ⅓, ⅔ and 1, decoded on the test Mac), in the
  /// gamma-encoded values Core Animation filters work in. Fitted against Apple's glass over a 136-colour test pattern
  /// (look-fit runs 2 and 4, a test Mac, macOS 27.0): error after Dew's fill at most 3.4 (light) and
  /// 6.1 (dark, one saturated patch) of 255, mean 0.5 and 1.3. The wallpaper glass uses `MaxGlassColour`'s finer fit.
  struct Face: Sendable {
    /// The gaussian's sigma, in points (`gaussianBlur`'s `inputRadius` is in the layer's points, whatever its scale).
    var blurRadius: Double
    var matrix: [[Double]]
    var curves: [[Double]]
  }
  static let lightFace = Face(blurRadius: MaxGlassColour.lightBlur,
                              matrix: [[0.7083, -0.29546, -0.03637, 0.5612],
                                      [-0.118, 0.56239, -0.04294, 0.5404],
                                      [-0.09397, -0.29148, 0.75687, 0.49343]],
                              curves: [[0.3011, 0.04512, 0.72309, 1],
                                      [0, 0.35136, 0.66719, 0.99011],
                                      [0.34937, 0, 0.94606, 1]])
  static let darkFace = Face(blurRadius: MaxGlassColour.darkBlur,
                             matrix: [[0.80068, -0.42865, -0.04032, 0.24434],
                                     [-0.08612, 0.45445, -0.02188, 0.22431],
                                     [-0.12461, -0.42291, 0.85843, 0.26498]],
                             curves: [[0.0843, 0.22779, 0.70802, 1],
                                     [0, 0.23351, 1, 0.23482],
                                     [0.09017, 0.17044, 0.7419, 1]])
  /// With Reduce Transparency: no backdrop, this solid colour in its place.
  static func reducedFill(dark: Bool) -> CGColor { dark ? CGColor(gray: 0.17, alpha: 1) : CGColor(gray: 0.93, alpha: 1) }

  // MARK: Layers

  /// A backdrop layer: WindowServer-aware (it sees what's behind the window) unless `windowServerAware` is false, when
  /// it samples only the window's own layers under it, in Dew's process.
  static let noBackdrop = MaxGlass.tests.contains("nobackdrop")

  static func makeBackdrop(windowServerAware: Bool = true) -> CALayer {
    guard isSupported, let type = NSClassFromString("CABackdropLayer") as? CALayer.Type else { return CALayer() }
    let layer = type.init()
    if noBackdrop { layer.setValue(false, forKey: "enabled") }
    layer.setValue(windowServerAware, forKey: "windowServerAware")
    layer.setValue(MaxGlass.scale, forKey: "scale")
    layer.setValue("DewMaxGlass.\(UUID().uuidString)", forKey: "groupName")
    return layer
  }

  static func setEnabled(_ backdrop: CALayer, _ enabled: Bool) {
    // Measuring switch `nobackdrop`: every one of our backdrops off (fills and tones kept), the matched control that says
    // what the backdrops themselves cost in a move (a filter-off control for attribution).
    let enabled = enabled && !noBackdrop
    guard isSupported, (backdrop.value(forKey: "enabled") as? Bool) != enabled else { return }
    backdrop.setValue(enabled, forKey: "enabled")
  }

  /// The colour matrix after the curves, if any: the light frame-size lift in a key window, the dark saturation step in
  /// a window that isn't key (`MaxGlassColour`'s non-key look), none otherwise (one stage fewer).
  static func afterCurves(dark: Bool, key: Bool) -> [[Double]]? {
    switch (dark, key) {
    case (false, true):
      let l = MaxGlassColour.lightLift
      return [[1, 0, 0, l], [0, 1, 0, l], [0, 0, 1, l]]
    case (true, false): return MaxGlassColour.saturationMatrix(MaxGlassColour.nonKeyDarkSaturationLive)
    default: return nil
    }
  }

  /// Our filter chain on `backdrop` and the tone over it, for light or dark glass, in a key window or not.
  static func apply(to backdrop: CALayer, tone: CALayer, dark: Bool, key: Bool = true, reduceTransparency: Bool) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    guard isSupported, !reduceTransparency else {
      backdrop.filters = nil
      tone.backgroundColor = reducedFill(dark: dark)
      return
    }
    let face = dark ? darkFace : lightFace
    if MaxGlass.filter == .apple, let glass = filter("glassBackground") {
      // Calibration arm: Apple's own filter on our layer, its inputs as SwiftUI sets them (scored only if it
      // matches the system's key for key and passes the picture gate).
      glass.setValue(5, forKey: "inputBlurRadius")
      glass.setValue(dark ? 1.125 : 0.96, forKey: "inputFaceColorMatrixWhite")
      glass.setValue(dark ? 0.08 : 0.4, forKey: "inputFaceColorMatrixBlack")
      glass.setValue(dark ? 1.3 : 1.2, forKey: "inputFaceColorMatrixSaturation")
      glass.setValue(dark ? 0.35 : 1, forKey: "inputFaceColorMatrixMaxLuma")
      backdrop.filters = [glass]
      tone.backgroundColor = nil
      return
    }
    var filters: [NSObject] = []
    if let blur = filter("gaussianBlur") {
      blur.setValue(face.blurRadius, forKey: "inputRadius")
      blur.setValue(true, forKey: "inputNormalizeEdges")
      filters.append(blur)
    }
    if let matrix = filter("colorMatrix") {
      matrix.setValue(colorMatrix(face.matrix), forKey: "inputColorMatrix")
      filters.append(matrix)
    }
    if let curves = filter("curves") {
      for (key, values) in zip(["inputRedValues", "inputGreenValues", "inputBlueValues"], face.curves) {
        curves.setValue(values.map { NSNumber(value: $0) }, forKey: key)
      }
      filters.append(curves)
    }
    if let after = afterCurves(dark: dark, key: key), let stage = filter("colorMatrix") {
      // The light lift (key) or the dark non-key saturation, after the curve.
      stage.setValue(colorMatrix(after), forKey: "inputColorMatrix")
      filters.append(stage)
    }
    backdrop.filters = filters
    tone.backgroundColor = nil
  }

  // MARK: Private Core Animation

  private static var filterClass: NSObject.Type? { NSClassFromString("CAFilter") as? NSObject.Type }

  static func filter(_ type: String) -> NSObject? {
    filterClass?.perform(NSSelectorFromString("filterWithType:"), with: type)?.takeUnretainedValue() as? NSObject
  }

  /// A CAColorMatrix (4×5, row-major) from a 3×4 matrix (r, g, b weights and a bias per row); alpha passes through.
  private static func colorMatrix(_ matrix: [[Double]]) -> NSValue {
    var m: [Float] = []
    for row in matrix { m += [Float(row[0]), Float(row[1]), Float(row[2]), 0, Float(row[3])] }
    m += [0, 0, 0, 1, 0]
    return m.withUnsafeBytes { NSValue(bytes: $0.baseAddress!, objCType: "{CAColorMatrix=ffffffffffffffffffff}") }
  }
}

/// Whether a glass takes the key look or the non-key one (`MaxGlassColour`): key in the key window, and in the main
/// window while the app is active (a panel of its own being key keeps it); not key in any other window, or in every
/// window once the app is in the background. Apple's non-key look was measured with the app active and the glass's
/// window neither key nor main.
enum MaxGlassKeyLook {
  static func isKey(windowIsKey: Bool, windowIsMain: Bool, appActive: Bool) -> Bool {
    windowIsKey || (windowIsMain && appActive)
  }

  /// A window's look now (key for a glass not yet in a window).
  @MainActor static func of(_ window: NSWindow?) -> Bool {
    guard let window else { return true }
    return isKey(windowIsKey: window.isKeyWindow, windowIsMain: window.isMainWindow, appActive: NSApp.isActive)
  }

  /// What can change it, for a window (`object:` the window) and for the app (`object:` nil).
  static let windowNotifications: [Notification.Name] = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                                                         NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification]
  static let appNotifications: [Notification.Name] = [NSApplication.didBecomeActiveNotification,
                                                      NSApplication.didResignActiveNotification]
}
#endif
