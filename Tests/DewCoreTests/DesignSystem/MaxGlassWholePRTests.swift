import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import DewCore

/// The max glass twin's checks: each window answers its own opacity, a Centre picture is
/// laid out at its own screen's scale, a photo's orientation is applied, a glaze landing wakes only the windows that
/// asked for it and a picture file's facts are read once per version, and glass hosted in a view of its own follows its
/// window's wallpaper state. Runs with `make test` (and the lab's `make test GLASS=lab`).
@MainActor
final class MaxGlassWholePRTests: XCTestCase {
  private let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

  private func makeWindow(opaque: Bool) -> NSWindow {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.borderless],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.isOpaque = opaque
    return window
  }

  // MARK: Opacity per window

  func testEachWindowAnswersItsOwnOpacityWhicheverChangedLast() {
    let opaque = makeWindow(opaque: true), seeThrough = makeWindow(opaque: false)
    XCTAssertNotEqual(opaque.windowNumber, seeThrough.windowNumber)
    defer {
      MaxGlassWallpaperView.shown[opaque.windowNumber] = nil
      MaxGlassWallpaperView.shown[seeThrough.windowNumber] = nil
    }
    let shows = [ObjectIdentifier(opaque): "wallpaper", ObjectIdentifier(seeThrough): "live"]
    // Both orders: the window that changed last never decides for the other one.
    for order in [[opaque, seeThrough], [seeThrough, opaque]] {
      for window in order {
        MaxGlassWallpaperView.shown[window.windowNumber] = .init(shows: shows[ObjectIdentifier(window)]!, why: "test", brief: "")
      }
      XCTAssertTrue(MaxGlassWallpaperView.liesOpaque(opaque), "the opaque window keeps its command bar host opaque")
      XCTAssertFalse(MaxGlassWallpaperView.liesOpaque(seeThrough), "the see-through window's host never claims opacity")
    }
    // The picture drawn in a see-through window (`seethrough`): not opaque.
    MaxGlassWallpaperView.shown[seeThrough.windowNumber] = .init(shows: "wallpaper", why: "test", brief: "")
    XCTAssertFalse(MaxGlassWallpaperView.liesOpaque(seeThrough))
    // A window gone from the book (its view left), or one with no wallpaper view (a mini-window, opaque by AppKit's
    // default): no.
    MaxGlassWallpaperView.shown[opaque.windowNumber] = nil
    XCTAssertFalse(MaxGlassWallpaperView.liesOpaque(opaque))
    XCTAssertFalse(MaxGlassWallpaperView.liesOpaque(makeWindow(opaque: true)))
    XCTAssertFalse(MaxGlassWallpaperView.liesOpaque(nil))
  }

  // MARK: A Centre picture at its own screen's scale

  private func solidImage(width: Int, height: Int, red: Bool = true) throws -> CGImage {
    let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.setFillColor(red ? CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1) : CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return try XCTUnwrap(ctx.makeImage())
  }

  /// RGBA8 pixels, row 0 the top.
  private func pixels(_ image: CGImage) throws -> (bytes: [UInt8], width: Int, height: Int) {
    let width = image.width, height = image.height
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    try bytes.withUnsafeMutableBytes { buffer in
      let ctx = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                        bytesPerRow: width * 4, space: srgb,
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
    return (bytes, width, height)
  }

  private func isRed(_ p: (bytes: [UInt8], width: Int, height: Int), x: Int, y: Int) -> Bool {
    let i = (y * p.width + x) * 4
    return p.bytes[i] > 200 && p.bytes[i + 1] < 60 && p.bytes[i + 2] < 60
  }

  /// The red picture's size on the laid-out canvas, in pixels.
  private func redSize(_ image: CGImage) throws -> CGSize {
    let p = try pixels(image)
    var columns = Set<Int>(), rows = Set<Int>()
    for y in 0..<p.height { for x in 0..<p.width where isRed(p, x: x, y: y) { columns.insert(x); rows.insert(y) } }
    return CGSize(width: columns.count, height: rows.count)
  }

  func testACentredPictureIsLaidOutAtItsOwnScreensScale() throws {
    // A 200×100 px picture, centred on a 400×200 pt screen laid out at 0.5 px a point (a 200×100 px canvas).
    let picture = try solidImage(width: 200, height: 100)
    func laid(scale: CGFloat) throws -> CGSize {
      let canvas = MaxGlassWallpaper.Canvas(what: .colour(CGColor(gray: 0, alpha: 1)), size: CGSize(width: 400, height: 200),
                                            space: srgb, scaling: .scaleNone, backingScale: scale)
      return try redSize(try XCTUnwrap(MaxGlassWallpaper.layOut(picture, canvas: canvas)))
    }
    // On a 1× screen its 200 px are 200 pt (100 px of canvas); on a 2× one 100 pt (50 px), whichever screen is main.
    // Within a pixel: centred at a half pixel, an edge row is only half covered.
    for (scale, expected) in [(CGFloat(1), CGSize(width: 100, height: 50)), (2, CGSize(width: 50, height: 25))] {
      let size = try laid(scale: scale)
      XCTAssertEqual(size.width, expected.width, accuracy: 1, "scale \(scale)")
      XCTAssertEqual(size.height, expected.height, accuracy: 1, "scale \(scale)")
    }
    // A canvas made for a screen takes that screen's scale, and the cache tells the two apart.
    let source = MaxGlassDesktop.Source.colour(red: 1, green: 0, blue: 0)
    for scale: CGFloat in [1, 2] {
      let canvas = try XCTUnwrap(MaxGlassWallpaper.Canvas(source, size: CGSize(width: 400, height: 200), backingScale: scale,
                                                          placement: .fill, space: srgb))
      XCTAssertEqual(canvas.backingScale, scale)
    }
    func base(_ scale: CGFloat) -> MaxGlassWallpaper.Base {
      MaxGlassWallpaper.Base(screen: 1, source: "centre", file: nil, size: CGSize(width: 400, height: 200), scale: scale,
                             space: "sRGB")
    }
    XCTAssertNotEqual(base(1), base(2))
  }

  // MARK: A photo's orientation

  /// A 40×20 px picture, its top-left quarter red and the rest blue, stored with EXIF orientation `orientation`.
  private func orientedFile(_ orientation: Int) throws -> URL {
    let ctx = try XCTUnwrap(CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
    ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 10, width: 20, height: 10))   // the top-left quarter (a context's y runs up)
    let image = try XCTUnwrap(ctx.makeImage())
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("maxglass-orient-\(orientation)-\(UUID()).tiff")
    let out = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(out, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
    XCTAssertTrue(CGImageDestinationFinalize(out))
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    return url
  }

  func testAPhotosOrientationIsAppliedAsTheDesktopShowsIt() throws {
    enum Corner { case topLeft, topRight, bottomLeft, bottomRight }
    // orientation → (upright size, where the stored top-left quarter shows).
    let cases: [(Int, CGSize, Corner)] = [
      (1, CGSize(width: 40, height: 20), .topLeft),
      (2, CGSize(width: 40, height: 20), .topRight),     // mirrored
      (3, CGSize(width: 40, height: 20), .bottomRight),  // turned half round
      (6, CGSize(width: 20, height: 40), .topRight),     // turned a quarter right: taller than wide
      (8, CGSize(width: 20, height: 40), .bottomLeft),   // turned a quarter left
    ]
    for (orientation, size, corner) in cases {
      let source = try XCTUnwrap(CGImageSourceCreateWithURL(try orientedFile(orientation) as CFURL, nil))
      let image = try XCTUnwrap(MaxGlassWallpaper.upright(source, at: 0), "orientation \(orientation)")
      XCTAssertEqual(CGSize(width: image.width, height: image.height), size, "orientation \(orientation)")
      let p = try pixels(image)
      let quarters: [Corner: (Int, Int)] = [.topLeft: (p.width / 4, p.height / 4), .topRight: (3 * p.width / 4, p.height / 4),
                                            .bottomLeft: (p.width / 4, 3 * p.height / 4),
                                            .bottomRight: (3 * p.width / 4, 3 * p.height / 4)]
      for (quarter, at) in quarters {
        XCTAssertEqual(isRed(p, x: at.0, y: at.1), quarter == corner, "orientation \(orientation), \(quarter)")
      }
    }
  }

  // MARK: Glaze landings and file reads

  func testAGlazeLandingWakesOnlyTheWindowsThatAskedForIt() {
    func base(_ screen: UInt32, _ source: String) -> MaxGlassWallpaper.Base {
      MaxGlassWallpaper.Base(screen: screen, source: source, file: nil, size: CGSize(width: 1512, height: 982), scale: 2,
                             space: "sRGB")
    }
    let mine = base(1, "Sequoia.heic fill"), otherSpace = base(1, "Tahoe.heic fill"), otherScreen = base(2, "Sequoia.heic fill")
    XCTAssertTrue(MaxGlassWallpaper.concerns(landed: mine, wanted: mine))
    XCTAssertFalse(MaxGlassWallpaper.concerns(landed: otherSpace, wanted: mine), "a picture glazed ahead for another Space")
    XCTAssertFalse(MaxGlassWallpaper.concerns(landed: otherScreen, wanted: mine), "another screen's")
    XCTAssertFalse(MaxGlassWallpaper.concerns(landed: mine, wanted: nil), "a window not on the desktop picture")
    XCTAssertTrue(MaxGlassWallpaper.concerns(landed: nil, wanted: mine), "a landing that names no desktop: everyone")
  }

  /// A TIFF of `count` blue images.
  private func tiff(images count: Int) throws -> Data {
    let data = NSMutableData()
    let out = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.tiff.identifier as CFString, count, nil))
    let image = try solidImage(width: 8, height: 8, red: false)
    for _ in 0..<count { CGImageDestinationAddImage(out, image, nil) }
    XCTAssertTrue(CGImageDestinationFinalize(out))
    return data as Data
  }

  func testAPictureFilesFactsAreReadOncePerVersion() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("maxglass-facts-\(UUID()).tiff")
    defer { try? FileManager.default.removeItem(at: url) }
    try tiff(images: 1).write(to: url)
    let before = MaxGlassDesktop.factsReads
    for _ in 0..<5 { XCTAssertEqual(MaxGlassDesktop.facts(url).count, 1) }
    XCTAssertEqual(MaxGlassDesktop.factsReads, before + 1, "five refreshes, one read")
    let first = try XCTUnwrap(MaxGlassDesktop.stamp(url))
    let modified = try XCTUnwrap(try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)

    // Written again in place of the old one, with its modification date put back (`cp -p`, a wallpaper app): a new
    // version all the same, read again (and glazed again: the picture's key names the version).
    try tiff(images: 2).write(to: url, options: .atomic)
    try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    XCTAssertNotEqual(MaxGlassDesktop.stamp(url), first)
    XCTAssertEqual(MaxGlassDesktop.facts(url).count, 2)
    XCTAssertEqual(MaxGlassDesktop.factsReads, before + 2)
    XCTAssertEqual(MaxGlassDesktop.facts(url).count, 2)
    XCTAssertEqual(MaxGlassDesktop.factsReads, before + 2)

    // A file that isn't there: nothing, and nothing kept.
    let missing = url.deletingLastPathComponent().appendingPathComponent("maxglass-none-\(UUID()).heic")
    XCTAssertNil(MaxGlassDesktop.stamp(missing))
    XCTAssertEqual(MaxGlassDesktop.facts(missing).count, 0)
  }

  // MARK: Glass in a hosting view of its own

  private func liveGlassCount(in view: NSView) -> Int {
    (view is MaxGlassView ? 1 : 0) + view.subviews.reduce(0) { $0 + liveGlassCount(in: $1) }
  }

  func testHostedGlassOverTheDesktopFollowsItsWindowsWallpaperState() throws {
    guard #available(macOS 26, *) else { throw XCTSkip("our glass needs macOS 26") }
    try XCTSkipUnless(MaxGlass.mode == .own && MaxGlassBackdrop.shared.backdrop == .wallpaper, "our glass, wallpaper style")
    let state = MaxGlassHostState()
    let window = makeWindow(opaque: true)
    let host = NSHostingView(rootView: Color.clear.frame(width: 120, height: 40)
      .liquidGlass(in: Rectangle())
      .environment(\.maxGlassOverDesktop, true)   // as the workspace title's circle, in a hosting view of its own
      .maxGlassHostState(state))
    host.frame = NSRect(x: 0, y: 0, width: 200, height: 100)
    window.contentView = host
    defer { window.contentView = nil; window.close() }

    func settled(at expected: Int) -> Int {
      var count = -1
      for _ in 0..<40 {
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        count = liveGlassCount(in: host)
        if count == expected { break }
      }
      return count
    }
    XCTAssertEqual(settled(at: 1), 1, "a live window: the glass samples live")
    state.wallpaperWindow = true
    XCTAssertEqual(settled(at: 0), 0, "over the window's desktop picture: clear, no second live backdrop")
    state.wallpaperWindow = false
    XCTAssertEqual(settled(at: 1), 1, "the window fell back to live glass: live again")
  }
}
