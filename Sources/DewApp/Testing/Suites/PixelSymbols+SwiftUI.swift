#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import SwiftUI

/// Today's side of the pixel-symbols suite (PixelSymbolsSuite.swift): SwiftUI's `Image(systemName:)`. The twin's is
/// Sources/DewTwin/Testing/PixelSymbols+Twin.swift.
extension PixelSymbols {
  static var note: String { "today: SwiftUI Image(systemName:)" }
  /// The twin's per-launch symbol route (PixelSymbols+Twin.swift); nothing to say for SwiftUI.
  static func routeProbe(scale: CGFloat) -> String { "today: SwiftUI" }

  private static func font(_ weight: NSFont.Weight) -> Font.Weight {
    switch weight {
    case .medium: .medium
    case .semibold: .semibold
    case .bold: .bold
    case .heavy: .heavy
    default: .regular
    }
  }

  /// The drift guard's SwiftUI inks for the grid's (same order).
  private static let swiftInks: [Color] = [
    Color(nsColor: .secondaryLabelColor), Color(nsColor: .labelColor),
    Color(.sRGB, red: 0, green: 0, blue: 0, opacity: 0.28), Color(.sRGB, red: 0, green: 0.45, blue: 0.95),
  ]

  /// The 64 cells, each `Image(systemName:)` at its cell's top left.
  static func grid(dark: Bool, scale: CGFloat) -> NSView {
    let cells = symbols.indices.flatMap { si in inks.indices.map { (si, $0) } }
    return NSHostingView(rootView: ZStack(alignment: .topLeading) {
      ForEach(Array(cells.enumerated()), id: \.offset) { index, pair in
        let s = symbols[pair.0]
        Image(systemName: s.name).font(.system(size: s.size, weight: font(s.weight))).foregroundColor(swiftInks[pair.1]).fixedSize()
          .padding(.leading, origin(index).x).padding(.top, origin(index).y)
      }
    }.frame(width: cell * 8, height: cell * 8, alignment: .topLeading).environment(\.colorScheme, dark ? .dark : .light))
  }

  /// `items` laid out on screen in `columns` columns of `cell` points (each at its cell's top left + 4 pt), read back
  /// from the layers SwiftUI made: the frame (its layout size), and the outline's box in it (the CAShapeLayer's path,
  /// kind S) or the picture's layer (kind I).
  static func measure(_ items: [Item], cell: CGFloat, columns: Int, window: NSWindow, ctx: E2EContext) async -> [String] {
    let inset: CGFloat = 4
    guard let root = window.contentView else { return [] }
    let host = NSHostingView(rootView: ZStack(alignment: .topLeading) {
      ForEach(items.indices, id: \.self) { i in
        Image(systemName: items[i].name).font(.system(size: items[i].size, weight: font(items[i].weight))).foregroundColor(.black).fixedSize()
          .padding(.leading, CGFloat(i % columns) * cell + inset).padding(.top, CGFloat(i / columns) * cell + inset)
      }
    }.frame(width: root.bounds.width, height: root.bounds.height, alignment: .topLeading))
    host.frame = root.bounds
    root.addSubview(host)
    defer { host.removeFromSuperview() }
    await ctx.sleep(0.25)
    host.layoutSubtreeIfNeeded()
    host.displayIfNeeded()
    CATransaction.flush()
    await ctx.sleep(0.1)
    guard let top = host.layer else { return [] }
    // A point in `layer` → the host's coordinates, y down.
    func toHost(_ p: CGPoint, _ layer: CALayer) -> CGPoint {
      let v = host.convertFromLayer(layer.convert(p, to: top))
      return host.isFlipped ? v : CGPoint(x: v.x, y: host.bounds.height - v.y)
    }
    var shapes: [Int: [CGPath]] = [:]
    var pictures: [Int: CGRect] = [:]
    func walk(_ layer: CALayer) {
      if let shape = layer as? CAShapeLayer, let path = shape.path, !path.isEmpty {
        let moved = CGMutablePath()
        path.applyWithBlock { e in
          let p = e.pointee.points
          switch e.pointee.type {
          case .moveToPoint: moved.move(to: toHost(p[0], layer))
          case .addLineToPoint: moved.addLine(to: toHost(p[0], layer))
          case .addQuadCurveToPoint: moved.addQuadCurve(to: toHost(p[1], layer), control: toHost(p[0], layer))
          case .addCurveToPoint: moved.addCurve(to: toHost(p[2], layer), control1: toHost(p[0], layer), control2: toHost(p[1], layer))
          case .closeSubpath: moved.closeSubpath()
          @unknown default: break
          }
        }
        let box = moved.boundingBoxOfPath
        shapes[Int(box.midX / cell) + Int(box.midY / cell) * columns, default: []].append(moved)
      } else if layer.contents != nil {
        let a = toHost(CGPoint(x: layer.bounds.minX, y: layer.bounds.minY), layer), b = toHost(CGPoint(x: layer.bounds.maxX, y: layer.bounds.maxY), layer)
        let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        if r.width > 0, r.width < cell { pictures[Int(r.midX / cell) + Int(r.midY / cell) * columns] = r }
      }
      for sub in layer.sublayers ?? [] { walk(sub) }
    }
    walk(top)
    var out: [String] = []
    for (i, item) in items.enumerated() {
      let origin = CGPoint(x: CGFloat(i % columns) * cell + inset, y: CGFloat(i / columns) * cell + inset)
      let frame = NSHostingView(rootView: Image(systemName: item.name).font(.system(size: item.size, weight: font(item.weight))).fixedSize()).fittingSize
      if let paths = shapes[i] {
        let back = CGAffineTransform(translationX: -origin.x, y: -origin.y)
        let joined = CGMutablePath()
        for p in paths { joined.addPath(p, transform: back) }
        let kind = paths.count == 1 ? "S" : "S\(paths.count)"
        out.append(line(item, frame: frame, kind: kind, box: joined.boundingBoxOfPath, path: wantsPath(item) ? joined : nil))
      } else if let r = pictures[i] {
        out.append(line(item, frame: frame, kind: "I", box: r.offsetBy(dx: -origin.x, dy: -origin.y)))
      } else {
        out.append(line(item, frame: frame, kind: "-", box: nil))
      }
    }
    return out
  }
}
