import Accelerate
import CoreGraphics
import Foundation

/// A Gaussian blur of a small picture on the CPU, for pictures drawn on the main thread. It draws what Core Image's
/// `CIGaussianBlur` does (within 1 of 255 levels) without a `CIContext`, whose making loads Metal's shader archives from
/// disk behind a lock other processes share, so it can hold the thread that asks for as long as one of them does.
public enum PictureBlur {
  /// `image` blurred by `sigma` pixels, the same size, in premultiplied sRGB. Clear past its edges, as Core Image has it.
  public nonisolated static func gaussian(_ image: CGImage, sigma: Double) -> CGImage? {
    let width = image.width, height = image.height, rowBytes = width * 4
    guard sigma > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: rowBytes, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let data = context.data else { return nil }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

    // Core Image's own weights: the curve's area over each pixel, not its height at the middle, 3 sigma each way.
    let reach = Int((sigma * 3).rounded(.up)), spread = sigma * 2.0.squareRoot()
    let kernel = (-reach...reach).map { Float((erf((Double($0) + 0.5) / spread) - erf((Double($0) - 0.5) / spread)) / 2) }
    let taps = UInt32(kernel.count)

    let count = rowBytes * height
    var pixels = [Float](repeating: 0, count: count), scratch = pixels
    let done = pixels.withUnsafeMutableBytes { a -> Bool in
      scratch.withUnsafeMutableBytes { b -> Bool in
        func buffer(_ data: UnsafeMutableRawPointer?, width: Int, rowBytes: Int) -> vImage_Buffer {
          vImage_Buffer(data: data, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: rowBytes)
        }
        // The same memory twice: a plane of every channel's value to convert, whole RGBA pixels to blur.
        var bytes = buffer(data, width: rowBytes, rowBytes: rowBytes), plane = buffer(a.baseAddress, width: rowBytes, rowBytes: rowBytes * 4)
        var from = buffer(a.baseAddress, width: width, rowBytes: rowBytes * 4), to = buffer(b.baseAddress, width: width, rowBytes: rowBytes * 4)
        let clear: [Float] = [0, 0, 0, 0], fill = vImage_Flags(kvImageBackgroundColorFill)
        return vImageConvert_Planar8toPlanarF(&bytes, &plane, 1, 0, 0) == kvImageNoError
          && vImageConvolve_ARGBFFFF(&from, &to, nil, 0, 0, kernel, 1, taps, clear, fill) == kvImageNoError
          && vImageConvolve_ARGBFFFF(&to, &from, nil, 0, 0, kernel, taps, 1, clear, fill) == kvImageNoError
          && vImageConvert_PlanarFtoPlanar8(&plane, &bytes, 1, 0, 0) == kvImageNoError
      }
    }
    return done ? context.makeImage() : nil
  }
}
