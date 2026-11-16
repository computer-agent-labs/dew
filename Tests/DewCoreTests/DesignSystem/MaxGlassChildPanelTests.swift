#if DEW_MAX_GLASS
import AppKit
import SwiftUI
import XCTest
@testable import DewCore

/// Max glass's child panels (a tooltip, a page's hover card, a folder peek): their glass takes the look of the
/// window they belong to (`MaxGlassKeyLook`), and our own glass on them gets Apple's thin edge line (`MaxGlassRim`).
/// Runs with `make test GLASS=max`.
@MainActor
final class MaxGlassChildPanelTests: XCTestCase {
  private final class Node {
    var parent: Node?
    init(_ parent: Node? = nil) { self.parent = parent }
  }

  // MARK: Key look

  func testAChildPanelLooksAsItsOwner() {
    // A tooltip or hover card panel is never key or main itself: its owner decides.
    XCTAssertTrue(MaxGlassKeyLook.isKey(windowIsKey: false, ownerIsKey: true, ownerIsMain: true, appActive: true))
    XCTAssertTrue(MaxGlassKeyLook.isKey(windowIsKey: false, ownerIsKey: false, ownerIsMain: true, appActive: true))
    XCTAssertFalse(MaxGlassKeyLook.isKey(windowIsKey: false, ownerIsKey: false, ownerIsMain: false, appActive: true))
    XCTAssertFalse(MaxGlassKeyLook.isKey(windowIsKey: false, ownerIsKey: false, ownerIsMain: true, appActive: false))
    // A peek takes the keyboard: key by itself.
    XCTAssertTrue(MaxGlassKeyLook.isKey(windowIsKey: true, ownerIsKey: false, ownerIsMain: true, appActive: true))
    XCTAssertTrue(MaxGlassKeyLook.isKey(windowIsKey: true, ownerIsKey: false, ownerIsMain: false, appActive: false))
  }

  func testAMainWindowIsItsOwnOwnerAndLooksAsBefore() {
    for key in [false, true] {
      for main in [false, true] {
        for active in [false, true] {
          // Owner = the window itself: the same answer as the one-window rule.
          XCTAssertEqual(MaxGlassKeyLook.isKey(windowIsKey: key, ownerIsKey: key, ownerIsMain: main, appActive: active),
                         MaxGlassKeyLook.isKey(windowIsKey: key, windowIsMain: main, appActive: active),
                         "key \(key) main \(main) active \(active)")
        }
      }
    }
  }

  func testTheOwnerIsTheTopOfTheParentChain() {
    let top = Node(), middle = Node(top), leaf = Node(middle)
    XCTAssertTrue(MaxGlassKeyLook.owner(of: leaf) { $0.parent } === top)
    XCTAssertTrue(MaxGlassKeyLook.owner(of: middle) { $0.parent } === top)
    XCTAssertTrue(MaxGlassKeyLook.owner(of: top) { $0.parent } === top)
    // A cycle ends instead of hanging.
    let a = Node(), b = Node(a)
    a.parent = b
    _ = MaxGlassKeyLook.owner(of: a) { $0.parent }
  }

  func testARealChildPanelsOwnerIsItsParentWindow() {
    let (parent, panel) = makeParentAndPanel()
    defer { parent.removeChildWindow(panel) }
    XCTAssertTrue(MaxGlassKeyLook.owner(of: panel) === parent)
    XCTAssertTrue(MaxGlassKeyLook.owner(of: parent) === parent)
  }

  // MARK: Rim

  func testOnlyOurOwnGlassGetsTheRim() {
    for backdrop in MaxGlass.Backdrop.allCases {
      XCTAssertEqual(MaxGlassRim.drawn(mode: .own, backdrop: backdrop), backdrop != .apple, "\(backdrop)")   // Apple's has its own
      for mode in [MaxGlass.Mode.system, .off, .offAll] { XCTAssertFalse(MaxGlassRim.drawn(mode: mode, backdrop: backdrop)) }
    }
  }

  func testTheRimsColourPerAppearance() {
    XCTAssertEqual(MaxGlassRim.width, 0.5)   // one device pixel at 2×
    XCTAssertEqual(MaxGlassRim.colour(dark: false).white, 0)
    XCTAssertEqual(MaxGlassRim.colour(dark: false).alpha, 0.25)
    XCTAssertEqual(MaxGlassRim.colour(dark: true).white, 1)
    XCTAssertEqual(MaxGlassRim.colour(dark: true).alpha, 0.14)
  }

  /// The overlay at 2×: one device pixel on the shape's edge, the line's colour, nothing inside or outside it.
  func testTheRimIsOneDevicePixelOnTheEdge() throws {
    try XCTSkipUnless(MaxGlassRim.drawn(mode: MaxGlass.mode, backdrop: MaxGlassBackdrop.shared.backdrop), "not our own glass here")
    for dark in [false, true] {
      let view = MaxGlassRimOverlay(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .frame(width: 40, height: 20)
        .environment(\.colorScheme, dark ? .dark : .light)
      let renderer = ImageRenderer(content: view)
      renderer.scale = 2
      let image = try XCTUnwrap(renderer.cgImage)
      let px = try pixels(image)
      let (white, alpha) = MaxGlassRim.colour(dark: dark)
      let edge = px(0, 20)            // left edge, halfway down
      XCTAssertEqual(Double(edge.a) / 255, Double(alpha), accuracy: 0.03, "dark \(dark)")
      XCTAssertEqual(Double(edge.r) / max(1, Double(edge.a)), Double(white), accuracy: 0.05, "dark \(dark)")   // premultiplied
      XCTAssertEqual(px(1, 20).a, 0, "dark \(dark)")    // the next pixel in: clear
      XCTAssertEqual(px(40, 20).a, 0, "dark \(dark)")   // the middle: clear
      XCTAssertEqual(Double(px(40, 0).a) / 255, Double(alpha), accuracy: 0.03, "dark \(dark)")   // top edge
    }
  }

  // MARK: Helpers

  private func makeParentAndPanel() -> (NSWindow, NSPanel) {
    _ = NSApplication.shared   // the glass reads NSApp.isActive; the test bundle has no host app
    let parent = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered,
                          defer: true)
    parent.isReleasedWhenClosed = false
    let panel = NSPanel(contentRect: NSRect(x: 20, y: 20, width: 120, height: 40), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
    panel.isReleasedWhenClosed = false
    parent.addChildWindow(panel, ordered: .above)
    return (parent, panel)
  }

  /// RGBA8 premultiplied pixels of `image`, read as (x, y) from the top left.
  private func pixels(_ image: CGImage) throws -> (Int, Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
    let w = image.width, h = image.height
    var data = [UInt8](repeating: 0, count: w * h * 4)
    let context = try XCTUnwrap(CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    let copy = data
    return { x, y in
      let i = (y * w + x) * 4
      return (copy[i], copy[i + 1], copy[i + 2], copy[i + 3])
    }
  }
}
#endif
