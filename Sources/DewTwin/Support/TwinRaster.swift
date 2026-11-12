import AppKit

/// Draws into a bitmap at the screen's scale, in an appearance (dynamic colours resolve to it), for a layer's contents.
@MainActor
enum TwinRaster {
  static func draw(size: CGSize, scale: CGFloat, appearance: NSAppearance, _ body: () -> Void) -> CGImage? {
    guard size.width > 0, size.height > 0,
          let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(ceil(size.width * scale)), pixelsHigh: Int(ceil(size.height * scale)),
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    rep.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    appearance.performAsCurrentDrawingAppearance { body() }
    NSGraphicsContext.restoreGraphicsState()
    return rep.cgImage
  }
}
