import AppKit
import XCTest
@testable import DewCore

/// The tab-drag preview's layout (`TabDragPreviewLayout`, which the AppKit app's drag preview lays itself out by): its
/// panel holds whatever the preview draws past its card (count badge, stacked card, shadows).
@MainActor
final class FloatingChromeRenderTests: XCTestCase {
  private typealias L = TabDragPreviewLayout

  func testDragPanelHoldsTheWholePreview() {
    for sidebarWidth in stride(from: CGFloat(150), through: 400, by: 25) {
      let rowWidth = L.rowWidth(sidebarWidth: sidebarWidth)
      let panel = CGRect(origin: .zero, size: L.panelSize(rowWidth: rowWidth))
      let card = L.rowCardFrame(rowWidth: rowWidth)
      let badge = L.rowBadgeFrame(rowWidth: rowWidth)
      let shadowRoom = card.insetBy(dx: -3, dy: -3)
      let stacked = card.offsetBy(dx: L.rowStackOffset, dy: L.rowStackOffset).insetBy(dx: -3, dy: -3)
      let mini = L.miniWindowFrame(rowWidth: rowWidth)
      let miniStacked = mini.offsetBy(dx: L.miniWindowStackOffset, dy: L.miniWindowStackOffset).insetBy(dx: -3, dy: -3)
      for (name, rect) in [("badge", badge), ("card shadow", shadowRoom), ("stacked card", stacked),
                           ("mini window", mini.insetBy(dx: -3, dy: -3)), ("stacked mini window", miniStacked)] {
        XCTAssertTrue(panel.contains(rect), "\(name) \(rect) outside panel \(panel) (sidebar \(sidebarWidth))")
      }
      // Badge: centred on the card's right edge, top-aligned with the card.
      XCTAssertEqual(badge.midX, card.maxX)
      XCTAssertEqual(badge.minY, card.minY)
      // The row's vertical midpoint stays on the cursor (old panel origin `mouse − (w/2, h − 18)`).
      XCTAssertEqual(L.cursorOffsetFromTop, card.midY)
      XCTAssertEqual(card.midX, panel.midX)
    }
  }
}

/// RGBA (premultiplied) pixels of a rendered image, top-left origin; positions in points.
struct RenderedImage {
  struct Pixel {
    var r, g, b, alpha: Double
    func isClose(to other: Pixel, tolerance: Double) -> Bool {
      abs(r - other.r) <= tolerance && abs(g - other.g) <= tolerance && abs(b - other.b) <= tolerance
    }
  }

  let width: Int
  let height: Int
  let scale: CGFloat
  private let bytes: [UInt8]

  init?(_ image: CGImage, scale: CGFloat) {
    let (w, h) = (image.width, image.height)
    var data = [UInt8](repeating: 0, count: w * h * 4)
    let drawn = data.withUnsafeMutableBytes { buffer -> Bool in
      guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
      return true
    }
    guard drawn else { return nil }
    width = w
    height = h
    self.scale = scale
    bytes = data
  }

  var bounds: CGRect { CGRect(x: 0, y: 0, width: CGFloat(width) / scale, height: CGFloat(height) / scale) }

  func alpha(x: Int, y: Int) -> Double { Double(bytes[(y * width + x) * 4 + 3]) / 255 }

  func pixel(x: Int, y: Int) -> Pixel {
    let i = (y * width + x) * 4
    let a = Double(bytes[i + 3]) / 255
    guard a > 0 else { return Pixel(r: 0, g: 0, b: 0, alpha: 0) }
    return Pixel(r: Double(bytes[i]) / 255 / a, g: Double(bytes[i + 1]) / 255 / a, b: Double(bytes[i + 2]) / 255 / a, alpha: a)
  }

  /// Pixel under the point `p` (points, top-left origin).
  func pixel(at p: CGPoint) -> Pixel {
    let x = min(max(Int((p.x * scale).rounded(.down)), 0), width - 1)
    let y = min(max(Int((p.y * scale).rounded(.down)), 0), height - 1)
    return pixel(x: x, y: y)
  }

  /// Bounding box (points) of the pixels matching `predicate`, optionally only within `region` (points).
  func boundingBox(in region: CGRect? = nil, where predicate: (Pixel) -> Bool) -> CGRect? {
    let area = (region ?? bounds).intersection(bounds)
    let xs = Int((area.minX * scale).rounded(.down))..<Int((area.maxX * scale).rounded(.up))
    let ys = Int((area.minY * scale).rounded(.down))..<Int((area.maxY * scale).rounded(.up))
    var minX = Int.max, minY = Int.max, maxX = Int.min, maxY = Int.min
    for y in ys {
      for x in xs where predicate(pixel(x: x, y: y)) {
        minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
      }
    }
    guard minX <= maxX else { return nil }
    return CGRect(x: CGFloat(minX) / scale, y: CGFloat(minY) / scale,
                  width: CGFloat(maxX - minX + 1) / scale, height: CGFloat(maxY - minY + 1) / scale)
  }
}
