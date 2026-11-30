import AppKit
import XCTest
@testable import DewCore

/// `dew ui click` on a menu with Dew in the background, and `dew ui pick`: a menu's items read without opening it, and
/// picked as choosing them in the open menu would.
@MainActor
final class DewMenuEntryTests: XCTestCase {
  final class Target: NSObject {
    @objc dynamic var index = 0
    @objc dynamic var text = ""
    var fired = 0
    @objc func act(_ sender: Any?) { fired += 1 }
  }

  private func window(_ view: NSView) -> NSWindow {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240), styleMask: [.titled], backing: .buffered, defer: false)
    view.frame = window.contentView!.bounds
    window.contentView = view
    view.layoutSubtreeIfNeeded()
    return window
  }

  private func found(_ match: DewMenuEntry.Match, file: StaticString = #filePath, line: UInt = #line) -> (DewMenuEntry, String)? {
    guard case .found(let entry, let path) = match else { XCTFail("not found: \(match)", file: file, line: line); return nil }
    return (entry, path.joined(separator: " › "))
  }

  func testAPopUpButtonIsListedAndAPickIsAChoice() {
    let popUp = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 120, height: 24), pullsDown: false)
    popUp.addItems(withTitles: ["Small", "Medium", "Large"])
    popUp.autoenablesItems = false
    popUp.item(at: 1)?.isEnabled = false
    let target = Target()
    popUp.target = target
    popUp.action = #selector(Target.act)
    popUp.bind(.selectedIndex, to: target, withKeyPath: "index")
    let entries = DewMenuEntry.entries(of: popUp)
    XCTAssertEqual(entries.map(\.id), ["1", "2", "3"])
    XCTAssertEqual(entries.map(\.title), ["Small", "Medium", "Large"])
    XCTAssertEqual(entries.map(\.checked), [true, false, false], "the selected one")
    XCTAssertEqual(entries.map(\.enabled), [true, false, true])
    entries[2].pick()
    XCTAssertEqual(popUp.indexOfSelectedItem, 2, "selected")
    XCTAssertEqual(target.fired, 1, "the button's action went")
    XCTAssertEqual(target.index, 2, "and its binding followed")
    popUp.isEnabled = false
    XCTAssertFalse(DewMenuEntry.entries(of: popUp).contains(where: \.enabled), "a disabled button's items are")
  }

  func testAPullDownsTitleItemIsntListed() {
    let pullDown = NSPopUpButton(frame: .zero, pullsDown: true)
    pullDown.addItems(withTitles: ["…", "Rename", "Delete"])
    XCTAssertEqual(DewMenuEntry.entries(of: pullDown).map(\.title), ["Rename", "Delete"])
  }

  func testAMenusSubmenusSeparatorsAndOwnActions() {
    let target = Target()
    let menu = NSMenu()
    menu.addItem(NSMenuItem(title: "Open", action: #selector(Target.act), keyEquivalent: ""))
    menu.addItem(.separator())
    let hidden = NSMenuItem(title: "Hidden", action: #selector(Target.act), keyEquivalent: "")
    hidden.isHidden = true
    menu.addItem(hidden)
    let more = NSMenuItem(title: "More", action: nil, keyEquivalent: "")
    let submenu = NSMenu()
    let deep = NSMenuItem(title: "Deep", action: #selector(Target.act), keyEquivalent: "")
    deep.state = .on
    submenu.addItem(deep)
    more.submenu = submenu
    menu.addItem(more)
    for item in [menu.items[0], deep] { item.target = target }
    let entries = DewMenuEntry.entries(menu)
    XCTAssertEqual(entries.map(\.title), ["Open", "More"], "no separators or hidden items")
    XCTAssertEqual(entries[1].submenu?.map(\.id), ["2.1"])
    XCTAssertEqual(entries[1].submenu?.first?.checked, true)
    entries[1].submenu?.first?.pick()
    XCTAssertEqual(target.fired, 1, "the item's own target and action")
  }

  func testAComboBoxIsntListed() {
    let combo = NSComboBox(frame: NSRect(x: 10, y: 10, width: 120, height: 24))
    combo.addItems(withObjectValues: ["Red", "Green"])
    let content = NSView()
    content.addSubview(combo)
    let window = window(content)
    let point = NSPoint(x: 40, y: 22)
    XCTAssertTrue(DewBackgroundMenus.opensMenu(at: point, in: window))
    XCTAssertNil(DewBackgroundMenus.items(at: point, in: window), "refused as before")
  }

  /// Only SwiftUI's own pull-down coordinator is asked to fill its menu, and only with the method it had.
  func testOnlySwiftUIsCoordinatorIsAskedToFillAMenu() {
    final class LookAlike: NSObject, NSMenuDelegate {
      var asked = 0
      @objc(popUpButtonCell:willShowMenu:) func willShow(_ cell: NSPopUpButtonCell, menu: NSMenu) { asked += 1 }
    }
    let pullDown = NSPopUpButton(frame: .zero, pullsDown: true)
    pullDown.addItems(withTitles: ["…", "Rename"])
    let lookAlike = LookAlike()
    pullDown.menu?.delegate = lookAlike
    XCTAssertNil(DewMenuEntry.swiftUIFiller(of: pullDown, menu: pullDown.menu!), "not SwiftUI's")
    XCTAssertEqual(DewMenuEntry.entries(of: pullDown).map(\.title), ["Rename"])
    XCTAssertEqual(lookAlike.asked, 0)
    XCTAssertFalse(DewMenuEntry.isSwiftUI(NSPopUpButton.self))
  }

  func testFindingAnItemByTitlePathOrIdWithTitle() {
    let entries = DewMenuEntry.entries([
      .button("Rename…") {},
      .menu("Color", [.button("Blue") {}, .button("Light Blue") {}]),
      .menu("Move to…", [.button("Work") {}, .button("Home") {}]),
      .button("Delete Profile…") {},
      .button("2026") {},
      .button("Duplicate") {},
      .button("duplicate") {},
    ])
    XCTAssertEqual(found(DewMenuEntry.find("rename", in: entries))?.1, "Rename…", "case and the trailing … aside")
    XCTAssertEqual(found(DewMenuEntry.find("Rename...", in: entries))?.1, "Rename…")
    XCTAssertEqual(found(DewMenuEntry.find("Color > Blue", in: entries))?.1, "Color › Blue")
    XCTAssertEqual(found(DewMenuEntry.find("move to › home", in: entries))?.1, "Move to… › Home")
    XCTAssertEqual(found(DewMenuEntry.find("3.2:Home", in: entries))?.1, "Move to… › Home", "an id with its title")
    XCTAssertEqual(found(DewMenuEntry.find("2026", in: entries))?.1, "2026", "a title that looks like an id")
    // Never by part: a fragment could run what deletes.
    for fragment in ["profile", "delete", "light", "dup"] {
      guard case .none = DewMenuEntry.find(fragment, in: entries) else { return XCTFail("\(fragment) picks nothing") }
    }
    guard case .none(let suggestions) = DewMenuEntry.find("profile", in: entries) else { return XCTFail() }
    XCTAssertEqual(suggestions, ["Delete Profile…"], "only suggested")
    guard case .none = DewMenuEntry.find("Work", in: entries) else { return XCTFail("a lone title isn't looked for in submenus") }
    guard case .needsTitle(let example) = DewMenuEntry.find("3.2", in: entries) else { return XCTFail("a bare id") }
    XCTAssertEqual(example, "3.2:Home")
    guard case .changed(let expected, let now) = DewMenuEntry.find("3.2:Work", in: entries) else { return XCTFail("the menu changed") }
    XCTAssertEqual(expected, "Work")
    XCTAssertEqual(now, "3.2:Home")
    guard case .ambiguous(let options) = DewMenuEntry.find("Duplicate", in: entries) else { return XCTFail("ambiguous") }
    XCTAssertEqual(options, ["6:Duplicate", "7:duplicate"])
    XCTAssertEqual(found(DewMenuEntry.find("7:duplicate", in: entries))?.0.id, "7")
    for missing in ["9", "9:Purple", "Purple", "Color > Work", "Color >", ""] {
      guard case .none = DewMenuEntry.find(missing, in: entries) else { return XCTFail("\(missing) isn't there") }
    }
  }

  func testTheListingReadsAsTheMenu() {
    let entries = DewMenuEntry.entries([
      .button("Rename") {},
      .menu("Color", [.button("Blue", checked: true) {}]),
      .button("Use for New Workspaces", enabled: false) {},
    ])
    XCTAssertEqual(DewMenuEntry.text(entries), "  1  Rename\n  2  Color ›\n    2.1  Blue ✓\n  3  Use for New Workspaces (disabled)")
    let json = entries[1].json
    XCTAssertEqual(json["id"] as? String, "2")
    XCTAssertEqual((json["submenu"] as? [[String: Any]])?.first?["checked"] as? Bool, true)
    XCTAssertNil(entries[0].json["submenu"])
  }
}
