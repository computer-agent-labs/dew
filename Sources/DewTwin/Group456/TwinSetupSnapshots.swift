import AppKit
import DewCore
import ImageIO

/// The stand-in desktop under the sign-in and setup card in snapshots (DevTools/UIScenarios+SwiftUI.swift's
/// `SetupStandInDesktop`, in AppKit): the Mac's purple wallpaper (what the design mocks were rendered over), filling the
/// window (aspect fill, clipped), else the shell's stand-in (`TwinStandInDesktop`). The card fills its window, so this
/// only shows through its glass. Never hit.
@MainActor
final class TwinSetupStandInDesktop: NSView {
  /// The wallpaper's file (a 6016 × 6016 HEIC on macOS 26 and 27).
  private static let wallpaperURL: URL? = ["Mac Purple.heic", "Mac Purple.png"].lazy
    .map { URL(fileURLWithPath: "/System/Library/Desktop Pictures/\($0)") }
    .first { FileManager.default.fileExists(atPath: $0.path) }

  /// The wallpaper decoded at `pixels` on its longer side: what an aspect fill of the window shows, pixel for pixel, without
  /// the whole 6016 × 6016 picture in memory (it was rasterised at that size in half float, 1.4 s at launch).
  private static func wallpaper(pixels: CGFloat) -> CGImage? {
    guard let url = wallpaperURL, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                    kCGImageSourceCreateThumbnailWithTransform: true,
                                    kCGImageSourceThumbnailMaxPixelSize: max(1, Int(pixels.rounded(.up)))]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
  }
  private var decodedPixels: CGFloat = 0

  private let picture = TwinStillLayer()
  private let fallback: TwinStandInDesktop?

  override init(frame frameRect: NSRect) {
    fallback = TwinSetupStandInDesktop.wallpaperURL == nil ? TwinStandInDesktop() : nil
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.masksToBounds = true
    if let fallback {
      addSubview(fallback)
    } else {
      picture.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull()]
      picture.contentsGravity = .resizeAspectFill
      layer?.addSublayer(picture)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func layout() {
    super.layout()
    fallback?.frame = bounds
    guard fallback == nil else { return }
    let scale = window?.backingScaleFactor ?? 2
    picture.frame = bounds
    // A square picture filling the window: as many pixels on a side as the window's longer side has.
    let needed = max(bounds.width, bounds.height) * scale
    guard needed > 0, needed > decodedPixels, let image = Self.wallpaper(pixels: needed) else { return }
    decodedPixels = needed
    picture.contents = image
  }
}
