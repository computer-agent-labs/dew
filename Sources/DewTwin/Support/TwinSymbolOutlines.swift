import AppKit

/// SF Symbols' outlines, for drawing a symbol as SwiftUI does. SwiftUI puts most
/// symbols on screen as a `CAShapeLayer` holding the glyph's outline, and Core Animation rasterises that differently
/// from the bitmap AppKit draws: up to 61 levels apart on the edges. The outline has no public source at run time
/// (AppKit and CoreUI draw symbols into a PDF as an image), so it comes from a table made at build time through public
/// API (SwiftUI's `ImageRenderer` into a PDF, read back with `CGPDFScanner`). There
/// is one table per macOS major, picked at launch: `TwinSymbolOutlines-<major>.txt`.
///
/// Each entry is the outline at 100 pt and its box's left and bottom margins. A symbol at `pointSize` is that outline
/// scaled by pointSize/100 and placed in the symbol's own NSImage: its left a whole number of points plus the scaled
/// left margin, its bottom a whole number plus the scaled bottom margin. The whole numbers are the ones for which Core
/// Graphics filling the placed outline gives AppKit's raster of the symbol (Core Graphics filling SwiftUI's on-screen
/// outline gives AppKit's raster byte for byte), within a level on a few pixels (SwiftUI's own placement carries
/// float rounding, 1.99999 for 2). No placement that close: nil, and the caller keeps the bitmap.
///
/// `DEW_TWIN_SYMBOLS=bitmap` turns it off (today's bitmaps everywhere); `pdfpath`, the default, uses the table. The
/// route is printed once to stderr when the first symbol is drawn.
@MainActor
enum TwinSymbolOutlines {
  enum Route: String { case pdfpath, bitmap }

  static let route: Route = {
    let route = ProcessInfo.processInfo.environment["DEW_TWIN_SYMBOLS"].flatMap(Route.init(rawValue:)) ?? .pdfpath
    let table = route == .pdfpath ? (tableName.map { "\($0).txt" } ?? "none for this macOS") : "-"
    FileHandle.standardError.write(Data("twin symbols: \(route.rawValue) (DEW_TWIN_SYMBOLS; table \(table))\n".utf8))
    return route
  }()

  /// The route and the table it read, for a test's log: "pdfpath, table TwinSymbolOutlines-27.txt, 2,410 entries".
  static var routeNote: String {
    "\(route.rawValue), table \(tableName.map { "\($0).txt, \(lines.count) entries" } ?? "none for this macOS")"
  }

  /// The running macOS major's table, if the app carries one.
  private static let tableName: String? = {
    let name = "TwinSymbolOutlines-\(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)"
    return Bundle.main.url(forResource: name, withExtension: "txt") == nil ? nil : name
  }()

  /// "name\tweight" → the rest of its line: the bundle's table, read the first time a symbol is drawn.
  static var lines: [Substring: Substring] = {
    guard let tableName, let url = Bundle.main.url(forResource: tableName, withExtension: "txt"),
          let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
    return index(text)
  }()

  static func index(_ text: String) -> [Substring: Substring] {
    var out: [Substring: Substring] = [:]
    for line in text.split(separator: "\n") where !line.hasPrefix("#") {
      // name \t weight \t rest
      guard let a = line.firstIndex(of: "\t"), let b = line[line.index(after: a)...].firstIndex(of: "\t") else { continue }
      out[line[..<b]] = line[line.index(after: b)...]
    }
    return out
  }

  struct Entry {
    let fills: Int
    let leftMargin: CGFloat
    let bottomMargin: CGFloat
    /// At 100 pt, y down, its bounds at the origin.
    let outline: CGPath
  }

  private static var entries: [String: Entry?] = [:]

  static func entry(_ name: String, weight: NSFont.Weight) -> Entry? {
    guard let weightName = weightName(weight) else { return nil }
    let key = "\(name)\t\(weightName)"
    if let known = entries[key] { return known }
    let found = lines[Substring(key)].flatMap(parse)
    entries[key] = found
    return found
  }

  /// The table's weight names; nil for a weight between them.
  static func weightName(_ weight: NSFont.Weight) -> String? {
    let names: [(NSFont.Weight, String)] = [(.ultraLight, "ultralight"), (.thin, "thin"), (.light, "light"), (.regular, "regular"),
                                            (.medium, "medium"), (.semibold, "semibold"), (.bold, "bold"), (.heavy, "heavy"), (.black, "black")]
    return names.first { abs($0.0.rawValue - weight.rawValue) < 0.001 }?.1
  }

  /// "fills \t ml \t mb \t M x y L x y C … Z".
  static func parse(_ rest: Substring) -> Entry? {
    let fields = rest.split(separator: "\t", omittingEmptySubsequences: false)
    guard fields.count == 4, let fills = Int(fields[0]), let ml = Double(fields[1]), let mb = Double(fields[2]) else { return nil }
    let path = CGMutablePath()
    var tokens = fields[3].split(separator: " ")[...]
    func next() -> CGFloat? { tokens.popFirst().flatMap { Double($0) }.map { CGFloat($0) } }
    func point() -> CGPoint? { guard let x = next(), let y = next() else { return nil }; return CGPoint(x: x, y: y) }
    while let op = tokens.popFirst() {
      switch op {
      case "M": guard let p = point() else { return nil }; path.move(to: p)
      case "L": guard let p = point() else { return nil }; path.addLine(to: p)
      case "Q": guard let c = point(), let p = point() else { return nil }; path.addQuadCurve(to: p, control: c)
      case "C": guard let c1 = point(), let c2 = point(), let p = point() else { return nil }; path.addCurve(to: p, control1: c1, control2: c2)
      case "Z": path.closeSubpath()
      default: return nil
      }
    }
    return path.isEmpty ? nil : Entry(fills: fills, leftMargin: ml, bottomMargin: mb, outline: path)
  }

  /// Whether SwiftUI draws `Image(systemName:)` at this size and weight as a shape (1x, macOS 26.6.2):
  /// regular weight at 11, 13 and 17 pt is an image layer, and multi-layer symbols are a drawing layer (the table
  /// holds single-layer ones only).
  static func drawsAsShape(pointSize: CGFloat, weight: NSFont.Weight) -> Bool {
    !(abs(weight.rawValue - NSFont.Weight.regular.rawValue) < 0.001 && [11, 13, 17].contains(pointSize))
  }

  private struct PlacedKey: Hashable {
    var name: String
    var pointSize: CGFloat
    var weight: CGFloat
    var scale: CGFloat
  }

  private static var placed: [PlacedKey: CGPath?] = [:]

  /// The outline of `symbol` (`name` at `pointSize` and `weight`, its configuration applied), placed in its image
  /// (points, y down from the image's top-left), when SwiftUI would draw it as a shape and the table has it.
  static func outline(_ name: String, pointSize: CGFloat, weight: NSFont.Weight, symbol: NSImage, scale: CGFloat) -> CGPath? {
    guard route == .pdfpath, drawsAsShape(pointSize: pointSize, weight: weight) else { return nil }
    let key = PlacedKey(name: name, pointSize: pointSize, weight: weight.rawValue, scale: scale)
    if let known = placed[key] { return known }
    // Launch tally (`DEW_LAUNCH_MARKS=1`): the table read and each placement, inside `symbols.image`.
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("symbols.outline", launchTally) }
    let found = entry(name, weight: weight).flatMap { $0.fills == 1 ? place($0, pointSize: pointSize, symbol: symbol, scale: scale) : nil }
    placed[key] = found
    return found
  }

  /// At most this many pixels a level apart from AppKit's raster (none further apart).
  static let tolerance = 3

  static func place(_ entry: Entry, pointSize: CGFloat, symbol: NSImage, scale: CGFloat) -> CGPath? {
    let size = symbol.size
    let w = Int((size.width * scale).rounded(.up)), h = Int((size.height * scale).rounded(.up))
    guard w > 0, h > 0 else { return nil }
    let template = symbol.copy() as? NSImage ?? symbol
    template.isTemplate = true
    let target = coverage(w: w, h: h, scale: scale) { _ in
      NSGraphicsContext.saveGraphicsState()
      defer { NSGraphicsContext.restoreGraphicsState() }
      guard let cg = NSGraphicsContext.current?.cgContext else { return }
      NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: false)
      template.draw(in: CGRect(origin: .zero, size: size))
    }
    let k = pointSize / 100
    var scaleBy = CGAffineTransform(scaleX: k, y: k)
    guard let scaled = entry.outline.copy(using: &scaleBy) else { return nil }
    let box = scaled.boundingBoxOfPath
    let left = k * entry.leftMargin, bottom = k * entry.bottomMargin
    let fx = left - left.rounded(.down), fb = bottom - bottom.rounded(.down)
    // The box's whole-point offsets centre it (floor), the margins assumed even on both sides; one either way of that.
    let nx0 = Int(((size.width - box.width - 2 * left) / 2).rounded(.down) + left.rounded(.down))
    let ny0 = Int(((size.height - box.height - 2 * bottom) / 2).rounded(.down) + bottom.rounded(.down))
    var best: (path: CGPath, px: Int)?
    for ny in (ny0 - 1)...(ny0 + 1) {
      for nx in (nx0 - 1)...(nx0 + 1) {
        let x0 = CGFloat(nx) + fx, y0 = size.height - CGFloat(ny) - fb - box.height
        guard x0 >= -0.001, y0 >= -0.001, x0 + box.width <= size.width + 0.001 else { continue }
        var move = CGAffineTransform(translationX: x0 - box.minX, y: y0 - box.minY)
        guard let candidate = scaled.copy(using: &move) else { continue }
        let filled = coverage(w: w, h: h, scale: scale) { ctx in
          ctx.translateBy(x: 0, y: size.height)
          ctx.scaleBy(x: 1, y: -1)
          ctx.addPath(candidate)
          ctx.setFillColor(gray: 0, alpha: 1)
          ctx.fillPath()
        }
        guard let px = apart(filled, target) else { continue }
        if px == 0 { return candidate }
        if px < (best?.px ?? .max) { best = (candidate, px) }
      }
    }
    return best?.path
  }

  /// Pixels a level apart; nil if more than `tolerance`, or any further apart.
  static func apart(_ a: [UInt8], _ b: [UInt8]) -> Int? {
    var n = 0
    for i in a.indices where a[i] != b[i] {
      if abs(Int(a[i]) - Int(b[i])) > 1 { return nil }
      n += 1
      if n > tolerance { return nil }
    }
    return n
  }

  private static let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

  /// The alpha of what `draw` paints into a w × h sRGB bitmap, its CTM in points (y up).
  static func coverage(w: Int, h: Int, scale: CGFloat, _ draw: (CGContext) -> Void) -> [UInt8] {
    var buffer = [UInt8](repeating: 0, count: w * h * 4)
    buffer.withUnsafeMutableBytes { raw in
      guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: srgb,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
      ctx.scaleBy(x: scale, y: scale)
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
      draw(ctx)
      NSGraphicsContext.restoreGraphicsState()
    }
    return stride(from: 3, to: buffer.count, by: 4).map { buffer[$0] }
  }
}
