#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The pixel suites' layer logs: where a glyph or a view went in a window, to the fraction of a pixel.
@MainActor
enum PixelLayers {
  /// Every drawn layer (contents, or a shape layer's path) inside `rect` (window points, y down from the window's top),
  /// one line each: its kind, its box in the window (y down, 3 decimals), its layer class. So a log says where a glyph
  /// went, to the fraction of a pixel (the translator's glyph and the icon picker's cells on macOS 27).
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
}
