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

  // Pixel sizes come from the CGImage: an NSImage made from one reports its rep's pixels at the screen's scale (half on 1x).
  private func thumbnail(width: Int, height: Int) throws -> CGImage {
    try XCTUnwrap(IconDecoding.thumbnail(from: png(width: width, height: height), maxPixelSize: IconDecoding.maxPixelSize))
  }

  func testLargeIconsAreDecodedSmall() throws {
    let thumbnail = try thumbnail(width: 2880, height: 2880)
    XCTAssertEqual(thumbnail.width, IconDecoding.maxPixelSize)
    XCTAssertEqual(thumbnail.height, IconDecoding.maxPixelSize)
    let image = try XCTUnwrap(IconDecoding.image(from: png(width: 2880, height: 2880)))
    XCTAssertEqual(image.size, NSSize(width: 48, height: 48), "points at 2×")
  }

  func testAspectRatioKeptAndSmallIconsNotUpscaled() throws {
    let wide = try thumbnail(width: 1000, height: 500)
    XCTAssertEqual(wide.width, 96)
    XCTAssertEqual(wide.height, 48)
    XCTAssertEqual(try thumbnail(width: 32, height: 32).width, 32)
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
