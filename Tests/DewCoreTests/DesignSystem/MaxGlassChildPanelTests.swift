#if DEW_MAX_GLASS
import AppKit
import SwiftUI
import XCTest
@testable import DewCore

/// Max glass's child panels (a tooltip, a page's hover card, a folder peek): their glass takes the look of the
/// window they belong to (`MaxGlassKeyLook`), and only they get Apple's thin edge line (`MaxGlassRim`).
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

  func testOnlyChildPanelsGetTheRim() {
    XCTAssertTrue(MaxGlassRim.applies(windowHasParent: true))
    XCTAssertFalse(MaxGlassRim.applies(windowHasParent: false))
    XCTAssertFalse(MaxGlassRim.applies(to: nil))
    let (parent, panel) = makeParentAndPanel()
    defer { parent.removeChildWindow(panel) }
    XCTAssertTrue(MaxGlassRim.applies(to: panel))    // tooltip, hover card, folder peek
    XCTAssertFalse(MaxGlassRim.applies(to: parent))  // the main window: frame, sidebar, find bar, ⌘K
    let mini = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
    XCTAssertFalse(MaxGlassRim.applies(to: mini))    // a window of its own (a mini-window)
  }

  func testTheRimsColourPerAppearance() {
    XCTAssertEqual(MaxGlassRim.width, 0.5)   // one device pixel at 2×
    XCTAssertEqual(MaxGlassRim.colour(dark: false).white, 0)
    XCTAssertEqual(MaxGlassRim.colour(dark: false).alpha, 0.25)
    XCTAssertEqual(MaxGlassRim.colour(dark: true).white, 1)
    XCTAssertEqual(MaxGlassRim.colour(dark: true).alpha, 0.14)
  }

  func testTheGlassViewDrawsTheRimInAChildPanelOnly() {
    let (parent, panel) = makeParentAndPanel()
    defer { parent.removeChildWindow(panel) }
    let inPanel = glass(in: panel, outline: .rect(radius: 10, continuous: true))
    XCTAssertEqual(inPanel.layer?.borderWidth, MaxGlassRim.width)
    XCTAssertNotNil(inPanel.layer?.borderColor)
    let inMain = glass(in: parent, outline: .rect(radius: 10, continuous: true))
    XCTAssertEqual(inMain.layer?.borderWidth, 0)
    XCTAssertFalse(inMain.layer?.sublayers?.contains { $0 is CAShapeLayer } ?? false)
    // A free path (the peek's bubble and tip): a stroke along it, no layer border.
    let free = glass(in: panel, outline: MaxGlassOutline(Ellipse()))
    XCTAssertEqual(free.layer?.borderWidth, 0)
    let stroke = free.layer?.sublayers?.compactMap { $0 as? CAShapeLayer }.first
    XCTAssertNotNil(stroke)
    XCTAssertEqual(stroke?.lineWidth, 2 * MaxGlassRim.width)
    XCTAssertNil(stroke?.fillColor)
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

  private func glass(in window: NSWindow, outline: MaxGlassOutline) -> MaxGlassView {
    let view = MaxGlassView(frame: NSRect(x: 0, y: 0, width: 120, height: 40))
    view.outline = outline
    let container = NSView(frame: NSRect(x: 0, y: 0, width: 120, height: 40))
    container.addSubview(view)
    window.contentView = container
    view.layoutSubtreeIfNeeded()
    view.layout()
    return view
  }
}
#endif
