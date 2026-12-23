import CoreImage
import XCTest
@testable import DewCore

final class PictureBlurTests: XCTestCase {
  /// The blur draws what Core Image's does, within a level, at the pressed-in tile's and the folder card's sigmas at 1x
  /// and 2x: black and white strokes at their light and dark strengths, cut off by the picture's edges as well.
  func testMatchesCoreImagesGaussianWithinALevel() throws {
    let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    let reference = CIContext(options: [.workingColorSpace: space, .outputColorSpace: space])
    let inks: [(name: String, white: CGFloat, alpha: CGFloat)] = [
      ("light shadow", 0, 0.14), ("dark shadow", 0, 0.55), ("light rim", 1, 0.9), ("dark rim", 1, 0.16),
    ]
    let extent = CGRect(x: 0, y: 0, width: 96, height: 70)
    for ink in inks {
      let context = try XCTUnwrap(bitmap(extent.size, space))
      context.setStrokeColor(CGColor(srgbRed: ink.white, green: ink.white, blue: ink.white, alpha: ink.alpha))
      context.setLineWidth(6)
      context.addPath(CGPath(roundedRect: CGRect(x: 14, y: -8, width: 60, height: 58), cornerWidth: 16, cornerHeight: 16, transform: nil))
      context.strokePath()
      let sharp = try XCTUnwrap(context.makeImage())
      for sigma in [1.5, 1.6, 2, 3, 3.2, 4] {
        let blurred = try XCTUnwrap(PictureBlur.gaussian(sharp, sigma: sigma))
        let expected = try XCTUnwrap(reference.createCGImage(
          CIImage(cgImage: sharp).applyingGaussianBlur(sigma: sigma).cropped(to: extent), from: extent))
        let difference = try zip(pixels(blurred, space), pixels(expected, space)).map { abs(Int($0) - Int($1)) }.max()
        XCTAssertLessThanOrEqual(try XCTUnwrap(difference), 1, "\(ink.name), sigma \(sigma)")
      }
    }
  }

  private func bitmap(_ size: CGSize, _ space: CGColorSpace) -> CGContext? {
    CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: Int(size.width) * 4,
              space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
  }

  private func pixels(_ image: CGImage, _ space: CGColorSpace) throws -> [UInt8] {
    let size = CGSize(width: image.width, height: image.height)
    let context = try XCTUnwrap(bitmap(size, space))
    context.draw(image, in: CGRect(origin: .zero, size: size))
    return Array(UnsafeRawBufferPointer(start: try XCTUnwrap(context.data), count: image.width * image.height * 4))
  }
}
