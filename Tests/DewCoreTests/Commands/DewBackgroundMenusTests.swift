import AppKit
import XCTest
@testable import DewCore

/// `dew ui click` with Dew in the background: which clicks open a menu, and which menus are the menu bar's.
@MainActor
final class DewBackgroundMenusTests: XCTestCase {
  func testPopUpButtonsComboBoxesAndWhatsInThemOpenMenus() {
    let popUp = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 120, height: 24), pullsDown: false)
    let pullDown = NSPopUpButton(frame: .zero, pullsDown: true)
    let combo = NSComboBox(frame: .zero)
    let inside = NSView(frame: .zero)
    popUp.addSubview(inside)
    let container = NSView(frame: .zero)
    container.addSubview(popUp)
    XCTAssertTrue(DewBackgroundMenus.opensMenu(popUp))
    XCTAssertTrue(DewBackgroundMenus.opensMenu(pullDown))
    XCTAssertTrue(DewBackgroundMenus.opensMenu(combo))
    XCTAssertTrue(DewBackgroundMenus.opensMenu(inside), "a view inside a pop-up button is its")
  }

  func testButtonsFieldsAndNothingDont() {
    let container = NSView(frame: .zero)
    let button = NSButton(title: "OK", target: nil, action: nil)
    container.addSubview(button)
    XCTAssertFalse(DewBackgroundMenus.opensMenu(button))
    XCTAssertFalse(DewBackgroundMenus.opensMenu(NSTextField(frame: .zero)))
    XCTAssertFalse(DewBackgroundMenus.opensMenu(container), "a pop-up button's container isn't one")
    XCTAssertFalse(DewBackgroundMenus.opensMenu(nil))
  }

  func testAMarkedControlOpensAMenuWhereItIsShown() {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.borderless], backing: .buffered, defer: true)
    let content = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
    window.contentView = content
    let probe = MenuControlProbeView(frame: NSRect(x: 10, y: 10, width: 30, height: 20))
    content.addSubview(probe)
    XCTAssertTrue(DewBackgroundMenus.opensMenu(at: NSPoint(x: 20, y: 20), in: window))
    XCTAssertFalse(DewBackgroundMenus.opensMenu(at: NSPoint(x: 100, y: 100), in: window), "elsewhere in the window")
    let other = NSWindow(contentRect: window.frame, styleMask: [.borderless], backing: .buffered, defer: true)
    XCTAssertFalse(DewBackgroundMenus.opensMenu(at: NSPoint(x: 20, y: 20), in: other), "in another window")
    probe.isHidden = true
    XCTAssertFalse(DewBackgroundMenus.opensMenu(at: NSPoint(x: 20, y: 20), in: window), "hidden")
    probe.isHidden = false
    probe.removeFromSuperview()
    XCTAssertFalse(DewBackgroundMenus.opensMenu(at: NSPoint(x: 20, y: 20), in: window), "gone")
  }

  func testTheMenuBarsMenusAreLeftAlone() {
    let main = NSMenu(title: "Main")
    let file = NSMenu(title: "File")
    let item = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
    item.submenu = file
    main.addItem(item)
    XCTAssertTrue(DewBackgroundMenus.isInMenuBar(main, mainMenu: main))
    XCTAssertTrue(DewBackgroundMenus.isInMenuBar(file, mainMenu: main))
    XCTAssertFalse(DewBackgroundMenus.isInMenuBar(NSMenu(title: "Context"), mainMenu: main))
    XCTAssertFalse(DewBackgroundMenus.isInMenuBar(file, mainMenu: nil))
  }

  func testAMenuIsClosedUnlessThePersonJustActedInDew() {
    let now: TimeInterval = 1000
    XCTAssertTrue(DewBackgroundMenus.closes(personInputAt: nil, now: now), "nothing of theirs: Dew's click opened it")
    XCTAssertFalse(DewBackgroundMenus.closes(personInputAt: now - 0.5, now: now), "their own right-click on Dew's window")
    XCTAssertTrue(DewBackgroundMenus.closes(personInputAt: now - 2, now: now), "their press long before")
    // The whole Mac's mouse isn't asked: a drag held in the app they use mustn't leave Dew's menu with their keyboard.
    XCTAssertTrue(DewNativeLists.closes(pressedMouseButtons: 0, personInputAt: nil, currentEvent: nil, now: now))
    XCTAssertFalse(DewNativeLists.closes(pressedMouseButtons: 1, personInputAt: nil, currentEvent: nil, now: now),
                   "which the page list guard does ask")
  }

  func testTheRefusalSaysWhatHappenedAndHowToGoOn() {
    XCTAssertTrue(DewBackgroundMenus.refusal(closed: false).contains("nothing was clicked"))
    XCTAssertTrue(DewBackgroundMenus.refusal(closed: true).contains("Dew closed it"))
    for closed in [false, true] {
      let text = DewBackgroundMenus.refusal(closed: closed)
      XCTAssertTrue(text.contains("dew run") && text.contains("ask the person"))
      XCTAssertFalse(text.contains("dew focus"), "bringing Dew forward takes the screen from the person")
    }
    XCTAssertEqual(DewBackgroundMenus.exitCode, 17)
  }
}
