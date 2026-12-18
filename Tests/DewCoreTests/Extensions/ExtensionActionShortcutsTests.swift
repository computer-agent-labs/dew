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

  // MARK: Clashes with Dew's own keys (`ExtensionShortcutClashes`)

  /// An In Chromium key of an extension that's on somewhere clashes when Dew takes that key over a page; Global keys
  /// (macOS gives them to the extension first), an extension that's off everywhere or gone, and keys Dew doesn't take
  /// don't. Named by the manifest's description, "Activate the extension" for the action's, the command's name when it
  /// has none; keys and scopes read from Chrome's entries.
  func testAClashIsAnInChromiumKeyDewTakesOfAnExtensionThatIsOn() {
    typealias Entry = ExtensionActionShortcut.BindingEntry
    let bindings = ExtensionKeyBinding.keyBindings(from: [
      Entry(key: "mac:Alt+Shift+D", extensionID: "tools", commandName: "toggle", profile: "p"),
      Entry(key: "mac:Alt+Shift+A", extensionID: "tools", commandName: "addSite"),
      Entry(key: "mac:Alt+Shift+D", extensionID: "tools", commandName: "toggle", profile: "p/w"),  // a workspace's, the same
      Entry(key: "mac:Alt+Shift+D", extensionID: "tools", commandName: "toggle", profile: "p"),  // read twice
      Entry(key: "mac:Command+Shift+Y", extensionID: "pm", commandName: "_execute_action"),
      Entry(key: "mac:Command+Shift+L", extensionID: "pm", commandName: "autofill_login", isGlobal: true),
      Entry(key: "mac:Command+Shift+9", extensionID: "pm", commandName: "untitled"),
      Entry(key: "mac:Alt+Shift+D", extensionID: "off", commandName: "toggle"),
      Entry(key: "windows:Alt+Shift+D", extensionID: "tools", commandName: "toggle"),
    ])
    XCTAssertEqual(bindings.filter(\.isGlobal).map(\.commandName), ["autofill_login"])
    let dew: [Shortcut: CommandID] = [Shortcut("d", [.option, .shift]): .doneSideSubPages, Shortcut("y", [.command, .shift]): .newPage,
                                      Shortcut("l", [.command, .shift]): .newPageInSide, Shortcut("9", [.command, .shift]): .goToFavorite(9)]
    var asked: [String] = []
    let clashes = ExtensionShortcutClashes.find(bindings: bindings, extensions: ["tools": "Page Tools", "pm": "Bitwarden"],
                                                titles: { asked.append($0); return $0 == "tools" ? ["toggle": "Toggle"] : [:] },
                                                dewTakes: { key in dew[key].map { ($0, key, false) } })
    XCTAssertEqual(clashes.map(\.name), ["Bitwarden: Activate the extension", "Bitwarden: untitled", "Page Tools: Toggle"])
    XCTAssertEqual(clashes.last?.profiles, ["p", "p/w"], "one clash, in each profile that has it")
    XCTAssertEqual(clashes.map(\.dewCommand), [.newPage, .goToFavorite(9), .doneSideSubPages])
    XCTAssertEqual(Set(asked), ["pm", "tools"], "each extension's names read once")
    XCTAssertEqual(asked.count, 2)
  }

  /// A clash is told once while it lasts: told again only after it's gone (either key changed, made Global, the
  /// extension gone) and back. Gone is seen only in a profile whose keys were read: a separate-cookies workspace's clash
  /// isn't forgotten on a launch that hasn't opened that workspace yet, then told again when it opens. The same clash in
  /// another profile isn't news either.
  func testAClashIsToldOnceWhileItLasts() {
    func clash(_ id: String, _ key: Character, in profiles: Set<String>) -> ExtensionShortcutClash {
      ExtensionShortcutClash(extensionID: id, extensionName: id, commandName: "c", commandTitle: "C", shortcut: Shortcut(key, [.option, .shift]),
                             dewCommand: .doneSideSubPages, dewShortcut: Shortcut(key, [.option, .shift]), profiles: profiles)
    }
    let account: Set<String> = ["p"], both: Set<String> = ["p", "p/w"]
    var told: [String] = []
    func check(_ clashes: [ExtensionShortcutClash], loaded: Set<String>, installed: Set<String>?, _ expected: [String],
               _ what: String, line: UInt = #line) {
      let result = ExtensionShortcutClashes.toAnnounce(clashes, announced: told, loadedProfiles: loaded, installed: installed)
      XCTAssertEqual(result.announce.map(\.extensionID), expected, what, line: line)
      told = result.announced
    }
    check([clash("a", "d", in: ["p/w"]), clash("b", "e", in: ["p"])], loaded: both, installed: ["a", "b"], ["a", "b"], "new ones are told")
    check([clash("a", "d", in: ["p/w"]), clash("b", "e", in: ["p"])], loaded: both, installed: ["a", "b"], [], "and not again")
    check([], loaded: [], installed: nil, [], "keys not read yet: nothing taken as gone")
    check([clash("b", "e", in: ["p"])], loaded: account, installed: ["a", "b"], [], "a launch before the workspace opens")
    check([clash("a", "d", in: ["p/w"]), clash("b", "e", in: ["p"])], loaded: both, installed: ["a", "b"], [], "a still told once it does")
    check([clash("a", "d", in: both), clash("b", "e", in: ["p"])], loaded: both, installed: ["a", "b"], [], "the same clash in the account's")
    check([clash("a", "d", in: ["p"]), clash("b", "e", in: ["p"])], loaded: both, installed: ["a", "b"], [], "a's key changed in the workspace")
    check([clash("b", "e", in: ["p"])], loaded: both, installed: ["a", "b"], [], "and in the account's")
    check([clash("a", "d", in: ["p/w"]), clash("b", "e", in: ["p"])], loaded: both, installed: ["a", "b"], ["a"], "and back: told again")
    check([clash("b", "e", in: ["p"])], loaded: account, installed: ["b"], [], "a uninstalled, its workspace not open")
    check([clash("a", "d", in: ["p/w"]), clash("b", "e", in: ["p"])], loaded: both, installed: ["a", "b"], ["a"], "a back with its key")
    check([], loaded: [], installed: nil, [], "b's keys not read, Chrome's list not current")
    check([clash("b", "e", in: ["p"])], loaded: account, installed: ["a", "b"], [], "so b stays told")
  }
}
