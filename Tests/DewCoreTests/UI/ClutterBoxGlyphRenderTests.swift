import AppKit
import SwiftUI
import XCTest
@testable import DewCore

/// The All workspaces tile's box (`ClutterBoxGlyph`), drawn off-screen (`ImageRenderer`) shut and open: whole inside
/// its square, its pieces kept apart by their halos, and the lid and clutter really moving when it opens. Each render
/// is attached to the test result for a look.
@MainActor
final class ClutterBoxGlyphRenderTests: XCTestCase {
  private let size: CGFloat = 96

  func testTheBoxDrawsWholeShutAndOpen() throws {
    for open in [false, true] {
      let ink = try XCTUnwrap(inkBounds(render(open: open)), "open \(open): no ink")
      // Inside its square, not touching the edge (a spring overshoot still fits).
      XCTAssertTrue(CGRect(x: 1, y: 1, width: size * 2 - 2, height: size * 2 - 2).contains(ink), "open \(open): \(ink) leaves the square")
      // It fills most of it, as a symbol does.
      XCTAssertGreaterThan(ink.width, size * 2 * 0.55, "open \(open): \(ink) too narrow")
    }
  }

  func testOpeningLiftsTheLidAndTheClutter() throws {
    let shut = try XCTUnwrap(inkBounds(render(open: false)))
    let open = try XCTUnwrap(inkBounds(render(open: true)))
    // The lid tips up and lifts: the ink reaches higher.
    XCTAssertLessThan(open.minY, shut.minY - 4, "shut \(shut) open \(open)")
    // The box stays put: same bottom.
    XCTAssertEqual(open.maxY, shut.maxY, accuracy: 1)
  }

  /// The halos: between the box's top edge and the ball sitting on it there is a clear gap, not one blob.
  func testThePiecesStayApart() throws {
    let image = try render(open: false)
    let scale = size * 2 / 24
    // Straight down through the ball's centre (7.8 in the drawing): ball ink, then a gap, then the box's top edge (11).
    // (The drawing sits 1 pt low in its square.)
    let x = Int(7.8 * scale)
    let column = (Int(9.6 * scale)...Int(13 * scale)).map { alpha(image, x: x, y: $0) }
    let gap = column.drop { $0 > 0.5 }.prefix { $0 < 0.1 }.count
    XCTAssertGreaterThanOrEqual(gap, Int(scale * 0.6), "no gap between the ball and the box: \(column)")
  }

  /// The still box (`DewSymbol.clutterBox`) is a real symbol: it sizes with the font, like an SF Symbol, and draws.
  func testTheStillBoxIsASymbolThatSizesWithTheFont() throws {
    var heights: [CGFloat] = []
    for points: CGFloat in [16, 64] {
      let renderer = ImageRenderer(content: DewImage.symbol(.clutterBox).font(.system(size: points)).foregroundStyle(Color.black)
        .padding(4))
      renderer.scale = 2
      let image = try XCTUnwrap(renderer.cgImage, "\(points) pt")
      let ink = try XCTUnwrap(inkBounds(image), "\(points) pt: no ink")
      heights.append(ink.height)
      if points == 64 {
        let attachment = XCTAttachment(image: NSImage(cgImage: image, size: NSSize(width: image.width / 2, height: image.height / 2)))
        attachment.name = "clutter-box-symbol"
        attachment.lifetime = .keepAlways
        add(attachment)
      }
    }
    XCTAssertEqual(heights[1] / heights[0], 4, accuracy: 0.4, "ink heights \(heights)")
  }

  // MARK: Helpers

  private func render(open: Bool) throws -> CGImage {
    let renderer = ImageRenderer(content: ClutterBoxGlyph(open: open, size: size).foregroundStyle(Color.black))
    renderer.scale = 2
    let image = try XCTUnwrap(renderer.cgImage)
    let attachment = XCTAttachment(image: NSImage(cgImage: image, size: NSSize(width: size, height: size)))
    attachment.name = "clutter-box-\(open ? "open" : "shut")"
    attachment.lifetime = .keepAlways
    add(attachment)
    return image
  }

  private func alpha(_ image: CGImage, x: Int, y: Int) -> CGFloat {
    let rep = NSBitmapImageRep(cgImage: image)
    return rep.colorAt(x: x, y: y)?.alphaComponent ?? 0
  }

  private func inkBounds(_ image: CGImage) -> CGRect? {
    let rep = NSBitmapImageRep(cgImage: image)
    var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
    for y in 0..<rep.pixelsHigh {
      for x in 0..<rep.pixelsWide where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.3 {
        minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
      }
    }
    guard maxX >= 0 else { return nil }
    return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
  }
}
