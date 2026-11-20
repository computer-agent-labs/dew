import AppKit
import DewCore
import Foundation

/// Today's Tidy broom as SwiftUI draws it. `DewImage.symbol(.tidyBroom).resizable().renderingMode(.template)
/// .foregroundStyle(ink).frame(width: 15, height: 15)` is, on screen, one plain layer: its contents SwiftUI's own 8-bit
/// raster of the SVG (the coverage), tinted by the ink, the button's opacity on that layer itself (a disabled plain button's
/// template image at half, times the button's 0.45: 0.225), not on a group. AppKit's raster of the SVG isn't SwiftUI's,
/// nor is `ImageRenderer`'s (19 routes tried, none exact), so the twin carries SwiftUI's rasters, made at build time,
/// as a table per macOS major: `TwinBroomRaster-<major>.txt`. An asset, size or
/// scale the table doesn't carry returns nil and the caller draws the broom as before.
///
/// The tint: SwiftUI's is a multiply colour on the layer, which has no public form. The closest public one (harness,
/// 26.6.2: within 1 level at every grey, 0-27 pixels of 80): the ink's own colour at full alpha under the coverage as the
/// contents, the button's opacity on that layer, and the ink's alpha on the layer above it (`apply`).
@MainActor
enum TwinBroomRaster {
  /// The running macOS major's table, if the app carries one.
  static let tableName: String? = {
    let name = "TwinBroomRaster-\(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)"
    return Bundle.main.url(forResource: name, withExtension: "txt") == nil ? nil : name
  }()

  /// "asset\tpoints\tscale" → width, height and the packed coverage, read the first time a raster is asked for.
  private static let entries: [String: (width: Int, height: Int, packed: Substring)] = {
    guard let tableName, let url = Bundle.main.url(forResource: tableName, withExtension: "txt"),
          let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
    var out: [String: (width: Int, height: Int, packed: Substring)] = [:]
    for line in text.split(separator: "\n") where !line.hasPrefix("#") {
      let f = line.split(separator: "\t")
      guard f.count == 6, let points = Double(f[1]), let scale = Double(f[2]), let width = Int(f[3]), let height = Int(f[4]) else { continue }
      out[key(String(f[0]), CGFloat(points), CGFloat(scale))] = (width, height, f[5])
    }
    return out
  }()

  private static func key(_ asset: String, _ points: CGFloat, _ scale: CGFloat) -> String {
    "\(asset)\t\(String(format: "%.3f", Double(points)))\t\(String(format: "%.3f", Double(scale)))"
  }

  private static var coverages: [String: (width: Int, height: Int, alpha: [UInt8])] = [:]

  /// SwiftUI's coverage of `asset` drawn `points` square at `scale`, rows from the top; nil when the table lacks it.
  static func coverage(_ asset: String, points: CGFloat, scale: CGFloat) -> (width: Int, height: Int, alpha: [UInt8])? {
    let k = key(asset, points, scale)
    if let made = coverages[k] { return made }
    guard let entry = entries[k], let packed = Data(base64Encoded: String(entry.packed)),
          let raw = try? (packed as NSData).decompressed(using: .zlib) as Data, raw.count == entry.width * entry.height else { return nil }
    let made = (entry.width, entry.height, [UInt8](raw))
    coverages[k] = made
    return made
  }

  /// The coverage in `ink`'s colour at full alpha (premultiplied by the coverage): the contents of the tinted layer.
  static func image(_ asset: String, points: CGFloat, scale: CGFloat, ink: CGColor) -> CGImage? {
    guard let coverage = coverage(asset, points: points, scale: scale), let space = CGColorSpace(name: CGColorSpace.sRGB),
          let srgb = ink.converted(to: space, intent: .defaultIntent, options: nil), let c = srgb.components, c.count >= 3 else { return nil }
    let channel = (0..<3).map { Int((min(max(c[$0], 0), 1) * 255).rounded()) }
    var rgba = [UInt8](repeating: 0, count: coverage.alpha.count * 4)
    for (i, a) in coverage.alpha.enumerated() {
      let alpha = Int(a)
      for j in 0..<3 { rgba[i * 4 + j] = UInt8((channel[j] * alpha + 127) / 255) }
      rgba[i * 4 + 3] = a
    }
    return rgba.withUnsafeMutableBytes { bytes -> CGImage? in
      CGContext(data: bytes.baseAddress, width: coverage.width, height: coverage.height, bitsPerComponent: 8, bytesPerRow: coverage.width * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
    }
  }

  /// Draws `asset` on `layer` (a sublayer `inner` of it carrying the picture) as today's layer shows it, tinted `ink` and
  /// at `opacity` (the button's, on the picture's layer itself): the ink's alpha goes on `layer`. False when the table
  /// doesn't carry it (the caller draws it as before).
  @discardableResult
  static func apply(_ asset: String, points: CGFloat, scale: CGFloat, ink: NSColor, appearance: NSAppearance, opacity: Float,
                    to layer: CALayer, inner: CALayer) -> Bool {
    let color = ink.cgColor(in: appearance)
    guard let image = image(asset, points: points, scale: scale, ink: color) else { return false }
    layer.contents = nil
    layer.opacity = Float(color.alpha)
    if inner.superlayer !== layer { layer.addSublayer(inner) }
    inner.isHidden = false
    inner.frame = layer.bounds
    inner.contents = image
    inner.contentsScale = scale
    inner.contentsGravity = .resize
    inner.opacity = opacity
    return true
  }

  /// Back to a plain picture on `layer` (the table lacks the broom).
  static func leave(_ layer: CALayer, inner: CALayer) {
    inner.isHidden = true
    inner.contents = nil
    layer.opacity = 1
  }
}
