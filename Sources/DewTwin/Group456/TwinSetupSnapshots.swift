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

  /// The wallpaper at its own size, decoded once it first shows (only while a stand-in desktop shows: snapshots and E2E).
  /// Shrunk by Core Animation with mipmaps (`trilinear`), as today's SwiftUI `Image` draws it: decoded small by ImageIO
  /// (a thumbnail at the window's pixels), every pixel of it came out a level off today's.
  private static let wallpaper: CGImage? = wallpaperURL.flatMap { url in
    CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
  }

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
      picture.contentsGravity = .resize
      picture.minificationFilter = .trilinear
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
    guard let image = Self.wallpaper else { return }
    if picture.contents == nil { picture.contents = image }
    let aspect = CGFloat(image.width) / CGFloat(max(1, image.height))
    // Aspect fill from the top left corner, not centred: today's `Image.resizable().aspectRatio(contentMode: .fill)` grows
    // past the window in RootView's top-leading ZStack and is cut by the window, so the window shows the picture's top
    // left (a 1200 × 680 window: its top 680 rows of a 1200 × 1200 fill; centred, the twin's was 260 pt lower).
    let fill = max(bounds.width, bounds.height * aspect)
    picture.frame = CGRect(x: 0, y: 0, width: fill, height: fill / aspect)
  }
}
