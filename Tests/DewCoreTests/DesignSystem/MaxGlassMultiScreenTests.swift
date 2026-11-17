#if DEW_MAX_GLASS
import AppKit
import Metal
import QuartzCore
import SwiftUI
import XCTest
@testable import DewCore

/// The wallpaper glass with more than one display, on fixture screens (the test Macs have one display: these paths are
/// proven here only): each other display's showing desktop is glazed ahead, and a window lying across two
/// displays with "Displays have separate Spaces" off lays each display's own picture under its part. Also the
/// glass views' free-path cut, drawn. Runs with `make test GLASS=max`.
final class MaxGlassMultiScreenTests: XCTestCase {
  // MARK: Other displays glazed ahead

  func testEachScreensShowingDesktopIsGlazedAheadOnlyWithTwoOrMore() {
    let one = MaxGlassWallpaper.screenPlan(attached: [1], held: [])
    XCTAssertTrue(one.want.isEmpty, "one display: nothing to glaze ahead (no read, no cost)")
    XCTAssertTrue(one.release.isEmpty)

    let two = MaxGlassWallpaper.screenPlan(attached: [1, 2], held: [])
    XCTAssertEqual(two.want.map { $0.screen }, [1, 2], "one viewer per display")
    XCTAssertEqual(two.want.map { $0.viewer }, [MaxGlassWallpaper.screenViewer(1), MaxGlassWallpaper.screenViewer(2)])
    XCTAssertNotEqual(MaxGlassWallpaper.screenViewer(1), MaxGlassWallpaper.screenViewer(2))
    XCTAssertTrue(two.release.isEmpty)
  }

  func testAScreenThatGoesLetsItsViewerGo() {
    let held: Set<AnyHashable> = [MaxGlassWallpaper.screenViewer(1), MaxGlassWallpaper.screenViewer(2),
                                  MaxGlassWallpaper.screenViewer(3)]
    let swapped = MaxGlassWallpaper.screenPlan(attached: [1, 3, 4], held: held)
    XCTAssertEqual(swapped.want.map { $0.screen }, [1, 3, 4])
    XCTAssertEqual(swapped.release, [MaxGlassWallpaper.screenViewer(2)], "display 2 unplugged: its picture's viewer goes")

    let down = MaxGlassWallpaper.screenPlan(attached: [1], held: held)
    XCTAssertTrue(down.want.isEmpty)
    XCTAssertEqual(Set(down.release), held, "down to one display: every one goes")
  }

  /// Two displays at the cap (`cap(screens: 2)`, 12 a display): a window on each glazes its 12, and each display's
  /// showing desktop glazed ahead is the desktop its window already shows (no new picture). With a window on one display
  /// only, the other's pair fits that display's unused room. Nothing a window shows or glazed ahead is evicted.
  func testGlazingOtherScreensAheadFitsTheCap() {
    let cap = MaxGlassWallpaper.cap(screens: 2)
    XCTAssertEqual(cap, 24)
    var b = MaxGlassPictureBook<String, Int>(cap: cap, sibling: { $0.hasSuffix("'") ? String($0.dropLast()) : $0 + "'" },
                                             family: { AnyHashable($0.replacingOccurrences(of: "'", with: "")) })
    func glaze(_ key: String, by viewer: String, ahead: Bool) {
      b.want(key, by: AnyHashable(viewer), ahead: ahead)
      for look in [key, key + "'"] where b.begin(look) { XCTAssertTrue(b.land(look, 0), look) }
    }
    /// A window's 12 (`prewarmSpaces`): its own pair, 3 other Spaces, its desktop's other look and next image, ×2.
    func window(on screen: String) {
      glaze("\(screen) showing", by: "window \(screen)", ahead: false)
      for other in ["space 1", "space 2", "space 3", "look", "next"] {
        glaze("\(screen) \(other)", by: "window \(screen) \(other)", ahead: true)
      }
    }
    window(on: "A")
    glaze("A showing", by: "screen ahead A", ahead: true)
    glaze("B showing", by: "screen ahead B", ahead: true)
    XCTAssertEqual(b.count, 14, "a window on A (12) and B's showing desktop glazed ahead (2)")
    window(on: "B")
    XCTAssertEqual(b.count, cap, "a window on each display: 12 each, B's glazed-ahead pair is its window's own")
    for screen in ["A", "B"] {
      for picture in ["showing", "space 1", "space 2", "space 3", "look", "next"] {
        XCTAssertTrue(b.contains("\(screen) \(picture)") && b.contains("\(screen) \(picture)'"), "\(screen) \(picture) kept")
      }
    }
  }

  // MARK: A window across two displays

  /// A MacBook (1512×982) with a 2560×1440 display to its right, its bottom 200 pt lower.
  private let laptop = (id: UInt32(1), frame: CGRect(x: 0, y: 0, width: 1512, height: 982))
  private let display = (id: UInt32(2), frame: CGRect(x: 1512, y: -200, width: 2560, height: 1440))

  func testAWindowAcrossTwoDisplaysLaysTheOthersPictureOnlyWithSeparateSpacesOff() {
    let across = CGRect(x: 1000, y: 100, width: 1200, height: 700)
    let off = MaxGlassWallpaper.spanned(window: across, own: laptop.id, screens: [laptop, display], separateSpaces: false)
    XCTAssertEqual(off.map { $0.id }, [display.id], "separate Spaces off: the part on the display gets that display's picture")
    XCTAssertEqual(off.first?.frame, display.frame)
    XCTAssertTrue(MaxGlassWallpaper.spanned(window: across, own: laptop.id, screens: [laptop, display], separateSpaces: true)
      .isEmpty, "separate Spaces on (macOS's default): a window shows on one display only")
    // Its own screen the display (most of it there): the laptop's picture for the rest.
    XCTAssertEqual(MaxGlassWallpaper.spanned(window: across, own: display.id, screens: [laptop, display],
                                             separateSpaces: false).map { $0.id }, [laptop.id])
  }

  func testAWindowOnOneDisplayOrTouchingAnEdgeSpansNothing() {
    let inside = CGRect(x: 100, y: 100, width: 800, height: 600)
    XCTAssertTrue(MaxGlassWallpaper.spanned(window: inside, own: laptop.id, screens: [laptop, display], separateSpaces: false)
      .isEmpty)
    let edge = CGRect(x: 712, y: 100, width: 800, height: 600)   // its right edge on the display's left edge
    XCTAssertTrue(MaxGlassWallpaper.spanned(window: edge, own: laptop.id, screens: [laptop, display], separateSpaces: false)
      .isEmpty, "touching an edge only: no picture")
  }

  func testAWindowAcrossThreeDisplaysGetsBothOthers() {
    let above = (id: UInt32(3), frame: CGRect(x: 0, y: 982, width: 1920, height: 1080))
    let corner = CGRect(x: 1300, y: 800, width: 600, height: 400)   // the laptop's top right, the display, the one above
    XCTAssertEqual(MaxGlassWallpaper.spanned(window: corner, own: laptop.id, screens: [laptop, display, above],
                                             separateSpaces: false).map { $0.id }, [display.id, above.id])
  }

  /// Each display's picture lies where that display is, relative to the view (screen coordinates in, view out): the
  /// own screen's as before, the other's beside it.
  func testEachDisplaysPictureLiesWhereThatDisplayIs() {
    let view = CGRect(x: 1000, y: 100, width: 1200, height: 700)
    XCTAssertEqual(MaxGlassWallpaper.layerFrame(screen: laptop.frame, viewOnScreen: view),
                   CGRect(x: -1000, y: -100, width: 1512, height: 982))
    XCTAssertEqual(MaxGlassWallpaper.layerFrame(screen: display.frame, viewOnScreen: view),
                   CGRect(x: 512, y: -300, width: 2560, height: 1440))
    // The two meet at the display's left edge, 512 pt into the view: no seam, no overlap.
    XCTAssertEqual(MaxGlassWallpaper.layerFrame(screen: laptop.frame, viewOnScreen: view).maxX,
                   MaxGlassWallpaper.layerFrame(screen: display.frame, viewOnScreen: view).minX)
  }

  // MARK: The glass views' free-path cut

  /// A flipped or plain layer-backed AppKit view, as the glass's superview (SwiftUI's hosts are flipped).
  private final class Container: NSView {
    let flips: Bool
    init(frame: NSRect, flips: Bool) { self.flips = flips; super.init(frame: frame) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { flips }
  }

  /// A top-only rounded rectangle (rounded top corners, square bottom ones), cut by `MaxGlassView` and by
  /// `MaxGlassMaterialView` under a flipped and a plain superview, drawn by Core Animation: the top corners are cut and
  /// the bottom ones are whole in all four. "Top" is where AppKit puts a view at the top of the window: a marker view
  /// there says which way up the drawing is.
  @MainActor func testATopOnlyRoundedShapeIsCutTheRightWayUpInBothGlassViews() throws {
    let shape = AnyShape(UnevenRoundedRectangle(topLeadingRadius: 24, bottomLeadingRadius: 0, bottomTrailingRadius: 0,
                                                topTrailingRadius: 24, style: .circular))
    let makers: [(String, () -> NSView)] = [
      ("MaxGlassView", { let v = MaxGlassView(frame: .zero); v.outline = .path(shape); return v }),
      ("MaxGlassMaterialView", { let v = MaxGlassMaterialView(material: .regular); v.outline = .path(shape); return v }),
    ]
    for (name, make) in makers {
      for flips in [true, false] {
        let label = "\(name) under a \(flips ? "flipped" : "plain") superview"
        let px = try draw(make(), flips: flips, label: label)
        // The glass: 120×60 pt at (10, 10) from the window's top left. Its top corners are cut (24 pt radius), its bottom
        // ones not.
        XCTAssertFalse(px.isRed(12, 12), "\(label): the top left corner is cut")
        XCTAssertFalse(px.isRed(127, 12), "\(label): the top right corner is cut")
        XCTAssertTrue(px.isRed(12, 67), "\(label): the bottom left corner is whole")
        XCTAssertTrue(px.isRed(127, 67), "\(label): the bottom right corner is whole")
        XCTAssertTrue(px.isRed(70, 40), "\(label): the middle is drawn")
        XCTAssertTrue(px.isRed(70, 12), "\(label): the top edge's middle is drawn")
      }
    }
  }

  /// Pixels of a 200×100 pt drawing, top-left based (row 0 at the window's top).
  private struct Drawn {
    let bytes: [UInt8], width: Int, height: Int, topDown: Bool
    /// BGRA.
    func isRed(_ x: Int, _ y: Int) -> Bool {
      let row = topDown ? y : height - 1 - y
      let i = (row * width + x) * 4
      return bytes[i + 2] > 200 && bytes[i + 1] < 60 && bytes[i] < 60 && bytes[i + 3] > 200
    }
  }

  /// `glass` laid out by AppKit in a window (never shown) at 120×60 pt, 10 pt from the top left, under a `Container`,
  /// with a solid red layer over its own (the cut is what shows), and a blue marker view at the window's top right; the
  /// container's layer tree drawn by `CARenderer` (masks and all), one pixel a point.
  @MainActor private func draw(_ glass: NSView, flips: Bool, label: String) throws -> Drawn {
    let size = CGSize(width: 200, height: 100)
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let container = Container(frame: CGRect(origin: .zero, size: size), flips: flips)
    container.wantsLayer = true
    window.contentView = container
    // Frames in the container's own coordinates: the same places on screen either way.
    func top(_ y: CGFloat, _ height: CGFloat) -> CGFloat { flips ? y : size.height - y - height }
    let marker = NSView(frame: CGRect(x: 170, y: top(0, 10), width: 30, height: 10))
    marker.wantsLayer = true
    marker.layer?.backgroundColor = CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
    container.addSubview(marker)
    glass.frame = CGRect(x: 10, y: top(10, 60), width: 120, height: 60)
    container.addSubview(glass)
    container.layoutSubtreeIfNeeded()
    container.displayIfNeeded()
    let root = try XCTUnwrap(glass.layer, label)
    let red = CALayer()
    red.frame = root.bounds
    red.backgroundColor = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
    root.addSublayer(red)
    CATransaction.flush()
    let tree = try XCTUnwrap(container.layer, label)
    let facts = "tree \(tree.bounds) in \(tree.superlayer.map { "\(type(of: $0))" } ?? "nothing"), "
      + "\(tree.sublayers?.count ?? 0) sublayers, glass layer \(root.frame) in \(root.superlayer === tree ? "the tree" : "another layer"), "
      + "top-down \(MaxGlassOutline.liesTopDown(root)), flips \(tree.isGeometryFlipped)/\(root.isGeometryFlipped), "
      + "mask \(root.mask.map { "\(type(of: $0))" } ?? "none")"
    // Drawn on its own (the window's frame view may hold it): AppKit has laid it out and cut the glass already; a flip
    // above it would turn the whole drawing over, which the marker shows.
    tree.removeFromSuperlayer()
    let bytes = try render(tree, size: size)
    // Which way up: the marker's blue at the drawing's first rows or its last.
    func blue(_ row: Int) -> Bool {
      let i = (row * Int(size.width) + 185) * 4
      return bytes[i] > 200 && bytes[i + 1] < 60 && bytes[i + 2] < 60
    }
    let first = blue(4), last = blue(Int(size.height) - 5)
    let inked = stride(from: 3, to: bytes.count, by: 4).filter { bytes[$0] > 0 }.count
    XCTAssertNotEqual(first, last, "\(label): the marker is drawn at one end (first rows \(first), last rows \(last); "
                      + "\(inked) pixels drawn; \(facts))")
    return Drawn(bytes: bytes, width: Int(size.width), height: Int(size.height), topDown: first)
  }

  /// `tree` drawn by `CARenderer` into a BGRA texture of `size` (one pixel a point), its bytes row by row.
  @MainActor private func render(_ tree: CALayer, size: CGSize) throws -> [UInt8] {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice(), "no Metal device")
    let queue = try XCTUnwrap(device.makeCommandQueue())
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: Int(size.width),
                                                              height: Int(size.height), mipmapped: false)
    descriptor.usage = [.renderTarget, .shaderRead]
    descriptor.storageMode = .shared
    let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
    let renderer = CARenderer(mtlTexture: texture, options: [kCARendererMetalCommandQueue as String: queue,
                                                              kCARendererColorSpace as String: CGColorSpace(name: CGColorSpace.sRGB)!])
    renderer.layer = tree
    renderer.bounds = CGRect(origin: .zero, size: size)
    // The tree's move into the renderer's context is committed by a transaction, not by setting `layer`.
    CATransaction.flush()
    var bytes = [UInt8](repeating: 0, count: Int(size.width * size.height) * 4)
    for _ in 0..<2 {   // a second frame, in case the first had nothing committed yet
      renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
      renderer.addUpdate(renderer.bounds)
      renderer.render()
      renderer.endFrame()
      let done = try XCTUnwrap(queue.makeCommandBuffer())
      done.commit()
      done.waitUntilCompleted()
      texture.getBytes(&bytes, bytesPerRow: Int(size.width) * 4,
                       from: MTLRegionMake2D(0, 0, Int(size.width), Int(size.height)), mipmapLevel: 0)
      if bytes.contains(where: { $0 != 0 }) { break }
    }
    return bytes
  }

  /// The drawing itself, on plain layers: a red band at the top of an unflipped tree comes out in the texture, at the
  /// end `draw` reads as the top when its marker is there.
  @MainActor func testTheRendererDrawsAPlainTree() throws {
    let size = CGSize(width: 200, height: 100)
    let tree = CALayer()
    tree.frame = CGRect(origin: .zero, size: size)
    let band = CALayer()
    band.frame = CGRect(x: 0, y: 90, width: 200, height: 10)   // the top, Core Animation's own way (y up)
    band.backgroundColor = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
    tree.addSublayer(band)
    let bytes = try render(tree, size: size)
    func red(_ row: Int) -> Bool { bytes[(row * 200 + 100) * 4 + 2] > 200 }
    XCTAssertTrue(red(4) != red(95), "the band is at one end (first rows \(red(4)), last rows \(red(95)))")
  }
}
#endif
