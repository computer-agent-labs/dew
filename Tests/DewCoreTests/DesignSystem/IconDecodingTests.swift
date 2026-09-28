import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import DewCore

final class IconDecodingTests: XCTestCase {
  private func png(width: Int, height: Int) -> Data {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(srgbRed: 1, green: 0.4, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    CGImageDestinationFinalize(destination)
    return data as Data
  }

  func testLargeIconsAreDecodedSmall() throws {
    let image = try XCTUnwrap(IconDecoding.image(from: png(width: 2880, height: 2880)))
    let rep = try XCTUnwrap(image.representations.first)
    XCTAssertEqual(rep.pixelsWide, IconDecoding.maxPixelSize)
    XCTAssertEqual(rep.pixelsHigh, IconDecoding.maxPixelSize)
    XCTAssertEqual(image.size, NSSize(width: 48, height: 48), "points at 2×")
  }

  func testAspectRatioKeptAndSmallIconsNotUpscaled() throws {
    let wide = try XCTUnwrap(IconDecoding.image(from: png(width: 1000, height: 500))?.representations.first)
    XCTAssertEqual(wide.pixelsWide, 96)
    XCTAssertEqual(wide.pixelsHigh, 48)
    let small = try XCTUnwrap(IconDecoding.image(from: png(width: 32, height: 32))?.representations.first)
    XCTAssertEqual(small.pixelsWide, 32)
  }

  func testSVGIsRenderedIntoASmallBitmap() throws {
    let svg = ##"<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="512" viewBox="0 0 2 1"><rect width="2" height="1" fill="#f60"/></svg>"##
    let image = try XCTUnwrap(IconDecoding.image(from: Data(svg.utf8)))
    let rep = try XCTUnwrap(image.representations.first as? NSBitmapImageRep)
    XCTAssertEqual(rep.pixelsWide, 96)
    XCTAssertEqual(rep.pixelsHigh, 48)
  }

  func testGarbageIsNil() {
    XCTAssertNil(IconDecoding.image(from: Data("not an image".utf8)))
  }
}
