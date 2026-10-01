import AppKit
import XCTest
@testable import DewCore

final class FaviconFetchTests: XCTestCase {
  func testBase64DataURL() throws {
    let png = FaviconTestImages.png(width: 32, height: 32)
    let url = try XCTUnwrap(URL(string: "data:image/png;base64,\(png.base64EncodedString())"))
    XCTAssertEqual(FaviconFetch.payload(ofDataURL: url), png)
    XCTAssertNotNil(FaviconFetch.payload(ofDataURL: url).flatMap { IconDecoding.image(from: $0) })
  }

  func testBase64IsLenient() throws {
    let bytes = Data([0xFB, 0xFF, 0xBF, 0x00, 0x10])   // "+/+/ABA=" in base64, "-_-_ABA" in base64url
    for body in ["%2B%2F%2B%2FABA%3D", "-_-_ABA", "+/+/%0AABA", "+/+/ABA"] {
      let url = try XCTUnwrap(URL(string: "data:image/png;BASE64,\(body)"), body)
      XCTAssertEqual(FaviconFetch.payload(ofDataURL: url), bytes, body)
    }
  }

  func testPercentEncodedSVGDataURL() throws {
    let svg = ##"<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><rect width="16" height="16" fill="#f60"/></svg>"##
    let escaped = try XCTUnwrap(svg.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
    let url = try XCTUnwrap(URL(string: "data:image/svg+xml,\(escaped)"))
    XCTAssertEqual(FaviconFetch.payload(ofDataURL: url), Data(svg.utf8))
    XCTAssertNotNil(FaviconFetch.payload(ofDataURL: url).flatMap { IconDecoding.image(from: $0) })
  }

  func testNotADataURL() throws {
    XCTAssertNil(FaviconFetch.payload(ofDataURL: try XCTUnwrap(URL(string: "https://example.com/favicon.ico"))))
    XCTAssertNil(FaviconFetch.payload(ofDataURL: try XCTUnwrap(URL(string: "data:image/png;base64"))))
  }

  func testRetryRules() {
    for code in [URLError.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed] {
      XCTAssertEqual(FaviconFetch.retry(after: URLError(code)), .untilOnline, "\(code)")
    }
    for code in [URLError.timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .secureConnectionFailed] {
      XCTAssertEqual(FaviconFetch.retry(after: URLError(code)), .brief, "\(code): a dead site gets two more tries, not the ladder")
    }
    for code in [URLError.badURL, .unsupportedURL, .cancelled, .fileDoesNotExist] {
      XCTAssertEqual(FaviconFetch.retry(after: URLError(code)), .never, "\(code)")
    }
    XCTAssertEqual(FaviconFetch.retry(after: CocoaError(.fileReadCorruptFile)), .never)
    XCTAssertEqual(FaviconFetch.retry(afterStatus: 503), .brief)
    XCTAssertEqual(FaviconFetch.retry(afterStatus: 429), .brief)
    XCTAssertEqual(FaviconFetch.retry(afterStatus: 408), .brief)
    XCTAssertEqual(FaviconFetch.retry(afterStatus: 404), .never)
    XCTAssertEqual(FaviconFetch.retry(afterStatus: 200), .never)
  }
}

enum FaviconTestImages {
  /// A solid PNG of the given size and colour.
  static func png(width: Int, height: Int, red: CGFloat = 1, green: CGFloat = 0.4, blue: CGFloat = 0) -> Data {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
  }

  static func image(width: Int = 32, height: Int = 32, red: CGFloat = 1, green: CGFloat = 0.4, blue: CGFloat = 0) -> NSImage {
    IconDecoding.image(from: png(width: width, height: height, red: red, green: green, blue: blue))!
  }

  /// The red component (0–255) of the image's centre pixel.
  static func red(of image: NSImage) -> Int? {
    guard let rep = image.representations.first as? NSBitmapImageRep ?? image.cgImage(forProposedRect: nil, context: nil, hints: nil).map(NSBitmapImageRep.init(cgImage:)),
          let color = rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)?.usingColorSpace(.sRGB) else { return nil }
    return Int((color.redComponent * 255).rounded())
  }
}
