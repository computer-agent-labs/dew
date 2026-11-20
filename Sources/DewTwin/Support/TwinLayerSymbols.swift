import CoreGraphics
import Foundation

/// Today's `LayerSymbol` masks (Sources/DewApp/Shell/LayerSymbol.swift: the top bar's focus-mode glyph is a layer filled
/// with the ink under a mask, `ImageRenderer` over `Image(systemName:).font(font)` at the window's scale times the hover's
/// 1.2), made at build time through public API and carried as a table per macOS
/// major, `TwinLayerSymbols-<major>.txt`. The twin can't link SwiftUI, and AppKit's symbol image isn't
/// `ImageRenderer`'s bitmap, so the table holds today's own masks; a symbol, font or scale it doesn't carry returns nil
/// and the caller draws the symbol as before.
enum TwinLayerSymbols {
  /// The running macOS major's table, if the app carries one.
  static let tableName: String? = {
    let name = "TwinLayerSymbols-\(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)"
    return Bundle.main.url(forResource: name, withExtension: "txt") == nil ? nil : name
  }()

  /// "name\tfont\tscale" → width, height and the packed alpha, read the first time a mask is asked for.
  private static let entries: [String: (width: Int, height: Int, packed: Substring)] = {
    guard let tableName, let url = Bundle.main.url(forResource: tableName, withExtension: "txt"),
          let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
    var out: [String: (width: Int, height: Int, packed: Substring)] = [:]
    for line in text.split(separator: "\n") where !line.hasPrefix("#") {
      let f = line.split(separator: "\t")
      guard f.count == 6, let scale = Double(f[2]), let width = Int(f[3]), let height = Int(f[4]) else { continue }
      out[key(String(f[0]), String(f[1]), CGFloat(scale))] = (width, height, f[5])
    }
    return out
  }()

  private static func key(_ name: String, _ font: String, _ scale: CGFloat) -> String {
    "\(name)\t\(font)\t\(String(format: "%.3f", Double(scale)))"
  }

  private static let lock = NSLock()
  nonisolated(unsafe) private static var made: [String: CGImage] = [:]

  /// The mask of `name` in `font` (`system16`: `.system(size: Metrics.topBarSymbolSize)`) at `scale` (the window's scale
  /// times the detail scale): black with today's alpha, rows from the top. Nil when the table doesn't carry it.
  static func mask(_ name: String, font: String, scale: CGFloat) -> CGImage? {
    let k = key(name, font, scale)
    lock.lock()
    defer { lock.unlock() }
    if let image = made[k] { return image }
    guard let entry = entries[k], let packed = Data(base64Encoded: String(entry.packed)),
          let raw = try? (packed as NSData).decompressed(using: .zlib) as Data, raw.count == entry.width * entry.height else { return nil }
    var rgba = [UInt8](repeating: 0, count: raw.count * 4)
    for (i, a) in raw.enumerated() { rgba[i * 4 + 3] = a }
    let image = rgba.withUnsafeMutableBytes { bytes -> CGImage? in
      guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(data: bytes.baseAddress, width: entry.width, height: entry.height, bitsPerComponent: 8,
                                    bytesPerRow: entry.width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return nil }
      return context.makeImage()
    }
    if let image { made[k] = image }
    return image
  }
}
