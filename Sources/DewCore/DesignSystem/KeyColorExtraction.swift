import CoreGraphics
import CoreImage
import Metal

/// Key-colour extraction for wallpapers and favicons: Lanczos downscale to fit 200pt, `CIKMeans` (3 passes,
/// non-perceptual), `CIAreaAverage`. Rendered components are read raw into the theme maths.
/// Synchronous and CPU/GPU bound: call off the main actor. The Core Image contexts are created once and shared
/// (`CIContext` is thread-safe; creating one — and its Metal device — per call cost more than the extraction itself).
public enum KeyColorExtraction {
  /// `averageColor`'s context (no colour management).
  private nonisolated(unsafe) static let averageContext = CIContext(options: [.workingColorSpace: NSNull()])
  /// `keyColors`' context: Display P3 working/output space, on the system Metal device when there is one.
  private nonisolated(unsafe) static let keyColorsContext: CIContext? = {
    guard let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) else { return nil }
    let options: [CIContextOption: Any] = [.workingColorSpace: colorSpace, .outputColorSpace: colorSpace]
    return MTLCreateSystemDefaultDevice().map { CIContext(mtlDevice: $0, options: options) } ?? CIContext(options: options)
  }()

  /// Where the Core Image work runs.
  public enum Renderer: Sendable {
    /// The shared contexts (GPU when available): fast for repeated small inputs such as favicons; they keep caches.
    case shared
    /// Software contexts created for the call and released with it, so no GPU resources or caches outlive it (one-off
    /// extractions from large images such as the new-page wallpaper: the shared Metal contexts kept ~360 MB after one
    /// 3024² input). Same filters and options, same colours.
    case scopedSoftware
  }

  /// Number of k-means clusters.
  public enum Precision: Int, Sendable {
    /// Wallpapers.
    case high = 10
    /// Favicons.
    case low = 5
  }

  /// Wallpaper / favicon colours: `average` (rounded), `accent` (most colourful, adjusted),
  /// `neutral` light/dark (best background candidates, rounded) and `mid`.
  public static func colors(of image: CGImage, precision: Precision = .high, adjustAccent: Bool = true, targetSaturation: Double = ColorMath.defaultColorfulTargetSaturation,
                            renderer: Renderer = .shared) -> WallpaperColors {
    var result = WallpaperColors()
    let contexts = renderer == .shared ? (averageContext, keyColorsContext) : (softwareAverageContext(), softwareKeyColorsContext())
    result.average = averageColor(of: image, rounded: true, context: contexts.0)

    guard let extracted = keyColors(of: image, count: precision.rawValue, context: contexts.1), !extracted.isEmpty else { return result }

    var accent = extracted.max { $0.colorfulScore(targetSaturation: targetSaturation) < $1.colorfulScore(targetSaturation: targetSaturation) }
    if adjustAccent, let current = accent {
      let hp = current.hpluv
      if hp.pastelSaturation > 5 && hp.lightness < 98 && hp.lightness > 3 {
        accent = current.withLightness(hp.lightness > 55 && hp.lightness < 65 ? hp.lightness : 65).withSaturation(100)
      }
    }
    result.accent = accent

    func neutral(isDark: Bool) -> RGBA? {
      extracted
        .map { (color: $0, score: $0.backgroundScore(isDark: isDark)) }
        .filter { $0.score < 0.9 }
        .max { $0.score < $1.score }?
        .color
        .roundedToHPLuv()
    }
    // `neutral` only exists when both variants do.
    if let light = neutral(isDark: false), let dark = neutral(isDark: true) {
      result.neutral = light
      result.neutralDark = dark
    }
    result.mid = extracted.count > 4 ? extracted[4] : nil
    return result
  }

  /// `NSImage.averageColor(croppedToTop200:rounded:)`.
  public static func averageColor(of image: CGImage, croppedToTop200: Bool = false, rounded: Bool = false) -> RGBA? {
    averageColor(of: image, croppedToTop200: croppedToTop200, rounded: rounded, context: averageContext)
  }

  private static func averageColor(of image: CGImage, croppedToTop200: Bool = false, rounded: Bool, context: CIContext) -> RGBA? {
    guard var input = downscaled(CIImage(cgImage: image)) else { return nil }
    if croppedToTop200 {
      input = input.cropped(to: CGRect(x: input.extent.origin.x, y: input.extent.height - 200, width: input.extent.width, height: 200))
    }
    let extent = CIVector(x: input.extent.origin.x, y: input.extent.origin.y, z: input.extent.width, w: input.extent.height)
    guard let filter = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: input, kCIInputExtentKey: extent]),
          let output = filter.outputImage else { return nil }

    var bitmap = [UInt8](repeating: 0, count: 4)
    context.render(output, toBitmap: &bitmap, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
    let color = RGBA(bitmap)
    return rounded ? color.roundedToHPLuv() : color
  }

  /// `NSImage.extractKeyNSColors(number:rounded:)`: `count` k-means cluster colours.
  public static func keyColors(of image: CGImage, count: Int, rounded: Bool = false) -> [RGBA]? {
    keyColors(of: image, count: count, rounded: rounded, context: keyColorsContext)
  }

  private static func keyColors(of image: CGImage, count: Int, rounded: Bool = false, context: CIContext?) -> [RGBA]? {
    guard let input = downscaled(CIImage(cgImage: image)),
          let filter = CIFilter(name: "CIKMeans") else { return nil }
    filter.setValue(input, forKey: kCIInputImageKey)
    filter.setValue(count, forKey: "inputCount")
    filter.setValue(CIVector(cgRect: input.extent), forKey: kCIInputExtentKey)
    filter.setValue(3, forKey: "inputPasses")
    filter.setValue(false, forKey: "inputPerceptual")
    guard let raw = filter.outputImage, let context else { return nil }
    let output = raw.settingAlphaOne(in: raw.extent)

    var colors: [RGBA] = []
    for index in 0..<count {
      var bitmap = [UInt8](repeating: 0, count: 4)
      context.render(output, toBitmap: &bitmap, rowBytes: 4, bounds: CGRect(x: index, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
      let color = RGBA(bitmap)
      colors.append(rounded ? color.roundedToHPLuv() : color)
    }
    return colors
  }

  /// `averageContext`'s options on the software renderer.
  private static func softwareAverageContext() -> CIContext {
    CIContext(options: [.workingColorSpace: NSNull(), .useSoftwareRenderer: true, .cacheIntermediates: false])
  }

  /// `keyColorsContext`'s options on the software renderer.
  private static func softwareKeyColorsContext() -> CIContext? {
    guard let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) else { return nil }
    return CIContext(options: [.workingColorSpace: colorSpace, .outputColorSpace: colorSpace, .useSoftwareRenderer: true, .cacheIntermediates: false])
  }

  private static func downscaled(_ image: CIImage) -> CIImage? {
    guard let scaleFilter = CIFilter(name: "CILanczosScaleTransform") else { return nil }
    let scale = min(200 / image.extent.width, 200 / image.extent.height)
    scaleFilter.setValue(image, forKey: kCIInputImageKey)
    scaleFilter.setValue(scale, forKey: kCIInputScaleKey)
    scaleFilter.setValue(1.0, forKey: kCIInputAspectRatioKey)
    return scaleFilter.outputImage
  }
}

private extension RGBA {
  init(_ bitmap: [UInt8]) {
    self.init(r: Double(bitmap[0]) / 255, g: Double(bitmap[1]) / 255, b: Double(bitmap[2]) / 255, a: Double(bitmap[3]) / 255)
  }
}
