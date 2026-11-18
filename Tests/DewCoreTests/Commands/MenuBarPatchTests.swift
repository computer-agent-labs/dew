import AppKit
import XCTest
@testable import DewCore

/// The menu bar patched in place after a remap (`MenuBarModel.canPatch`, `Item.apply(to:)`): after each mapping change,
/// every item patched from the menu built before shows what a menu built fresh would, by title, key equivalent,
/// modifiers and action; and a change to the items themselves isn't patchable.
@MainActor
final class MenuBarPatchTests: XCTestCase {
  private struct Built {
    var menu: NSMenu
    var items: [String: NSMenuItem]
  }

  private static let commandAction = Selector(("runCommand:"))

  /// The model's menus as `MenuBarBuilder` builds its command and standard-action items (system items are placeholders:
  /// their keys are the app's, not the mapping's).
  private func build(_ model: MenuBarModel) -> Built {
    let main = NSMenu()
    var items: [String: NSMenuItem] = [:]
    for menu in model.menus {
      let parent = NSMenuItem()
      let sub = NSMenu(title: menu.title)
      for entry in menu.items {
        switch entry.kind {
        case .separator:
          sub.addItem(.separator())
        case .system:
          sub.addItem(withTitle: entry.title, action: nil, keyEquivalent: "")
        case .command(let id):
          let item = NSMenuItem(title: entry.title, action: Self.commandAction, keyEquivalent: "")
          item.representedObject = id.rawValue
          entry.apply(to: item)
          items[entry.id] = item
          sub.addItem(item)
        case .standardAction(let selector):
          let item = NSMenuItem(title: entry.title, action: NSSelectorFromString(selector), keyEquivalent: "")
          entry.apply(to: item)
          items[entry.id] = item
          sub.addItem(item)
        }
      }
      parent.submenu = sub
      main.addItem(parent)
    }
    return Built(menu: main, items: items)
  }

  /// What the patch does (`MenuBarBuilder.patch`).
  private func patch(_ built: Built, to model: MenuBarModel) {
    for entry in model.menus.flatMap(\.items) where entry.takesTitleAndShortcut {
      guard let item = built.items[entry.id] else { return XCTFail("no item for \(entry.id)") }
      entry.apply(to: item)
    }
  }

  private struct Look: Equatable, CustomStringConvertible {
    var title: String
    var key: String
    var modifiers: UInt
    var action: String
    var represented: String
    var localizes: Bool
    var description: String { "\(title) [\(key) \(modifiers)] \(action) \(represented) localizes=\(localizes)" }
  }

  private func looks(_ menu: NSMenu) -> [[Look]] {
    menu.items.map { parent in
      (parent.submenu?.items ?? []).map { item in
        Look(title: item.title, key: item.keyEquivalent, modifiers: item.keyEquivalentModifierMask.rawValue,
             action: item.action.map(NSStringFromSelector) ?? "-", represented: item.representedObject as? String ?? "-",
             localizes: item.allowsAutomaticKeyEquivalentLocalization)
      }
    }
  }

  func testPatchedMenuMatchesAFreshBuildAfterEachRemap() {
    let env = CommandEnvironment(context: PreviewCommandContext.sample(), settingsPersistence: InMemorySettingsPersistence())
    let changes: [(String, () -> Void)] = [
      ("Zoom In on ⌘J", { env.shortcuts.setShortcuts([Shortcut("j", .command)], for: .zoomIn) }),
      ("Print on ⌥⇧⌘P", { env.shortcuts.setShortcuts([Shortcut("p", [.command, .option, .shift])], for: .printPage) }),
      ("Print with no shortcut", { env.shortcuts.setShortcuts([], for: .printPage) }),
      ("New Window on ⌃⌘N", { env.shortcuts.setShortcuts([Shortcut("n", [.command, .control])], for: .newWindow) }),
      ("Traditional", { env.setMappingMode(.traditional) }),
      ("Modern", { env.setMappingMode(.modern) }),
      ("Zoom In back", { env.shortcuts.setShortcuts([Shortcut("=", .command)], for: .zoomIn) }),
    ]
    var model = env.menuBarModel()
    let built = build(model)
    var changed = 0
    for (name, change) in changes {
      change()
      let next = env.menuBarModel()
      if next != model { changed += 1 }
      XCTAssertTrue(model.canPatch(to: next), "\(name): a remap keeps the items")
      patch(built, to: next)
      XCTAssertEqual(looks(built.menu), looks(build(next).menu), "\(name): patched = fresh build")
      model = next
    }
    XCTAssertGreaterThan(changed, 0, "the remaps changed the menu")
  }

  /// A cleared shortcut goes back to a new item's key, mask and localization.
  func testClearingAShortcutLooksLikeANewItem() {
    let fresh = NSMenuItem(title: "Print", action: Self.commandAction, keyEquivalent: "")
    let item = NSMenuItem(title: "Print", action: Self.commandAction, keyEquivalent: "")
    MenuBarModel.Item(id: "print", title: "Print", kind: .command(.printPage), shortcut: Shortcut("p", [.command, .shift])).apply(to: item)
    XCTAssertEqual(item.keyEquivalent, "p")
    MenuBarModel.Item(id: "print", title: "Print", kind: .command(.printPage)).apply(to: item)
    XCTAssertEqual(item.keyEquivalent, fresh.keyEquivalent)
    XCTAssertEqual(item.keyEquivalentModifierMask, fresh.keyEquivalentModifierMask)
    XCTAssertEqual(item.allowsAutomaticKeyEquivalentLocalization, fresh.allowsAutomaticKeyEquivalentLocalization)
  }

  func testChangedItemsNeedANewBuild() {
    let env = CommandEnvironment(context: PreviewCommandContext.sample(), settingsPersistence: InMemorySettingsPersistence())
    let model = env.menuBarModel()
    var added = model
    added.menus[1].items.append(MenuBarModel.Item(id: "extra", title: "Extra", kind: .command(.showHelp)))
    var moved = model
    moved.menus[1].items.swapAt(0, 1)
    var otherKind = model
    otherKind.menus[1].items[0].kind = .standardAction("selectAll:")
    var systemTitle = model
    systemTitle.menus[0].items[0].title = "About Something"
    var menuTitle = model
    menuTitle.menus[2].title = "Edit2"
    for (name, other) in [("added", added), ("moved", moved), ("other kind", otherKind), ("system title", systemTitle), ("menu title", menuTitle)] {
      XCTAssertFalse(model.canPatch(to: other), name)
    }
    var retitled = model
    retitled.menus[1].items[0].title = "New Window Here"
    XCTAssertTrue(model.canPatch(to: retitled), "a command's new title is patched")
  }
}
