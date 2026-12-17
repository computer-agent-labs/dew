import AppKit

/// Shared bounded cache of CPU-saturated favicon images (`Favicon.setSaturation`): pooled rows recycled during
/// scrolling or workspace switches, and multiple tabs sharing one `NSImage`, hit the same saturated `CGImage` instead
/// of re-running the per-pixel Rec. 709 pass on the main thread.
///
/// `NSImage` entries hold only a weak reference to their source image and verify pointer identity (`===`) on lookup,
/// so the cache never retains dead icons and recycled `ObjectIdentifier` addresses can never collide with stale pixels.
@MainActor
public final class FaviconSaturationCache {
  public static let shared = FaviconSaturationCache(imageLimit: 256, keyedLimit: 64)

  private struct ImageKey: Hashable {
    let id: ObjectIdentifier
    let slotPixels: CGFloat
    let saturation: Float
  }

  private final class ImageEntry {
    weak var source: NSImage?
    let result: CGImage?
    var tick: UInt64

    init(source: NSImage, result: CGImage?, tick: UInt64) {
      self.source = source
      self.result = result
      self.tick = tick
    }
  }

  private struct StringKey: Hashable {
    let key: String
    let scale: CGFloat
    let saturation: Float
  }

  private struct KeyedEntry {
    let result: CGImage?
    var tick: UInt64
  }

  public let imageLimit: Int
  public let keyedLimit: Int
  private var imageEntries: [ImageKey: ImageEntry] = [:]
  private var keyedEntries: [StringKey: KeyedEntry] = [:]
  private var clock: UInt64 = 0

  public init(imageLimit: Int = 256, keyedLimit: Int = 64) {
    self.imageLimit = max(1, imageLimit)
    self.keyedLimit = max(1, keyedLimit)
  }

  public var imageCount: Int { imageEntries.count }
  public var keyedCount: Int { keyedEntries.count }

  public func removeAll() {
    imageEntries.removeAll()
    keyedEntries.removeAll()
  }

  /// Removes entries whose weak `NSImage` source has already deallocated.
  public func pruneDeadImages() {
    imageEntries = imageEntries.filter { $0.value.source != nil }
  }

  /// Returns `source` saturated by `saturation` for a slot of `slotPixels × slotPixels` pixels, computing and caching
  /// on a miss.
  public func saturated(_ source: NSImage, slotPixels: CGFloat, saturation: CGFloat) -> CGImage? {
    guard slotPixels.isFinite, saturation.isFinite else { return nil }
    let key = ImageKey(id: ObjectIdentifier(source), slotPixels: Self.normalizeZero(slotPixels),
                       saturation: Self.normalizeZero(Float(saturation)))
    if let entry = imageEntries[key], entry.source === source {
      clock &+= 1
      entry.tick = clock
      return entry.result
    }
    let picture = Self.sourceCGImage(source, slotPixels: slotPixels)
    let result = picture.flatMap { Self.saturate($0, by: saturation) }
    if imageEntries.count >= imageLimit, imageEntries[key] == nil {
      pruneDeadImages()
      if imageEntries.count >= imageLimit,
         let oldest = imageEntries.min(by: { $0.value.tick < $1.value.tick })?.key {
        imageEntries.removeValue(forKey: oldest)
      }
    }
    clock &+= 1
    imageEntries[key] = ImageEntry(source: source, result: result, tick: clock)
    return result
  }

  /// Returns `make()`'s picture saturated by `saturation`, cached under `(key, scale, saturation)`.
  public func saturated(key: String, scale: CGFloat, saturation: CGFloat, make: () -> CGImage?) -> CGImage? {
    guard scale.isFinite, saturation.isFinite else { return nil }
    let cacheKey = StringKey(key: key, scale: Self.normalizeZero(scale),
                             saturation: Self.normalizeZero(Float(saturation)))
    if var entry = keyedEntries[cacheKey] {
      clock &+= 1
      entry.tick = clock
      keyedEntries[cacheKey] = entry
      return entry.result
    }
    let result = make().flatMap { Self.saturate($0, by: saturation) }
    if keyedEntries.count >= keyedLimit,
       let oldest = keyedEntries.min(by: { $0.value.tick < $1.value.tick })?.key {
      keyedEntries.removeValue(forKey: oldest)
    }
    clock &+= 1
    keyedEntries[cacheKey] = KeyedEntry(result: result, tick: clock)
    return result
  }

  private nonisolated static func normalizeZero(_ value: CGFloat) -> CGFloat {
    value == 0 ? 0 : value
  }

  private nonisolated static func normalizeZero(_ value: Float) -> Float {
    value == 0 ? 0 : value
  }

  /// The representation `source` draws for a `slotPixels × slotPixels` slot, at its own pixels: the layer scales it to
  /// the slot (a 16-pixel globe drawn down to 15 pixels on the CPU first was up to 14 levels off).
  private static func sourceCGImage(_ source: NSImage, slotPixels: CGFloat) -> CGImage? {
    var rect = CGRect(x: 0, y: 0, width: slotPixels, height: slotPixels)
    if let rep = source.bestRepresentation(for: rect, context: nil, hints: nil) as? NSBitmapImageRep, let own = rep.cgImage {
      return own
    }
    return source.cgImage(forProposedRect: &rect, context: nil, hints: nil)
  }

  /// SwiftUI's `.saturation(amount)`, on the CPU (no Core Image at launch: its setup was most of the first layout's
  /// card shadow), at the picture's own pixels: each pixel mixed with its gray (Rec. 709 luma) by `amount` on its
  /// sRGB-encoded values, clamped. Not in linear light: measured, linear
  /// light was up to 50 levels off the reference capture on a colorful icon, the encoded values 1.
  public nonisolated static func saturate(_ picture: CGImage, by amount: CGFloat) -> CGImage? {
    let width = picture.width, height = picture.height
    guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    return pixels.withUnsafeMutableBytes { bytes -> CGImage? in
      guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
      context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
      let s = Float(amount)
      let p = bytes.bindMemory(to: UInt8.self)
      for i in stride(from: 0, to: width * height * 4, by: 4) {
        let a = Float(p[i + 3]) / 255
        guard a > 0 else { continue }
        let r = min(1, Float(p[i]) / 255 / a), g = min(1, Float(p[i + 1]) / 255 / a), b = min(1, Float(p[i + 2]) / 255 / a)
        let luma = 0.2125 * r + 0.7154 * g + 0.0721 * b
        p[i] = UInt8((max(0, min(1, luma + s * (r - luma))) * a * 255).rounded())
        p[i + 1] = UInt8((max(0, min(1, luma + s * (g - luma))) * a * 255).rounded())
        p[i + 2] = UInt8((max(0, min(1, luma + s * (b - luma))) * a * 255).rounded())
      }
      return context.makeImage()
    }
  }
}
