import AppKit
import XCTest
@testable import DewCore

/// Max glass's child panels (a tooltip, a page's hover card, a folder peek): their glass takes the look of the
/// window they belong to (`MaxGlassKeyLook`), and our own glass on them gets Apple's thin edge line (`MaxGlassRim`).
/// Runs with `make test` (and the lab's `make test GLASS=lab`).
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
    let end = MaxGlassKeyLook.owner(of: a) { $0.parent }
    XCTAssertTrue(end === a || end === b)
  }

  func testARealChildPanelsOwnerIsItsParentWindow() {
    let (parent, panel) = makeParentAndPanel()
    defer { parent.removeChildWindow(panel) }
    XCTAssertTrue(MaxGlassKeyLook.owner(of: panel) === parent)
    XCTAssertTrue(MaxGlassKeyLook.owner(of: parent) === parent)
  }

  /// The glass in a panel picks its owner up the moment the panel is added (`addChildPanel` posts
  /// `MaxGlassKeyLook.ownerDidChange`; no waiting for the occlusion change), watches it by token, and drops it when the
  /// panel leaves its parent or the glass leaves the panel.
  func testTheGlassFollowsItsOwnerFromTheMomentItIsAdded() throws {
    let (parent, panel) = makeParentAndPanel(added: false)
    let glass = MaxGlassView(frame: NSRect(x: 0, y: 0, width: 120, height: 40))
    try XCTUnwrap(panel.contentView).addSubview(glass)
    XCTAssertNil(glass.watchedOwner)                       // no parent yet: the panel is its own owner
    XCTAssertEqual(glass.ownerObservers.tokens.count, 0)

    parent.addChildPanel(panel, ordered: .above)
    XCTAssertTrue(glass.watchedOwner === parent)          // at once, before any occlusion change
    XCTAssertEqual(glass.ownerObservers.tokens.count, MaxGlassKeyLook.windowNotifications.count)
    XCTAssertEqual(glass.keyLook, MaxGlassKeyLook.of(panel))
    // The owner turning key or non-key reaches the glass (its look is the owner's again, not the panel's).
    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: parent)
    XCTAssertEqual(glass.keyLook, MaxGlassKeyLook.isKey(windowIsKey: panel.isKeyWindow, ownerIsKey: parent.isKeyWindow,
                                                        ownerIsMain: parent.isMainWindow, appActive: NSApp.isActive))

    // Out of the parent: the owner's observers go.
    parent.removeChildWindow(panel)
    NotificationCenter.default.post(name: MaxGlassKeyLook.ownerDidChange, object: panel)
    XCTAssertNil(glass.watchedOwner)
    XCTAssertEqual(glass.ownerObservers.tokens.count, 0)

    // Back in, then the glass leaves the panel: dropped too, and the old owner no longer reaches it.
    parent.addChildPanel(panel, ordered: .above)
    XCTAssertTrue(glass.watchedOwner === parent)
    glass.removeFromSuperview()
    XCTAssertNil(glass.watchedOwner)
    XCTAssertEqual(glass.ownerObservers.tokens.count, 0)
    parent.removeChildWindow(panel)
  }

  // MARK: Rim

  func testOnlyOurOwnGlassGetsTheRim() {
    for backdrop in MaxGlass.Backdrop.allCases {
      #if DEW_MAX_GLASS_LAB   // APPLE-ARM
      XCTAssertEqual(MaxGlassRim.drawn(mode: .own, backdrop: backdrop), backdrop != .apple, "\(backdrop)")   // Apple's has its own
      for mode in [MaxGlass.Mode.system, .off, .offAll] { XCTAssertFalse(MaxGlassRim.drawn(mode: mode, backdrop: backdrop)) }
      #else
      XCTAssertTrue(MaxGlassRim.drawn(mode: .own, backdrop: backdrop), "\(backdrop)")   // every glass in the product is ours
      #endif
    }
  }

  func testTheRimsColourPerAppearance() {
    // The stroke's inner half (all that shows) is one device pixel: 1 pt at 1×, 0.5 pt at 2× (Apple's at 2×).
    XCTAssertEqual(MaxGlassRim.lineWidth(displayScale: 1), 2)
    XCTAssertEqual(MaxGlassRim.lineWidth(displayScale: 2), 1)
    XCTAssertEqual(MaxGlassRim.lineWidth(displayScale: 3), 2.0 / 3, accuracy: 1e-9)
    XCTAssertEqual(MaxGlassRim.colour(dark: false).white, 0)
    XCTAssertEqual(MaxGlassRim.colour(dark: false).alpha, 0.25)
    XCTAssertEqual(MaxGlassRim.colour(dark: true).white, 1)
    XCTAssertEqual(MaxGlassRim.colour(dark: true).alpha, 0.14)
  }

  /// The rim view (`MaxGlassRimView`, over the tooltips', hover card's and folder peek's glass): one device pixel on the
  /// shape's edge at full strength, the line's colour, nothing inside it. Out of a window it draws for a 2× screen.
  func testTheRimIsOneDevicePixelOnTheEdge() throws {
    try XCTSkipUnless(MaxGlassRimView.drawsNow, "not our own glass here")
    let scale = 2
    for dark in [false, true] {
      let view = MaxGlassRimView(frame: NSRect(x: 0, y: 0, width: 40, height: 20))
      view.shape = { CGPath(roundedRect: $0, cornerWidth: 6, cornerHeight: 6, transform: nil) }
      view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      view.layout()
      let context = try XCTUnwrap(CGContext(data: nil, width: 40 * scale, height: 20 * scale, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
      try XCTUnwrap(view.layer).render(in: context)
      let px = try pixels(try XCTUnwrap(context.makeImage()))
      let (white, alpha) = MaxGlassRim.colour(dark: dark)
      let label = "dark \(dark)"
      let edge = px(0, 10 * scale)    // left edge, halfway down
      XCTAssertEqual(Double(edge.a) / 255, Double(alpha), accuracy: 0.03, label)
      XCTAssertEqual(Double(edge.r) / max(1, Double(edge.a)), Double(white), accuracy: 0.05, label)   // premultiplied
      XCTAssertEqual(px(1, 10 * scale).a, 0, label)             // the next pixel in: clear
      XCTAssertEqual(px(20 * scale, 10 * scale).a, 0, label)    // the middle: clear
      XCTAssertEqual(Double(px(20 * scale, 0).a) / 255, Double(alpha), accuracy: 0.03, label)   // top edge
    }
  }

  // MARK: Helpers

  private func makeParentAndPanel(added: Bool = true) -> (NSWindow, NSPanel) {
    _ = NSApplication.shared   // the glass reads NSApp.isActive; the test bundle has no host app
    let parent = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered,
                          defer: true)
    parent.isReleasedWhenClosed = false
    let panel = NSPanel(contentRect: NSRect(x: 20, y: 20, width: 120, height: 40), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
    panel.isReleasedWhenClosed = false
    if added { parent.addChildWindow(panel, ordered: .above) }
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
