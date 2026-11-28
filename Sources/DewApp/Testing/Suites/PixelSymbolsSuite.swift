#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// SF Symbols captures: the same spec in today's app and the twin:
/// - `symbols: grid`: a grid (16 symbol/size pairs × 4 inks, the drift guard's 64 cells), 8 × 8 cells of
///   40 pt, each symbol at its cell's top left + 8 pt, light and dark: `pixel/symbols/grid/<look>`. Today draws them
///   with SwiftUI's `Image(systemName:)`, the twin with `TwinSymbols` (`apply(to:)`), so a diff of the two captures
///   counts the cells the twin's symbols match.
/// - `symbols: dump`: every name the outline tables cover (`PixelSymbolsNames`) at 5 weights and 19 sizes, one line each
///   (`symbols-dump.txt`): its frame and where its glyph's outline sits in it. Today's from SwiftUI's own layers on
///   screen (the CAShapeLayer it made, or the layer with the picture), the twin's from `TwinSymbols`. It's what the
///   macOS 27 table is fitted to and checked against.
/// Run by name only. Needs a window, nothing of the app's.
final class PixelSymbolsSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("pixel-symbols", explicitOnly: true) { s in
      s.summary = "Pixel sweep, SF Symbols: the 64-cell grid light and dark, and the layout of every table symbol (frame, outline)."

      s.test("symbols: grid", timeout: 120, requires: [.captures]) { ctx in
        ctx.log("symbols: \(PixelSymbols.note) on macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        // A 2x run (`DEW_E2E_PIXEL_2X=1`): the grid's windows go on the run's Retina screen.
        let retina = await PixelScreen.twoX(ctx)
        for dark in [false, true] {
          let size = CGSize(width: PixelSymbols.cell * 8, height: PixelSymbols.cell * 8)
          let window = PixelSymbols.window(size: size, dark: dark, on: retina)
          ctx.onCleanup { window.orderOut(nil) }
          let scale = window.backingScaleFactor
          let grid = PixelSymbols.grid(dark: dark, scale: scale)
          grid.frame = CGRect(origin: .zero, size: size)
          window.contentView?.addSubview(grid)
          window.orderFrontRegardless()
          await ctx.sleep(1.2)
          let name = "pixel/symbols/grid/\(dark ? "dark" : "light")"
          ctx.log("snap \(name): \(Int(scale))x, window \(window.frame)")
          ctx.expect(ctx.capture(window, name) != nil, "captured \(name)")
          window.orderOut(nil)
        }
      }

      s.test("symbols: dump", timeout: 2400, requires: [.captures]) { ctx in
        let cell: CGFloat = 48
        let side = 20
        let window = PixelSymbols.window(size: CGSize(width: cell * CGFloat(side), height: cell * CGFloat(side)), dark: false)
        ctx.onCleanup { window.orderOut(nil) }
        window.orderFrontRegardless()
        let scale = window.backingScaleFactor
        var items: [PixelSymbols.Item] = []
        for name in PixelSymbolsNames.all {
          for weight in PixelSymbols.weights {
            for size in PixelSymbols.dumpSizes { items.append(.init(name: name, size: size, weight: weight.1, weightName: weight.0)) }
          }
        }
        var lines = ["# pixel-symbols dump, \(PixelSymbols.note), macOS \(ProcessInfo.processInfo.operatingSystemVersionString), \(Int(scale))x",
                     "# name\tweight\tsize\tW\tH\tkind\tx\ty\tw\th\t[path] (points; the glyph's outline box from the frame's top left, y down)"]
        let batch = side * side
        for start in stride(from: 0, to: items.count, by: batch) {
          let part = Array(items[start..<min(start + batch, items.count)])
          lines += await PixelSymbols.measure(part, cell: cell, columns: side, window: window, ctx: ctx)
          if start % (batch * 20) == 0 { ctx.log("dump: \(start + part.count) of \(items.count)") }
        }
        window.orderOut(nil)
        let measured = lines.filter { !$0.hasPrefix("#") }
        ctx.expect(measured.count == items.count, "one line per symbol", "\(measured.count) of \(items.count)")
        ctx.log("dump: \(measured.count) lines, \(measured.filter { $0.split(separator: "\t").dropFirst(5).first == "S" }.count) shapes")
        ctx.attach(Data((lines.joined(separator: "\n") + "\n").utf8), name: "symbols-dump.txt", allowedWhenPrivate: true)
      }
    }]
  }
}

@MainActor
enum PixelSymbols {
  struct Sym {
    let name: String
    let size: CGFloat
    let weight: NSFont.Weight
  }

  /// The grid.
  static let symbols: [Sym] = [
    .init(name: "sidebar.left", size: 16, weight: .regular), .init(name: "magnifyingglass", size: 16, weight: .regular),
    .init(name: "circle.circle", size: 16, weight: .regular), .init(name: "sidebar.right", size: 16, weight: .regular),
    .init(name: "arrow.down.circle", size: 16, weight: .regular), .init(name: "star", size: 13, weight: .regular),
    .init(name: "link", size: 13, weight: .regular), .init(name: "plus", size: 15, weight: .medium),
    .init(name: "ellipsis", size: 13, weight: .regular), .init(name: "chevron.right", size: 13, weight: .semibold),
    .init(name: "xmark", size: 11, weight: .bold), .init(name: "lock.fill", size: 11, weight: .medium),
    .init(name: "circle.circle", size: 13, weight: .regular), .init(name: "gearshape", size: 17, weight: .regular),
    .init(name: "ellipsis", size: 16, weight: .regular), .init(name: "magnifyingglass", size: 13, weight: .regular),
  ]

  /// The grid's inks: label colours and two plain ones.
  static let inks: [(label: String, color: NSColor)] = [
    ("secondary", .secondaryLabelColor), ("primary", .labelColor),
    ("black.28", NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.28)), ("blue", NSColor(srgbRed: 0, green: 0.45, blue: 0.95, alpha: 1)),
  ]

  static let cell: CGFloat = 40
  static let pad: CGFloat = 8

  /// Cell `index` (symbol × 4 + ink) of the 8 × 8 grid: its symbol's top left (points, y down).
  static func origin(_ index: Int) -> CGPoint {
    CGPoint(x: CGFloat(index % 8) * cell + pad, y: CGFloat(index / 8) * cell + pad)
  }

  static let weights: [(String, NSFont.Weight)] = [("regular", .regular), ("medium", .medium), ("semibold", .semibold), ("bold", .bold), ("heavy", .heavy)]
  /// The sizes the twin asks for most (7-30 pt), plus a few between.
  static let dumpSizes: [CGFloat] = [7, 8, 9, 9.5, 10, 11, 11.5, 12, 12.5, 13, 14, 15, 16, 17, 18, 20, 22, 26, 30]

  struct Item {
    let name: String
    let size: CGFloat
    let weight: NSFont.Weight
    let weightName: String
  }

  /// A borderless window of `size` (content) near the screen's bottom left, the grid's background.
  static func window(size: CGSize, dark: Bool, on screen: NSScreen? = nil) -> NSWindow {
    let visible = (screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
    let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: visible.minX + 40, y: visible.minY + 40), size: size), styleMask: [.borderless],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    let root = Flipped(frame: CGRect(origin: .zero, size: size))
    root.wantsLayer = true
    root.layer?.backgroundColor = dark ? CGColor(srgbRed: 36 / 255, green: 38 / 255, blue: 45 / 255, alpha: 1)
      : CGColor(srgbRed: 247 / 255, green: 245 / 255, blue: 245 / 255, alpha: 1)
    window.contentView = root
    return window
  }

  final class Flipped: NSView {
    override var isFlipped: Bool { true }
  }

  /// One dump line.
  static func line(_ item: Item, frame: CGSize, kind: String, box: CGRect?, path: CGPath? = nil) -> String {
    func f(_ v: CGFloat) -> String { String(format: "%.4f", v) }
    let b = box.map { "\(f($0.minX))\t\(f($0.minY))\t\(f($0.width))\t\(f($0.height))" } ?? "-\t-\t-\t-"
    let size = item.size == item.size.rounded() ? "\(Int(item.size))" : "\(item.size)"
    return "\(item.name)\t\(item.weightName)\t\(size)\t\(f(frame.width))\t\(f(frame.height))\t\(kind)\t\(b)" + (path.map { "\t" + encode($0) } ?? "")
  }

  /// Every drawn layer (contents, or a shape layer's path) inside `rect` (window points, y down from the window's top),
  /// one line each: its kind, its box in the window (y down, 3 decimals), its layer class. The same walk in today's app
  /// (SwiftUI's own layers) and in the twin, so a log says where each app put a glyph, to the fraction of a pixel (e.g.
  /// the translator's glyph and the icon picker's cells on macOS 27).
  static func layers(in window: NSWindow, rect: CGRect) -> [String] {
    guard let view = window.contentView, let root = view.layer else { return [] }
    func toWindow(_ r: CGRect, _ layer: CALayer) -> CGRect {
      let inView = view.convertFromLayer(layer.convert(r, to: root))
      let w = view.convert(inView, to: nil)
      return CGRect(x: w.minX, y: window.frame.height - w.maxY, width: w.width, height: w.height)
    }
    func f(_ v: CGFloat) -> String { String(format: "%.3f", v) }
    var out: [String] = []
    func walk(_ layer: CALayer, depth: Int, alpha: Float = 1) {
      let alpha = alpha * layer.opacity
      if !layer.isHidden, layer.opacity > 0 {
        var box: CGRect?
        var kind = ""
        if let shape = layer as? CAShapeLayer, let path = shape.path, !path.isEmpty {
          box = toWindow(path.boundingBoxOfPath, layer)
          kind = "path"
        } else if layer.contents != nil {
          box = toWindow(layer.bounds, layer)
          kind = "contents"
        }
        if let box, box.intersects(rect), box.width < rect.width * 4 {
          out.append("\(kind) x \(f(box.minX)) y \(f(box.minY)) w \(f(box.width)) h \(f(box.height)) depth \(depth) \(type(of: layer))"
                     + " opacity \(f(CGFloat(layer.opacity))) shown \(f(CGFloat(alpha)))")
        }
      }
      for sub in layer.sublayers ?? [] { walk(sub, depth: depth + 1, alpha: alpha) }
    }
    walk(root, depth: 0)
    return out
  }

  static func frameLine(_ id: String, in window: NSWindow) -> String {
    guard let r = E2EViewFrames.frame(id, in: window) else { return "\(id): none" }
    func f(_ v: CGFloat) -> String { String(format: "%.3f", v) }
    return "\(id): x \(f(r.minX)) y \(f(window.frame.height - r.maxY)) w \(f(r.width)) h \(f(r.height)) (y down)"
  }

  /// Whether the dump prints this item's whole outline (the grid's pairs).
  static func wantsPath(_ item: Item) -> Bool {
    symbols.contains { $0.name == item.name && $0.size == item.size && abs($0.weight.rawValue - item.weight.rawValue) < 0.001 }
  }

  static func encode(_ path: CGPath) -> String {
    func f(_ v: CGFloat) -> String { String(format: "%.5f", v) }
    var out: [String] = []
    path.applyWithBlock { e in
      let p = e.pointee.points
      switch e.pointee.type {
      case .moveToPoint: out.append("M \(f(p[0].x)) \(f(p[0].y))")
      case .addLineToPoint: out.append("L \(f(p[0].x)) \(f(p[0].y))")
      case .addQuadCurveToPoint: out.append("Q \(f(p[0].x)) \(f(p[0].y)) \(f(p[1].x)) \(f(p[1].y))")
      case .addCurveToPoint: out.append("C \(f(p[0].x)) \(f(p[0].y)) \(f(p[1].x)) \(f(p[1].y)) \(f(p[2].x)) \(f(p[2].y))")
      case .closeSubpath: out.append("Z")
      @unknown default: break
      }
    }
    return out.joined(separator: " ")
  }
}
