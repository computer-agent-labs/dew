import XCTest
@testable import DewCore

/// Chrome's key bindings (`extensions.commands`, keys as `Command::AcceleratorToString` writes them on the Mac) read as
/// the extensions' "Activate the extension" shortcuts.
final class ExtensionActionShortcutsTests: XCTestCase {
  func testChromesMacKeysReadAsShortcuts() {
    let rows: [(String, Shortcut?)] = [
      ("Command+Shift+X", Shortcut("x", [.command, .shift])),
      // On the Mac, Chrome's stored "Ctrl" is ⌃ (a manifest's Ctrl was made Command before it was stored).
      ("Ctrl+Shift+Y", Shortcut("y", [.control, .shift])),
      ("Alt+Command+9", Shortcut("9", [.option, .command])),
      ("Command+Comma", Shortcut(",", .command)),
      ("Alt+Period", Shortcut(".", .option)),
      ("Ctrl+Alt+Up", Shortcut(.upArrow, [.control, .option])),
      ("Command+Delete", Shortcut(.deleteForward, .command)),
      ("Alt+Shift+PageDown", Shortcut(.pageDown, [.option, .shift])),
      ("Command+Space", Shortcut(.space, .command)),
      ("Shift+X", nil),  // Chrome takes none without ⌘, ⌃ or ⌥
      ("Command+Shift", nil),
      ("Command+X+Y", nil),
      ("Command+Insert", nil),  // no Mac key
      ("MediaPlayPause", nil),
      ("Command+x", nil),
      ("", nil),
    ]
    for (accelerator, expected) in rows {
      XCTAssertEqual(ExtensionActionShortcut.shortcut(chromeAccelerator: accelerator), expected, accelerator)
    }
  }

  /// Only this Mac's action commands: the action command of every manifest version, not a named command (Chromium runs
  /// those) nor another platform's key.
  func testOnlyTheMacsActionCommandsAreActionShortcuts() {
    typealias Entry = ExtensionActionShortcut.BindingEntry
    let entries = [
      Entry(key: "mac:Command+Shift+X", extensionID: "pm", commandName: "_execute_action"),
      Entry(key: "mac:Alt+Shift+B", extensionID: "mv2", commandName: "_execute_browser_action"),
      Entry(key: "mac:Alt+Shift+P", extensionID: "page", commandName: "_execute_page_action"),
      Entry(key: "mac:Command+Shift+L", extensionID: "pm", commandName: "lock"),
      Entry(key: "windows:Ctrl+Shift+X", extensionID: "win", commandName: "_execute_action"),
      Entry(key: "mac:Insert", extensionID: "bad", commandName: "_execute_action"),
    ]
    XCTAssertEqual(ExtensionActionShortcut.actionShortcuts(from: entries), [
      ExtensionActionShortcut(extensionID: "mv2", shortcut: Shortcut("b", [.option, .shift])),
      ExtensionActionShortcut(extensionID: "page", shortcut: Shortcut("p", [.option, .shift])),
      ExtensionActionShortcut(extensionID: "pm", shortcut: Shortcut("x", [.command, .shift])),
    ])
  }

  /// The cache answers again only while the page, the workspace and both revisions are what it was made from; a
  /// change to any one (a page switch or another profile's page, a workspace switch, an install or scope change, a key
  /// set at dew://extensions/shortcuts in any profile) works it out again at the next key press.
  @MainActor
  func testTheCacheIsRemadeWhenAnythingItIsMadeFromChanges() {
    final class Page {}
    let cache = ExtensionActionShortcutCache()
    let a = Page(), b = Page()
    let base = ExtensionActionShortcutCache.Inputs(workspace: UUID(), modelRevision: 1, keyBindingsRevision: 1)
    var made = 0
    func ask(_ page: AnyObject, _ inputs: ExtensionActionShortcutCache.Inputs) -> [ExtensionActionShortcut] {
      cache.shortcuts(page: page, inputs: inputs) {
        made += 1
        return [ExtensionActionShortcut(extensionID: "e\(made)", shortcut: Shortcut("y", [.option, .shift]))]
      }
    }
    _ = ask(a, base)
    XCTAssertEqual(ask(a, base).first?.extensionID, "e1", "nothing changed: the same keys, not worked out again")
    XCTAssertEqual(made, 1)
    var inputs = base
    let rows: [(String, AnyObject, (inout ExtensionActionShortcutCache.Inputs) -> Void)] = [
      ("another page (or another profile's)", b, { _ in }),
      ("a workspace switch", b, { $0.workspace = UUID() }),
      ("an install, update or scope change", b, { $0.modelRevision += 1 }),
      ("a key set, cleared or assigned at install", b, { $0.keyBindingsRevision += 1 }),
      ("back to the first page", a, { _ in }),
    ]
    for (what, page, change) in rows {
      let before = made
      change(&inputs)
      _ = ask(page, inputs)
      XCTAssertEqual(made, before + 1, what)
      _ = ask(page, inputs)
      XCTAssertEqual(made, before + 1, "\(what): then kept")
    }
    // A page gone and another made: never the old page's keys, even at the same address.
    var gone: Page? = Page()
    _ = ask(gone!, inputs)
    let count = made
    gone = nil
    _ = ask(Page(), inputs)
    XCTAssertEqual(made, count + 1, "a new page after one went away")
  }
}
