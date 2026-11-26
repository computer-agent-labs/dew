import AppKit
import SwiftUI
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

  private func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
    ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
  }

  /// The views under `view`, by class, for a failure's message.
  private func tree(_ view: NSView, _ depth: Int = 0) -> String {
    ([String(repeating: "  ", count: depth) + String(describing: type(of: view))] + view.subviews.map { tree($0, depth + 1) })
      .joined(separator: "\n")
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

  /// SwiftUI fills a `.borderlessButton` menu only as it opens: read the way its click would, without opening it. A
  /// `DewPicker` is read through the window as `dew ui click` finds it: an AppKit pop-up button up to macOS 26, its mark
  /// from 27, where SwiftUI draws a menu `Picker` itself.
  func testASwiftUIPullDownAndPickerAreReadAndPicked() async throws {
    var picked: [String] = []
    var selection = 1
    let host = NSHostingView(rootView: VStack {
      Menu {
        Button("Mark as done") { picked.append("done") }
        Button("Free (unload)") { picked.append("free") }.disabled(true)
        Divider()
        Menu("Move to…") { Button("Work") { picked.append("work") } }
        Section("More") { Button("Duplicate") { picked.append("duplicate") } }
      } label: { Image(systemName: "ellipsis") }
        .menuStyle(.borderlessButton)
      DewPicker("Size", selection: Binding(get: { selection }, set: { selection = $0 }),
                choices: [DewChoice("Small", 0), DewChoice("Medium", 1), DewChoice("Large", 2)])
    })
    let window = window(host)
    try await Task.sleep(for: .milliseconds(200))
    let buttons = all(NSPopUpButton.self, in: host)
    let drawn = tree(host)
    let pullDown = try XCTUnwrap(buttons.first(where: \.pullsDown), "the Menu, in \(drawn)")
    XCTAssertNotNil(DewMenuEntry.swiftUIFiller(of: pullDown, menu: pullDown.menu!), "SwiftUI's coordinator, with the method it had")
    if let picker = buttons.first(where: { !$0.pullsDown }) {
      XCTAssertNil(DewMenuEntry.swiftUIFiller(of: picker, menu: NSMenu()), "a Picker's isn't asked")
    }
    let entries = DewMenuEntry.entries(of: pullDown)
    XCTAssertEqual(entries.map(\.title), ["Mark as done", "Free (unload)", "Move to…", "Duplicate"],
                   "its items, a section's in line, no title or divider")
    XCTAssertEqual(entries.map(\.enabled), [true, false, true, true])
    XCTAssertEqual(entries[2].submenu?.map(\.title), ["Work"])
    guard let (work, path) = found(DewMenuEntry.find("Move to > work", in: entries)) else { return }
    XCTAssertEqual(path, "Move to… › Work")
    work.pick()
    entries[0].pick()
    XCTAssertEqual(picked, ["work", "done"], "the Buttons' own actions")

    // Through the window's hit test, as `dew ui click` finds it.
    let frame = pullDown.convert(pullDown.bounds, to: nil)
    XCTAssertEqual(DewBackgroundMenus.items(at: NSPoint(x: frame.midX, y: frame.midY), in: window)?.count, 4)

    let mark = try XCTUnwrap(all(MenuControlProbeView.self, in: host).first, "the Picker's mark, in \(drawn)")
    let picker = mark.convert(mark.bounds, to: nil)
    let sizes = try XCTUnwrap(DewBackgroundMenus.items(at: NSPoint(x: picker.midX, y: picker.midY), in: window), "the Picker, in \(drawn)")
    XCTAssertEqual(sizes.map(\.title), ["Small", "Medium", "Large"])
    XCTAssertEqual(sizes.map(\.checked), [false, true, false])
    sizes[2].pick()
    XCTAssertEqual(selection, 2, "the Picker's selection")
  }

  /// A `DewPicker`'s list: its choices in their groups and dividers, the selected one checked; a pick sets the selection.
  func testAPickersChoicesAreListedAsItsMenu() {
    var selection = "b"
    let binding = Binding(get: { selection }, set: { selection = $0 })
    let items = DewChoice.items([
      DewChoice("Ask", "ask"),
      DewChoice("A", "a", section: "Open"), DewChoice("B", "b", section: "Open"),
      DewChoice("C", "c", section: "Closed"),
      DewChoice("Other…", "other", dividerBefore: true),
    ], selection: binding)
    let entries = DewMenuEntry.entries(items)
    XCTAssertEqual(entries.map(\.title), ["Ask", "A", "B", "C", "Other…"], "a section's in line, no title or divider")
    XCTAssertEqual(entries.map(\.checked), [false, false, true, false, false])
    XCTAssertEqual(items.count, 5, "Ask, two sections, a divider and Other…")
    guard let (c, path) = found(DewMenuEntry.find("C", in: entries)) else { return }
    XCTAssertEqual(path, "C")
    c.pick()
    XCTAssertEqual(selection, "c")
  }

  /// A `.button`-style menu: its items come from the list it's drawn from, given to `.opensMenu(_:)`.
  func testAMarkedMenuIsListedFromItsItems() async throws {
    var picked: [String] = []
    let items: [DewMenuItem] = [
      .button("Rename") { picked.append("rename") },
      .menu("Color", [.button("Blue", checked: true) { picked.append("blue") }, .button("Red") { picked.append("red") }]),
      .button("Use for New Workspaces", enabled: false) { picked.append("default") },
      .divider,
      .section("Advanced", [.button("Load unpacked extension") { picked.append("load") }]),
    ]
    let host = NSHostingView(rootView: HStack {
      // Drawn by SwiftUI, as the app's `.buttonStyle(.basic)` menus are (in a test a plain `.button` menu is AppKit's).
      Text("…").frame(width: 40, height: 30).opensMenu(items)
      // A control SwiftUI draws itself, marked without items: nothing to read.
      Text("?").frame(width: 40, height: 30).opensMenu()
    })
    let window = window(host)
    try await Task.sleep(for: .milliseconds(200))
    let probes = all(MenuControlProbeView.self, in: host).sorted { $0.frame.minX < $1.frame.minX }
    XCTAssertEqual(probes.count, 2)
    let listed = probes[0].convert(probes[0].bounds, to: nil), unlisted = probes[1].convert(probes[1].bounds, to: nil)
    let entries = try XCTUnwrap(DewBackgroundMenus.items(at: NSPoint(x: listed.midX, y: listed.midY), in: window))
    XCTAssertEqual(entries.map(\.id), ["1", "2", "3", "4"], "dividers and section titles aren't counted")
    XCTAssertEqual(entries.map(\.title), ["Rename", "Color", "Use for New Workspaces", "Load unpacked extension"])
    XCTAssertEqual(entries[1].submenu?.map(\.id), ["2.1", "2.2"])
    XCTAssertEqual(entries[1].submenu?.map(\.checked), [true, false])
    XCTAssertEqual(entries[2].enabled, false)
    XCTAssertTrue(DewBackgroundMenus.opensMenu(at: NSPoint(x: unlisted.midX, y: unlisted.midY), in: window))
    XCTAssertNil(DewBackgroundMenus.items(at: NSPoint(x: unlisted.midX, y: unlisted.midY), in: window),
                 "a mark without items can't be listed: refused as before")
    found(DewMenuEntry.find("2.2:Red", in: entries))?.0.pick()
    found(DewMenuEntry.find("rename", in: entries))?.0.pick()
    XCTAssertEqual(picked, ["red", "rename"])

    // The list draws the real menu: AppKit's, read back, has the same items.
    let drawn = NSHostingView(rootView: Menu { DewMenuContent(items) } label: { Text("…") }.menuStyle(.borderlessButton))
    _ = self.window(drawn)
    try await Task.sleep(for: .milliseconds(200))
    let menu = try XCTUnwrap(all(NSPopUpButton.self, in: drawn).first)
    let real = DewMenuEntry.entries(of: menu)
    XCTAssertEqual(real.map(\.title), entries.map(\.title))
    XCTAssertEqual(real.map(\.enabled), entries.map(\.enabled))
    XCTAssertEqual(real[1].submenu?.map(\.title), entries[1].submenu?.map(\.title))
  }

  /// `DewLazyMenuButton` and closure-backed `.opensMenu { ... }` build items only on demand (never during layout),
  /// reflect updated live state on every subsequent probe or `DewMenuItem.nsMenu` build, and dispatch actions cleanly.
  func testALazyMarkedMenuEvaluatesItemsOnlyWhenProbed() async throws {
    var calls = 0
    var badge = "1"
    var picked: [String] = []
    let makeItems: @MainActor () -> [DewMenuItem] = {
      calls += 1
      let current = badge
      return [
        .button("Extension (\(current))") { picked.append("probe:\(current)") },
        .menu("More", [.button("Sub", checked: true) { picked.append("sub") }]),
        .button("Disabled", enabled: false) { picked.append("disabled") },
        .divider,
        .section("Settings", [.button("Workspace Settings") { picked.append("settings") }]),
      ]
    }
    let host = NSHostingView(rootView: DewLazyMenuButton(items: makeItems) {
      Text("⋮").frame(width: 40, height: 30)
    }.buttonStyle(.plain))
    let window = window(host)
    try await Task.sleep(for: .milliseconds(200))
    XCTAssertEqual(calls, 0, "DewLazyMenuButton must not evaluate items during initial view layout")
    let probe = try XCTUnwrap(all(MenuControlProbeView.self, in: host).first)
    let frame = probe.convert(probe.bounds, to: nil)
    let point = NSPoint(x: frame.midX, y: frame.midY)
    let first = try XCTUnwrap(DewBackgroundMenus.items(at: point, in: window))
    XCTAssertEqual(calls, 1)
    XCTAssertEqual(first.map(\.title), ["Extension (1)", "More", "Disabled", "Workspace Settings"])
    let firstMenu = DewMenuEntry.entries(DewMenuItem.nsMenu(makeItems()))
    XCTAssertEqual(calls, 2)
    XCTAssertEqual(firstMenu.map(\.title), ["Extension (1)", "More", "Disabled", "Workspace Settings"])
    XCTAssertEqual(firstMenu[1].submenu?.first?.checked, true)
    XCTAssertEqual(firstMenu[2].enabled, false)
    badge = "2"
    let second = try XCTUnwrap(DewBackgroundMenus.items(at: point, in: window))
    XCTAssertEqual(calls, 3)
    XCTAssertEqual(second.map(\.title), ["Extension (2)", "More", "Disabled", "Workspace Settings"])
    let secondMenu = DewMenuEntry.entries(DewMenuItem.nsMenu(makeItems()))
    XCTAssertEqual(calls, 4)
    XCTAssertEqual(secondMenu.map(\.title), ["Extension (2)", "More", "Disabled", "Workspace Settings"])
    second[0].pick()
    secondMenu[0].pick()
    secondMenu[1].submenu?.first?.pick()
    XCTAssertEqual(picked, ["probe:2", "probe:2", "sub"])
  }

  /// A marked control under a layer in a hosting view of its own (Dew's modals) isn't what a click reaches: not listed.
  func testAMarkedMenuUnderAnotherLayerIsntListed() async throws {
    let items: [DewMenuItem] = [.button("Rename") {}]
    let content = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
    let window = window(content)
    let below = NSHostingView(rootView: Text("…").frame(width: 40, height: 30).opensMenu(items).frame(width: 320, height: 240))
    below.frame = content.bounds
    content.addSubview(below)
    below.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(200))
    let probe = try XCTUnwrap(all(MenuControlProbeView.self, in: below).first)
    let frame = probe.convert(probe.bounds, to: nil)
    let point = NSPoint(x: frame.midX, y: frame.midY)
    XCTAssertEqual(DewBackgroundMenus.items(at: point, in: window)?.map(\.title), ["Rename"], "on top: listed")
    let over = NSHostingView(rootView: Color.gray.contentShape(Rectangle()).onTapGesture {}.frame(width: 320, height: 240))
    over.frame = content.bounds
    content.addSubview(over)
    over.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(200))
    XCTAssertNil(DewBackgroundMenus.items(at: point, in: window), "under another layer: not")
    over.removeFromSuperview()
    let button = NSButton(frame: content.bounds)
    content.addSubview(button)
    XCTAssertNil(DewBackgroundMenus.items(at: point, in: window), "under an AppKit control: not")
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
