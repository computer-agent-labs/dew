import CoreGraphics
import Foundation
import CoreImage
import Metal

/// Key-color extraction for wallpapers and favicons: Lanczos downscale to fit 200pt, then `CIKMeans` (3 passes,
/// non-perceptual). Rendered components are read raw into the theme maths.
/// Synchronous and CPU/GPU bound: call off the main actor (the first read of a new image takes 11 to 25 ms, on the GPU
/// or not). The Core Image context is shared and kept for the app's life (`SharedContexts`): `CIContext` is
/// thread-safe, and making one (and its Metal device) cost far more than the extraction itself.
public enum KeyColorExtraction {
  /// `keyColors`' context (Display P3 working/output space, on the GPU Dew draws on, `MetalDevice.preferred`, when there
  /// is one), shared between calls.
  static let shared = SharedContexts {
    guard let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) else { return nil }
    let options: [CIContextOption: Any] = [.workingColorSpace: colorSpace, .outputColorSpace: colorSpace]
    return MetalDevice.preferred.map { CIContext(mtlDevice: $0, options: options) } ?? CIContext(options: options)
  }

  /// Makes the shared context and runs one tiny read through it, at the readers' utility priority (a read waiting on its
  /// lock meanwhile doesn't wait on a throttled thread), so the first favicon's read isn't cold (making the context and
  /// its first render: 50 to 110 ms). Once, shortly after launch.
  public static func warmUp() {
    DispatchQueue.global(qos: .utility).async {
      guard let tiny = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return }
      tiny.setFillColor(red: 1, green: 0.4, blue: 0, alpha: 1)
      tiny.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
      guard let image = tiny.makeImage() else { return }
      _ = colors(of: image, precision: .low)
    }
  }

  /// Lets the shared context go when macOS says memory is critically short (if no read is using it); the next read
  /// makes it again. It waits for a read or the context being made (up to about 110 ms): never on the main thread.
  public static func releaseForMemoryPressure() { shared.release() }

  /// The key-colors context, made on first use and kept for the app's life. On macOS 27 the first Core Image context to
  /// render in the process sets up a heap of about 155 MB that lives while any context does, and Dew's glass pictures
  /// hold their own contexts for the app's life, so letting this one go saved little and cost a cold rebuild at the
  /// next read. Let go only on critical memory pressure (`release()`). Thread-safe: callers run on any thread, at the
  /// same time; a call that finds no context waits while one is made.
  final class SharedContexts: @unchecked Sendable {
    private let lock = NSLock()
    private let make: () -> CIContext?
    private var context: CIContext?
    private var held = false
    private var inUse = 0
    private var madeCount = 0
    /// How many times the context was made (tests).
    var made: Int { lock.withLock { madeCount } }
    /// Whether the context is held now (tests).
    var isHeld: Bool { lock.withLock { held } }

    init(make: @escaping () -> CIContext?) {
      self.make = make
    }

    /// Runs `body` with the context, making it first if there is none.
    func use<T>(_ body: (_ keyColors: CIContext?) -> T) -> T {
      let context: CIContext? = lock.withLock {
        inUse += 1
        if !held {
          self.context = make()
          held = true
          madeCount += 1
        }
        return self.context
      }
      defer { lock.withLock { inUse -= 1 } }
      return body(context)
    }

    /// Lets the context go unless a call is using it; the next call makes it again.
    func release() {
      let context: CIContext? = lock.withLock {
        guard inUse == 0, held else { return nil }
        defer {
          self.context = nil
          held = false
        }
        return self.context
      }
      _ = context   // released here, outside the lock
    }
  }

  /// Where the Core Image work runs.
  public enum Renderer: Sendable {
    /// The shared context (GPU when available): fast for repeated small inputs such as favicons; kept for the app's
    /// life (`SharedContexts`).
    case shared
    /// Software contexts created for the call and released with it, so no GPU resources or caches outlive it (one-off
    /// extractions from large images such as the new-page wallpaper: the shared Metal contexts kept ~360 MB after one
    /// 3024² input). Same filters and options, same colors.
    case scopedSoftware
  }

  /// Number of k-means clusters.
  public enum Precision: Int, Sendable {
    /// Wallpapers.
    case high = 10
    /// Favicons.
    case low = 5
  }

  /// Wallpaper / favicon colors: `accent` (most colorful, adjusted), `neutral` light/dark (best background candidates,
  /// rounded) and `mid`. `average` stays nil: nothing reads it.
  public static func colors(of image: CGImage, precision: Precision = .high, adjustAccent: Bool = true, targetSaturation: Double = ColorMath.defaultColorfulTargetSaturation,
                            renderer: Renderer = .shared) -> WallpaperColors {
    let extracted = renderer == .shared
      ? shared.use { keyColors(of: image, count: precision.rawValue, context: $0) }
      : keyColors(of: image, count: precision.rawValue, context: softwareKeyColorsContext())
    return colors(from: extracted, adjustAccent: adjustAccent, targetSaturation: targetSaturation)
  }

  private static func colors(from extracted: [RGBA]?, adjustAccent: Bool, targetSaturation: Double) -> WallpaperColors {
    var result = WallpaperColors()
    guard let extracted, !extracted.isEmpty else { return result }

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

  /// `NSImage.extractKeyNSColors(number:rounded:)`: `count` k-means cluster colors.
  public static func keyColors(of image: CGImage, count: Int, rounded: Bool = false) -> [RGBA]? {
    shared.use { self.keyColors(of: image, count: count, rounded: rounded, context: $0) }
  }

  private static func keyColors(of image: CGImage, count: Int, rounded: Bool = false, context: CIContext?) -> [RGBA]? {
    guard count > 0 else { return [] }
    guard let input = downscaled(CIImage(cgImage: image)),
          let filter = CIFilter(name: "CIKMeans") else { return nil }
    filter.setValue(input, forKey: kCIInputImageKey)
    filter.setValue(count, forKey: "inputCount")
    filter.setValue(CIVector(cgRect: input.extent), forKey: kCIInputExtentKey)
    filter.setValue(3, forKey: "inputPasses")
    filter.setValue(false, forKey: "inputPerceptual")
    guard let raw = filter.outputImage, let context else { return nil }
    let output = raw.settingAlphaOne(in: raw.extent)

    var bitmap = [UInt8](repeating: 0, count: count * 4)
    context.render(output, toBitmap: &bitmap, rowBytes: count * 4, bounds: CGRect(x: 0, y: 0, width: count, height: 1),
                   format: .RGBA8, colorSpace: nil)
    var colors: [RGBA] = []
    colors.reserveCapacity(count)
    for index in 0..<count {
      let base = index * 4
      let color = RGBA(r: Double(bitmap[base]) / 255, g: Double(bitmap[base + 1]) / 255,
                       b: Double(bitmap[base + 2]) / 255, a: Double(bitmap[base + 3]) / 255)
      colors.append(rounded ? color.roundedToHPLuv() : color)
    }
    return colors
  }

  /// The shared key-colors context's options on the software renderer.
  private static func softwareKeyColorsContext() -> CIContext? {
    guard let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) else { return nil }
    return CIContext(options: [.workingColorSpace: colorSpace, .outputColorSpace: colorSpace, .useSoftwareRenderer: true, .cacheIntermediates: false])
  }

  private static func downscaled(_ image: CIImage) -> CIImage? {
    let width = image.extent.width, height = image.extent.height
    guard width > 0, height > 0 else { return nil }
    let scale = min(200 / width, 200 / height)
    if scale >= 1.0 { return image }
    guard let scaleFilter = CIFilter(name: "CILanczosScaleTransform") else { return nil }
    scaleFilter.setValue(image, forKey: kCIInputImageKey)
    scaleFilter.setValue(scale, forKey: kCIInputScaleKey)
    scaleFilter.setValue(1.0, forKey: kCIInputAspectRatioKey)
    return scaleFilter.outputImage
  }
}
