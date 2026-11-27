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
/// macOS 27 has no such referee: AppKit's symbol image there isn't SwiftUI's (a point wider or narrower, more
/// ink), so its table (`symgen … frames`, then `fit27.py` against SwiftUI on screen) carries SwiftUI's own layout of each
/// symbol instead (`Frame`): the frame SwiftUI gives it and the outline's place in that frame. The twin shows the symbol
/// in SwiftUI's frame, not AppKit's image, with nothing to check it against at run time (a drift guard checks it
/// against SwiftUI on screen). Where SwiftUI draws a picture instead
/// of a shape (11, 13 and 17 pt at every weight there, and the symbols the table marks), the twin's bitmap is the outline
/// filled in that frame, not AppKit's image.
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

  /// The running macOS major.
  static let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion

  /// The running macOS major's table, if the app carries one.
  private static let tableName: String? = {
    let name = "TwinSymbolOutlines-\(major)"
    return Bundle.main.url(forResource: name, withExtension: "txt") == nil ? nil : name
  }()

  private final class PreloadBox: @unchecked Sendable {
    var result: [Substring: Substring] = [:]
  }
  private static var warmed = false
  private static var preloadWork: DispatchWorkItem?
  private static var preloadBox: PreloadBox?

  /// Starts reading and indexing the active macOS major's symbol outline table off the main thread during launch so
  /// the first symbol draw hits a warm dictionary instead of parsing 6 MB synchronously on the main thread.
  static func warmUp() {
    guard !warmed,
          ProcessInfo.processInfo.environment["DEW_TWIN_SYMBOLS"] != Route.bitmap.rawValue,
          let tableName,
          let url = Bundle.main.url(forResource: tableName, withExtension: "txt") else { return }
    warmed = true
    let box = PreloadBox()
    let work = preload(url, into: box)
    preloadBox = box
    preloadWork = work
    DispatchQueue.global(qos: .userInitiated).async(execute: work)
  }

  /// The off-main read: made outside the main actor, so its closure isn't main-actor isolated (a main-actor closure on
  /// a global queue traps in Swift's isolation check at launch, 26 Nov).
  nonisolated private static func preload(_ url: URL, into box: PreloadBox) -> DispatchWorkItem {
    DispatchWorkItem(qos: .userInitiated) {
      if let text = try? String(contentsOf: url, encoding: .utf8) {
        box.result = index(text)
      }
    }
  }

  /// "name\tweight" → the rest of its line: the bundle's table, read the first time a symbol is drawn.
  static var lines: [Substring: Substring] = {
    warmed = true
    if let work = preloadWork, let box = preloadBox {
      work.wait()
      preloadWork = nil
      preloadBox = nil
      return box.result
    }
    guard let tableName, let url = Bundle.main.url(forResource: tableName, withExtension: "txt"),
          let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
    return index(text)
  }()

  nonisolated static func index(_ text: String) -> [Substring: Substring] {
    var out: [Substring: Substring] = [:]
    out.reserveCapacity(4096)
    let utf8 = text.utf8
    let end = utf8.endIndex
    var pos = utf8.startIndex
    while pos < end {
      var lineEnd = pos
      while lineEnd < end, utf8[lineEnd] != 0x0A { utf8.formIndex(after: &lineEnd) }
      if pos < lineEnd, utf8[pos] != 0x23 {
        var effectiveEnd = lineEnd
        if effectiveEnd > pos {
          let prev = utf8.index(before: effectiveEnd)
          if utf8[prev] == 0x0D { effectiveEnd = prev }
        }
        var a = pos
        while a < effectiveEnd, utf8[a] != 0x09 { utf8.formIndex(after: &a) }
        if a < effectiveEnd {
          var b = utf8.index(after: a)
          while b < effectiveEnd, utf8[b] != 0x09 { utf8.formIndex(after: &b) }
          if b < effectiveEnd {
            let restStart = utf8.index(after: b)
            out[text[pos..<b]] = text[restStart..<effectiveEnd]
          }
        }
      }
      pos = lineEnd < end ? utf8.index(after: lineEnd) : end
    }
    return out
  }

  struct Entry {
    let fills: Int
    let leftMargin: CGFloat
    let bottomMargin: CGFloat
    /// At 100 pt, y down, its bounds at the origin.
    let outline: CGPath
    /// SwiftUI's layout of the symbol (a macOS 27 table's entry, and the few 26 ones AppKit's raster can't place: `link`);
    /// nil for an entry fitted to AppKit's raster (26).
    var frame: Frame? = nil
    /// SwiftUI draws it as a picture at every size (fills "1i", macOS 27).
    var picture = false
    /// Its fills in drawing order, each with its alpha and the parts its soft mask cuts out; nil for a single
    /// plain fill (the outline filled is the symbol).
    var drawing: [Fill]? = nil
  }

  /// One fill of a symbol, its alpha and what its soft mask cuts out of it. SwiftUI's renderer draws a symbol's
  /// inner parts (photo.fill's sun, terminal.fill's >_, character.bubble.fill's A, the gap round a slash or a badge) as a
  /// mask over the fill, not as holes in its path: 1,535 of 3,920 symbol/weight pairs on macOS 26 and 27 alike. Some
  /// layers are lighter (tv's stand at 0.2471), and each fill is drawn over the ones before it, not merged into one path.
  struct Fill {
    struct Cut {
      let path: CGPath
      /// The rectangle the mask's cut is clipped to, where it cuts into the cut (the slash and badge symbols).
      let clip: CGRect?
    }
    let body: CGPath
    let cuts: [Cut]
    var alpha: CGFloat = 1

    func applying(_ t: CGAffineTransform) -> Fill? {
      var t = t
      guard let body = body.copy(using: &t) else { return nil }
      var moved: [Cut] = []
      for cut in cuts {
        guard let path = cut.path.copy(using: &t) else { return nil }
        moved.append(Cut(path: path, clip: cut.clip?.applying(t)))
      }
      return Fill(body: body, cuts: moved, alpha: alpha)
    }
  }

  /// SwiftUI's frame for a symbol and the outline's place in it (macOS 27), per axis, from the 100 pt numbers b, m1, m2
  /// and box. With k = pointSize / 100, in points, the frame is round(k·m1) + ceil(k·box) + round(k·m2). The outline is
  /// placed in the screen's pixels (k = pointSize × scale / 100): the glyph's box starts at a pad of round(k·m1) and the
  /// outline k·b into it; vertically the box sits at the bottom of its ceil(k·box) cell. a test Mac, 27.0 26A428, 2x:
  /// 21,517 of 21,520 symbols SwiftUI drew as shapes (1,345 symbol/weight pairs at 16 sizes, 7-30 pt) to the point and
  /// to 0.002 pt; the 3 left are float ties (k·box a whole pixel).
  struct Frame {
    struct Axis {
      let b, m1, m2, box: CGFloat

      /// The frame's extent, in points.
      func extent(_ pointSize: CGFloat) -> CGFloat {
        let k = pointSize / 100
        return (k * m1).rounded() + (k * box - 0.0001).rounded(.up) + (k * m2).rounded()
      }

      /// The picture's pad before the glyph's box, and the box's whole-pixel extent, in points (the layer SwiftUI shows a
      /// picture in: pixel-symbols dump, kind I).
      func pad(_ pointSize: CGFloat, scale: CGFloat) -> CGFloat { (pointSize * scale / 100 * m1).rounded() / scale }
      func cell(_ pointSize: CGFloat, scale: CGFloat) -> CGFloat { (pointSize * scale / 100 * box - 0.0001).rounded(.up) / scale }

      /// The outline's leading edge in the frame, in points; `bottom`: the box at the bottom of its cell.
      func lead(_ pointSize: CGFloat, scale: CGFloat, bottom: Bool) -> CGFloat {
        let k = pointSize * scale / 100
        let cell = bottom ? (k * box - 0.0001).rounded(.up) - k * box : 0
        return ((k * m1).rounded() + cell + k * b) / scale
      }
    }

    let x: Axis
    let y: Axis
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

  /// "fills \t ml \t mb \t M x y L x y C … Z" (26), or "fills \t xb xm1 xm2 xbox \t yb ym1 ym2 ybox \t path" with each
  /// number its own field (27, `Frame`). A symbol of several fills or with cut-outs gives each fill in drawing
  /// order, "F" between them, each of its cut-outs after a "K", a cut-out's clip rectangle after an "R" (x y w h), and
  /// the fill's alpha after an "A" where it's below 1.
  static func parse(_ rest: Substring) -> Entry? {
    let fields = rest.split(separator: "\t", omittingEmptySubsequences: false)
    guard fields.count == 4 || fields.count == 10, let fills = Int(fields[0].prefix(while: \.isNumber)) else { return nil }
    let numbers = fields.dropFirst().dropLast().compactMap { Double($0).map { CGFloat($0) } }
    guard numbers.count == fields.count - 2 else { return nil }
    let frame = numbers.count == 8 ? Frame(x: .init(b: numbers[0], m1: numbers[1], m2: numbers[2], box: numbers[3]),
                                           y: .init(b: numbers[4], m1: numbers[5], m2: numbers[6], box: numbers[7])) : nil
    // The outline: every fill's body as one path. `drawing`: the fills and their cut-outs, when there are any.
    let path = CGMutablePath()
    var drawing: [Fill] = []
    var body = CGMutablePath(), cuts: [Fill.Cut] = [], cut: CGMutablePath?, clip: CGRect?, alpha: CGFloat = 1
    var current: CGMutablePath { cut ?? body }
    var layered = false
    func endCut() { if let c = cut { cuts.append(Fill.Cut(path: c, clip: clip)) }; cut = nil; clip = nil }
    func endFill() {
      endCut(); drawing.append(Fill(body: body, cuts: cuts, alpha: alpha)); path.addPath(body); body = CGMutablePath(); cuts = []; alpha = 1
    }
    var tokens = fields[fields.count - 1].split(separator: " ")[...]
    func next() -> CGFloat? { tokens.popFirst().flatMap { Double($0) }.map { CGFloat($0) } }
    func point() -> CGPoint? { guard let x = next(), let y = next() else { return nil }; return CGPoint(x: x, y: y) }
    while let op = tokens.popFirst() {
      switch op {
      case "M": guard let p = point() else { return nil }; current.move(to: p)
      case "L": guard let p = point() else { return nil }; current.addLine(to: p)
      case "Q": guard let c = point(), let p = point() else { return nil }; current.addQuadCurve(to: p, control: c)
      case "C": guard let c1 = point(), let c2 = point(), let p = point() else { return nil }; current.addCurve(to: p, control1: c1, control2: c2)
      case "Z": current.closeSubpath()
      case "K": endCut(); cut = CGMutablePath(); layered = true
      case "A": guard let a = next() else { return nil }; alpha = a; layered = true
      case "R":
        guard cut != nil, let x = next(), let y = next(), let w = next(), let h = next() else { return nil }
        clip = CGRect(x: x, y: y, width: w, height: h)
      case "F": endFill(); layered = true
      default: return nil
      }
    }
    endFill()
    guard !path.isEmpty else { return nil }
    return Entry(fills: fills, leftMargin: frame == nil ? numbers[0] : 0, bottomMargin: frame == nil ? numbers[1] : 0, outline: path, frame: frame,
                 picture: fields[0].hasSuffix("i"), drawing: layered ? drawing : nil)
  }

  /// Whether SwiftUI draws `Image(systemName:)` at this size and weight as a shape (1x, macOS 26.6.2):
  /// regular weight at 11, 13 and 17 pt is an image layer, and multi-layer symbols are a drawing layer (the table
  /// holds single-layer ones only).
  static func drawsAsShape(pointSize: CGFloat, weight: NSFont.Weight) -> Bool {
    !(abs(weight.rawValue - NSFont.Weight.regular.rawValue) < 0.001 && [11, 13, 17].contains(pointSize))
  }

  /// Whether the table holds a dark drawing of `name` (a `<name>:dark` line): on macOS 27 SwiftUI draws a few
  /// symbols differently under the dark colour scheme, the ink aside (`drawnDifferentlyInDark`: face.smiling,
  /// circle.lefthalf.filled, pianokeys, wand.and.stars, wand.and.stars.inverse: a filled face with its features cut out,
  /// the other half filled, the keys the other way round, the wand's stars swapped; eyes, wand.and.rays). The other
  /// lines are the light drawing.
  static func hasDark(_ name: String) -> Bool {
    if let known = darkNames[name] { return known }
    let found = weightNames.contains { lines[Substring("\(name):dark\t\($0)")] != nil }
    darkNames[name] = found
    return found
  }
  private static var darkNames: [String: Bool] = [:]

  /// The symbols SwiftUI (and AppKit's symbol image) draw differently in dark, on macOS 26 and 27 alike (every
  /// table name at 5 weights, ImageRenderer and NSImage, light against dark). In dark, one the table holds only in its light
  /// drawing (26: circle.lefthalf.filled and pianokeys as shapes) isn't placed from it: the twin draws AppKit's bitmap, which
  /// follows the appearance. eyes and wand.and.rays: the same scan over the names the tables gained on 26 Nov.
  static let drawnDifferentlyInDark: Set<String> = ["face.smiling", "circle.lefthalf.filled", "pianokeys", "wand.and.stars",
                                                     "wand.and.stars.inverse", "eyes", "wand.and.rays"]
  private static let weightNames = ["ultralight", "thin", "light", "regular", "medium", "semibold", "bold", "heavy", "black"]

  private struct PlacedKey: Hashable {
    var name: String
    var pointSize: CGFloat
    var weight: CGFloat
    var scale: CGFloat
  }

  /// An outline placed for showing: in the symbol's image (26), or in SwiftUI's frame for it, `size` (27). Not
  /// `isShape`: SwiftUI draws a picture there (27), which the twin fills the outline into.
  struct Placed {
    let path: CGPath
    let size: CGSize?
    var isShape = true
    /// Its layers (a multi-layer symbol's are filled as one path here, unless some have cut-outs: `drawing`).
    var layers = 1
    /// The fills and their cut-outs, placed as `path`; nil: `path` filled is the symbol.
    var drawing: [Fill]? = nil
    /// A single-layer picture's box in its frame (macOS 27): what SwiftUI centres (`TwinSymbols.Rendered.origin`).
    var box: CGRect? = nil
  }

  /// `placed` filled in `color` into `ctx` (its space the placement's, y down): the outline, or each fill over the ones
  /// before it, at its alpha, with its cut-outs taken out of it as its soft mask takes them. Each fill with
  /// cut-outs goes through its own transparency layer, so a cut-out clears that fill only, as the mask does; the whole
  /// symbol is one more layer at the ink's alpha, so a see-through ink isn't doubled where the fills meet.
  static func fill(_ placed: Placed, in ctx: CGContext, color: CGColor) {
    guard let drawing = placed.drawing else {
      ctx.addPath(placed.path)
      ctx.setFillColor(color)
      ctx.fillPath()
      return
    }
    ctx.saveGState()
    defer { ctx.restoreGState() }
    ctx.setAlpha(color.alpha)
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    let opaque = color.copy(alpha: 1) ?? color
    for fill in drawing {
      if fill.cuts.isEmpty {
        ctx.addPath(fill.body)
        ctx.setFillColor(opaque.copy(alpha: fill.alpha) ?? opaque)
        ctx.fillPath()
        continue
      }
      ctx.saveGState()
      ctx.setAlpha(fill.alpha)
      ctx.beginTransparencyLayer(auxiliaryInfo: nil)
      ctx.addPath(fill.body)
      ctx.setFillColor(opaque)
      ctx.fillPath()
      ctx.setBlendMode(.destinationOut)
      ctx.setFillColor(gray: 0, alpha: 1)
      for cut in fill.cuts {
        ctx.saveGState()
        if let clip = cut.clip { ctx.clip(to: clip) }
        ctx.addPath(cut.path)
        ctx.fillPath()
        ctx.restoreGState()
      }
      ctx.setBlendMode(.normal)
      ctx.endTransparencyLayer()
      ctx.restoreGState()
    }
    ctx.endTransparencyLayer()
  }

  private static var placedCache: [PlacedKey: Placed?] = [:]

  /// The outline of `symbol` (`name` at `pointSize` and `weight`, its configuration applied), placed in its image
  /// (points, y down from the image's top-left), when SwiftUI would draw it as a shape and the table has it.
  static func outline(_ name: String, pointSize: CGFloat, weight: NSFont.Weight, symbol: NSImage, scale: CGFloat) -> CGPath? {
    placed(name, pointSize: pointSize, weight: weight, symbol: symbol, scale: scale).flatMap { $0.isShape ? $0.path : nil }
  }

  /// `outline`, and on macOS 27 the frame SwiftUI gives the symbol (the path is placed in that frame, not the image),
  /// also where SwiftUI draws it as a picture.
  /// `dark`: in a dark appearance, the table's dark drawing of the symbol where it has one (`hasDark`).
  static func placed(_ name: String, pointSize: CGFloat, weight: NSFont.Weight, symbol: NSImage, scale: CGFloat, dark: Bool = false) -> Placed? {
    guard route == .pdfpath else { return nil }
    if dark, drawnDifferentlyInDark.contains(name), !hasDark(name) { return nil }
    let tableName = dark && hasDark(name) ? "\(name):dark" : name
    let key = PlacedKey(name: tableName, pointSize: pointSize, weight: weight.rawValue, scale: scale)
    if let known = placedCache[key] { return known }
    // Launch tally (`DEW_LAUNCH_MARKS=1`): the table read and each placement, inside `symbols.image`.
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("symbols.outline", launchTally) }
    let found: Placed? = entry(tableName, weight: weight).flatMap { entry in
      if let frame = entry.frame {
        // macOS 27: a picture at 11, 13 and 17 pt at every weight, and for the symbols the table marks (every
        // multi-layer one: its layers' outlines filled in one ink).
        // macOS 26 carries a few such entries too, for symbols whose outline AppKit's raster can't place (`link`: the
        // title pill's copy-link glyph; a dump of SwiftUI's own layers: 76 of 76 shapes at the frame and to
        // 0.002 pt). There SwiftUI's kinds are those of `drawsAsShape`, and where it draws a picture that picture is
        // AppKit's image, so the twin keeps its bitmap.
        guard major >= 27 || (entry.fills == 1 && drawsAsShape(pointSize: pointSize, weight: weight)) else { return nil }
        let shape = entry.fills == 1 && !entry.picture && entry.drawing == nil && (major < 27 || ![11, 13, 17].contains(pointSize))
        return place(entry.outline, frame, pointSize: pointSize, scale: scale).map { at in
          Placed(path: at.path, size: at.size, isShape: shape, layers: entry.fills,
                 drawing: entry.drawing.flatMap { moved($0, at.move) },
                 box: shape || entry.fills > 1 ? nil : CGRect(x: frame.x.pad(pointSize, scale: scale), y: frame.y.pad(pointSize, scale: scale),
                                                              width: frame.x.cell(pointSize, scale: scale), height: frame.y.cell(pointSize, scale: scale)))
        }
      }
      guard entry.fills == 1, drawsAsShape(pointSize: pointSize, weight: weight) else { return nil }
      return place(entry, pointSize: pointSize, symbol: symbol, scale: scale).map { Placed(path: $0, size: nil) }
    }
    placedCache[key] = found
    return found
  }

  /// A 27 entry: the outline at pointSize/100 in SwiftUI's frame for it (`Frame`), and the move that placed it.
  static func place(_ unit: CGPath, _ frame: Frame, pointSize: CGFloat, scale: CGFloat) -> (path: CGPath, size: CGSize, move: CGAffineTransform)? {
    guard pointSize > 0, scale > 0 else { return nil }
    let x = frame.x.lead(pointSize, scale: scale, bottom: false), y = frame.y.lead(pointSize, scale: scale, bottom: true)
    var move = CGAffineTransform(translationX: x, y: y).scaledBy(x: pointSize / 100, y: pointSize / 100)
    guard let path = unit.copy(using: &move) else { return nil }
    return (path, CGSize(width: frame.x.extent(pointSize), height: frame.y.extent(pointSize)), move)
  }

  /// Fills moved as their outline was; nil if one doesn't move.
  static func moved(_ fills: [Fill], _ move: CGAffineTransform) -> [Fill]? {
    let out = fills.compactMap { $0.applying(move) }
    return out.count == fills.count ? out : nil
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
