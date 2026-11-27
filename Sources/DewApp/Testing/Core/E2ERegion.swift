#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// Process-start and screen-region helpers (moved out of UIEmptyWorkspaceTests.swift): SwiftUI-free, so the AppKit twin
// (docs/app-ui.md) shares it.

enum E2EProcessStart {
  /// Process start time (kinfo_proc), for "how long after launch" logs.
  static var date: Date {
    var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return Date() }
    let tv = info.kp_proc.p_starttime
    return Date(timeIntervalSince1970: TimeInterval(tv.tv_sec) + TimeInterval(tv.tv_usec) / 1e6)
  }
}

/// RGBA pixels of a window-coordinates rect (bottom-left origin) cut out of a window capture, in sRGB.
struct E2ERegion {
  let pixels: [UInt8]
  let count: Int
  /// Where the region lies in the capture (pixels, top-left origin), the capture's scale, and the window height (points)
  /// the capture's top is at, for reading pixels at window points.
  private let frame: CGRect
  private let scale: CGFloat
  private let windowHeight: CGFloat

  @MainActor
  init?(_ image: CGImage, _ rect: NSRect, windowHeight: CGFloat, scale: CGFloat) {
    let px = CGRect(x: rect.minX * scale, y: (windowHeight - rect.maxY) * scale, width: rect.width * scale, height: rect.height * scale).integral
      .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
    guard !px.isEmpty, let crop = image.cropping(to: px), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    frame = px
    self.scale = scale
    self.windowHeight = windowHeight
    let width = Int(px.width), height = Int(px.height)
    var buf = [UInt8](repeating: 0, count: width * height * 4)
    let drawnOK = buf.withUnsafeMutableBytes { raw -> Bool in
      guard let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
      ctx.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    guard drawnOK else { return nil }
    pixels = buf
    count = width * height
  }

  private func pixel(_ i: Int) -> E2ECapture.Pixel {
    E2ECapture.Pixel(r: Int(pixels[i * 4]), g: Int(pixels[i * 4 + 1]), b: Int(pixels[i * 4 + 2]), a: Int(pixels[i * 4 + 3]))
  }

  /// The most common colour (quantised to 8 levels per channel), i.e. the background.
  var dominant: E2ECapture.Pixel {
    var counts: [Int: Int] = [:]
    for i in 0..<count { counts[(Int(pixels[i * 4]) >> 3) << 10 | (Int(pixels[i * 4 + 1]) >> 3) << 5 | Int(pixels[i * 4 + 2]) >> 3, default: 0] += 1 }
    let key = counts.max { $0.value < $1.value }?.key ?? 0
    return E2ECapture.Pixel(r: (key >> 10 & 31) << 3 | 4, g: (key >> 5 & 31) << 3 | 4, b: (key & 31) << 3 | 4)
  }

  /// Share of pixels differing from the dominant colour by more than `tolerance` in some channel.
  func fractionDiffering(fromDominant tolerance: Int) -> Double {
    let bg = dominant
    return Double((0..<count).filter { !pixel($0).close(to: bg, tolerance: tolerance) }.count) / Double(max(count, 1))
  }

  /// `rect` of `window` from a capture of it (`E2ECapture.windowImage`), measured from the image's bottom: a titled
  /// window's image has its title bar strip above the content.
  @MainActor
  init?(_ image: CGImage, _ window: NSWindow, _ rect: NSRect) {
    let scale = CGFloat(image.width) / window.frame.width
    self.init(image, rect, windowHeight: CGFloat(image.height) / scale, scale: scale)
  }

  /// `rect` of `window` (window points, origin bottom left) cut out of a capture of it, measured as `init(_:_:_:)` does.
  @MainActor
  static func crop(_ image: CGImage, _ window: NSWindow, _ rect: NSRect) -> CGImage? {
    let scale = CGFloat(image.width) / window.frame.width
    let top = CGFloat(image.height) / scale
    let px = CGRect(x: rect.minX * scale, y: (top - rect.maxY) * scale, width: rect.width * scale, height: rect.height * scale).integral
      .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return image.cropping(to: px)
  }

  /// The pixel under `point` (window points), when it's in the region.
  func pixel(at point: NSPoint) -> E2ECapture.Pixel? {
    let x = Int((point.x * scale).rounded(.down) - frame.minX), y = Int(((windowHeight - point.y) * scale).rounded(.down) - frame.minY)
    guard x >= 0, y >= 0, x < Int(frame.width), y < Int(frame.height) else { return nil }
    return pixel(y * Int(frame.width) + x)
  }

  /// The region's pixels whose centres lie in `rect` (window points), each with its centre.
  func pixels(in rect: NSRect) -> [(NSPoint, E2ECapture.Pixel)] {
    let width = Int(frame.width)
    var out: [(NSPoint, E2ECapture.Pixel)] = []
    for i in 0..<count {
      let center = NSPoint(x: (frame.minX + CGFloat(i % width) + 0.5) / scale, y: windowHeight - (frame.minY + CGFloat(i / width) + 0.5) / scale)
      if rect.contains(center) { out.append((center, pixel(i))) }
    }
    return out
  }

  /// Share of pixels differing from the same pixel of `other` (same size) by more than `tolerance`.
  func fractionDiffering(from other: E2ERegion, by tolerance: Int) -> Double {
    guard other.count == count else { return 1 }
    return Double((0..<count).filter { !pixel($0).close(to: other.pixel($0), tolerance: tolerance) }.count) / Double(max(count, 1))
  }
}
