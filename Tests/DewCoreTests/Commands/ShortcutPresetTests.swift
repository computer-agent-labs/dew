import XCTest
@testable import DewCore

/// "Set up my shortcuts like Arc": the browsers' tables, the change one card makes (the style, each key and what it takes
/// it from), applying it as one write, and its one Undo.
@MainActor
final class ShortcutPresetTests: XCTestCase {
  private func makeEnv(_ settings: CommandSettings = CommandSettings()) -> CommandEnvironment {
    CommandEnvironment(context: PreviewCommandContext.sample(), settingsPersistence: InMemorySettingsPersistence(settings))
  }

  // MARK: Tables

  /// Every row's keys parse, every command is one Settings › Shortcuts can change, a key does one job in a table, and
  /// each row names one of its table's sources. Names find their table; one Dew doesn't know finds none.
  func testEveryTableReadsAndNamesRealCommands() throws {
    let env = makeEnv()
    var names: Set<String> = []
    for table in BrowserShortcutTable.all {
      XCTAssertFalse(table.sources.isEmpty, table.id)
      var jobs: [Shortcut: CommandID] = [:]
      for row in table.rows {
        XCTAssertTrue(table.sources.indices.contains(row.source), "\(table.id): \(row.action)'s source")
        for keys in row.keys {
          let shortcut = try XCTUnwrap(DewKeys.parse(keys), "\(table.id): \(row.action): \(keys)")
          guard case .command(let id) = row.match else { continue }
          XCTAssertTrue(env.registry.remappableOrder.contains(id), "\(table.id): \(row.action) → \(id.rawValue) can take keys")
          XCTAssertNil(env.row(id)?.fixedShortcut, "\(table.id): \(id.rawValue) isn't fixed")
          if let other = jobs[shortcut] { XCTAssertEqual(other, id, "\(table.id): \(keys) does one job") }
          jobs[shortcut] = id
        }
      }
      for name in Set([table.id, table.name.lowercased()] + table.aliases) {
        XCTAssertTrue(names.insert(name).inserted, "\(name) names one browser")
      }
    }
    XCTAssertEqual(BrowserShortcutTable.named("Google Chrome")?.id, "chrome")
    XCTAssertEqual(BrowserShortcutTable.named("the Arc browser")?.id, "arc")
    XCTAssertEqual(BrowserShortcutTable.named("Brave")?.id, "chrome")
    XCTAssertEqual(BrowserShortcutTable.named("Helium")?.id, "chrome")
    XCTAssertNil(BrowserShortcutTable.named("Netscape"))
    XCTAssertEqual(BrowserShortcutTable.knownNames.joined(separator: ", "), "Arc, Ardia, Aside, Brave, Chrome, Dia, Edge, Firefox, Helium, Safari")
    XCTAssertNil(BrowserShortcutTable.named("SigmaOS"), "no table for it yet")
  }

  /// Each browser from Dew's own keys makes a card a person can read: no key Dew refuses, no clash left behind, and
  /// applying it twice changes nothing more.
  func testEachBrowserAppliesCleanlyFromDewsOwnKeys() {
    for table in BrowserShortcutTable.all {
      let env = makeEnv()
      let plan = ShortcutPreset.plan(table, env: env)
      XCTAssertEqual(plan.styleAfter.mode, table.style, table.id)
      XCTAssertTrue(plan.refused.isEmpty, "\(table.id): \(plan.refused)")
      XCTAssertLessThanOrEqual(plan.keys.count, 25, "\(table.id): a card a person can read")
      XCTAssertEqual(env.settings.settings, CommandSettings(), "\(table.id): working it out changes nothing")
      ShortcutPreset.apply(plan, env: env)
      for key in plan.keys {
        let shortcut = DewKeys.parse(key.keys)!
        XCTAssertTrue(env.shortcuts.shortcuts(for: CommandID(key.command)).contains(shortcut), "\(table.id): \(key.keys) is \(key.command)'s")
        XCTAssertFalse(env.shortcuts.conflictingShortcuts.contains(shortcut), "\(table.id): \(key.keys) left on one command")
      }
      XCTAssertTrue(ShortcutPreset.plan(table, env: env).isEmpty, "\(table.id): applied, nothing left to change")
    }
  }

  // MARK: Arc

  /// From Modern: Classic, then Arc's keys where Classic's differ, each taken from the command that had it; the key only
  /// the person sets is said rather than changed, and what Dew has nothing for isn't said.
  func testArcFromModernTakesItsKeys() throws {
    let env = makeEnv()
    let plan = ShortcutPreset.plan(.arc, env: env)
    XCTAssertEqual(plan.styleBefore.mode, .modern)
    XCTAssertTrue(plan.changesStyle)
    let pin = try XCTUnwrap(plan.keys.first { $0.keys == "cmd+d" })
    XCTAssertEqual(pin.command, CommandID.togglePinPage.rawValue)
    XCTAssertEqual(pin.glyphs, "⌘D")
    XCTAssertEqual(pin.from, CommandID.savePage.rawValue, "Classic's ⌘D saves the page")
    let spaces = try XCTUnwrap(plan.keys.first { $0.keys == DewKeys.parse("opt+cmd+left")!.dewDescription })
    XCTAssertEqual(spaces.command, CommandID.previousWorkspace.rawValue)
    XCTAssertEqual(spaces.from, CommandID.previousPageInActive.rawValue, "Chrome's previous tab in Classic")
    XCTAssertFalse(plan.keys.contains { $0.keys == "cmd+s" }, "Classic's ⌘S already shows the sidebar")
    XCTAssertEqual(plan.yours, ["Clear unpinned tabs (⇧⌘K)"], "Clean up workspace is a command only the person gives keys")
    XCTAssertFalse(plan.keys.contains { $0.keys == DewKeys.parse("cmd+shift+t")!.dewDescription }, "Classic's ⇧⌘T already reopens a page")
    let text = plan.text(applied: false)
    XCTAssertTrue(text.contains("Shortcut style: Modern → Classic"), text)
    XCTAssertTrue(text.contains("⌘D (cmd+d) → "), text)
    XCTAssertFalse(text.contains("Copy current tab URL as Markdown"), "what Dew has nothing for isn't said: \(text)")
  }

  /// A question about Arc's keys is answered from Arc's table, each row with the Dew command that
  /// does the same job and this person's keys for it as they are now; what Dew has nothing for says so; a browser
  /// that's another's table says whose; one Dew doesn't know gets the list it knows. Nothing changes.
  func testALookupAnswersFromTheTableWithThePersonsKeysNow() throws {
    let env = makeEnv()
    let before = env.settings.settings
    let arc = BrowserShortcutTable.arc.lookup(asked: "Arc", env: env)
    let pin = try XCTUnwrap(arc.split(separator: "\n").first { $0.hasPrefix("- Pin/Unpin current tab: ⌘D → ") }, arc)
    let title = try XCTUnwrap(env.commandTitle(for: .togglePinPage))
    XCTAssertTrue(pin.contains("→ \(title), "), String(pin))
    XCTAssertFalse(arc.contains(CommandID.togglePinPage.rawValue), "Dew's names, not its ids, which the model could repeat: \(pin)")
    XCTAssertFalse(pin.contains("(the same)"), "Modern doesn't pin with ⌘D: \(pin)")
    XCTAssertTrue(arc.contains("- Copy current tab URL as Markdown: ⌥⇧⌘C → not in Dew"), arc)
    let clear = try XCTUnwrap(arc.split(separator: "\n").first { $0.hasPrefix("- Clear unpinned tabs: ⇧⌘K → ") }, arc)
    XCTAssertTrue(clear.hasSuffix("; you can't give it keys or offer to: only the person can, in Settings › Shortcuts"), "no card Dew Agent can't put up: \(clear)")
    XCTAssertTrue(arc.contains("web.archive.org"), "names its source: \(arc)")
    XCTAssertTrue(arc.split(separator: "\n").last?.contains("never name a key from memory") == true, arc)
    XCTAssertFalse(arc.contains("Chrome's"), arc)
    XCTAssertEqual(env.settings.settings, before, "a lookup changes nothing")

    ShortcutPreset.apply(ShortcutPreset.plan(.arc, env: env), env: env)
    let after = BrowserShortcutTable.arc.lookup(asked: "Arc", env: env)
    XCTAssertTrue(after.contains("- Pin/Unpin current tab: ⌘D → \(title), here ⌘D"), after)
    XCTAssertTrue(after.split(separator: "\n").contains { $0.hasPrefix("- Pin/Unpin current tab:") && $0.hasSuffix("(the same)") }, after)

    // Only keys that work for the person, as Help says them: a single key says it's one ("B" alone reads as a key
    // missing its ⌘), and one that's off says nothing (Classic turns single keys off; a new profile starts on it).
    func bookmark(_ env: CommandEnvironment) throws -> String {
      let safari = BrowserShortcutTable.safari.lookup(asked: "Safari", env: env)
      return try String(XCTUnwrap(safari.split(separator: "\n").first { $0.hasPrefix("- Add Bookmark: ⌘D → ") }, safari))
    }
    let single = try bookmark(makeEnv())
    XCTAssertTrue(single.contains(", a single-key shortcut (no ⌘, ⌥ or ⌃: just the key)"), "Modern's Save page has a single key: \(single)")
    var classic = CommandSettings()
    classic.switchMappingMode(to: .classic)
    XCTAssertFalse(classic.enableSingleKeyShortcuts, "Classic starts with single keys off")
    let classicEnv = makeEnv(classic)
    XCTAssertTrue(classicEnv.shortcuts.shortcuts(for: .savePage).contains { $0.isSingleKey }, "Save page has a single key, off")
    let off = try bookmark(classicEnv)
    XCTAssertFalse(off.contains("single-key"), "a key that does nothing isn't given: \(off)")
    XCTAssertTrue(off.contains("here ⌘D (the same)"), off)
    classic.enableSingleKeyShortcuts = true
    XCTAssertFalse(try bookmark(makeEnv(classic)).contains("single-key"), "on, but Classic gives every key to the page first")
    classic.shortcutPreference = .preferWebsiteInFocusMode
    XCTAssertTrue(try bookmark(makeEnv(classic)).contains("single-key"), "on and before the page, it's given")

    // Another browser's keys as it lists them, not moved by Dew's layout table: Ardia's ⌃⇧] on a German Mac.
    let german = makeEnv()
    german.shortcuts.setKeyboardLayout("com.apple.keylayout.German")
    let pane = BrowserShortcutTable.ardia.lookup(asked: "Ardia", env: german)
    XCTAssertTrue(pane.contains(": ⌃⇧] or ⌃⇧[ → "), pane)

    // Several sources: each row says which.
    let dia = BrowserShortcutTable.dia.lookup(asked: "Dia", env: env)
    XCTAssertTrue(dia.contains("[3] Dia 1.21.0 release notes (a dated release note"), dia)
    XCTAssertTrue(dia.split(separator: "\n").filter { $0.hasPrefix("- ") }.allSatisfy { $0.hasSuffix("]") }, dia)

    // Dew Agent's lookup by a browser's name is the private repository's (`DewAgentShortcutLookupTests`).
  }

  /// Applied and undone: every key, the style, single keys and "When shortcuts clash" as they were.
  func testOneUndoPutsTheStyleAndEveryKeyBack() {
    let env = makeEnv()
    let before = env.settings.settings
    let plan = ShortcutPreset.plan(.arc, env: env)
    ShortcutPreset.apply(plan, env: env)
    XCTAssertEqual(env.shortcuts.mappingMode, .classic)
    XCTAssertEqual(env.shortcuts.shortcuts(for: .togglePinPage).first, DewKeys.parse("cmd+d"), "Arc's key first: what hints show")
    XCTAssertFalse(env.shortcuts.shortcuts(for: .savePage).contains(DewKeys.parse("cmd+d")!))
    XCTAssertTrue(ShortcutPreset.undo(ShortcutPresetChange(plan: plan), env: env).isEmpty)
    let after = env.settings.settings
    XCTAssertEqual(after.remappedCommands, before.remappedCommands)
    XCTAssertEqual(after.keysSavedSinceAnywhere, before.keysSavedSinceAnywhere)
    XCTAssertEqual(ShortcutPresetPlan.Style(after), ShortcutPresetPlan.Style(before), "style, single keys, when shortcuts clash")
    XCTAssertEqual(env.shortcuts.standardMapping, env.shortcuts.defaultStandardMapping, "Modern's defaults (Go to favorite for two rows)")
  }

  /// The person's own shortcuts stay, except a key the browser needs: theirs on another command moves; theirs on the
  /// browser's own command stays after the browser's. Undo gives every one of them back.
  func testThePersonsOwnShortcutsStayExceptKeysTheBrowserNeeds() throws {
    var settings = CommandSettings()
    let mine = Shortcut("8", [.control, .option, .shift])
    settings.remappedCommands[CommandID.reloadPage.rawValue] = [mine]
    settings.remappedCommands[CommandID.duplicateMainPage.rawValue] = [DewKeys.parse("cmd+d")!]
    let env = makeEnv(settings)
    let before = env.settings.settings
    let plan = ShortcutPreset.plan(.arc, env: env)
    let pin = try XCTUnwrap(plan.keys.first { $0.keys == "cmd+d" })
    XCTAssertEqual(pin.from, CommandID.duplicateMainPage.rawValue, "their ⌘D moves to Arc's Pin")
    ShortcutPreset.apply(plan, env: env)
    XCTAssertEqual(env.shortcuts.shortcuts(for: .reloadPage), [DewKeys.parse("cmd+r")!, mine], "Arc's ⌘R first, theirs kept")
    XCTAssertEqual(env.shortcuts.shortcuts(for: .duplicateMainPage), [])
    XCTAssertTrue(ShortcutPreset.undo(ShortcutPresetChange(plan: plan), env: env).isEmpty)
    XCTAssertEqual(env.settings.settings.remappedCommands, before.remappedCommands)
    XCTAssertEqual(env.shortcuts.mappingMode, .modern)

    // With three Favorite rows a key of theirs on Go to favorite 8 is theirs too: the key moves from it, said so.
    var favorites = CommandSettings()
    favorites.remappedCommands[CommandID.goToFavorite(7).rawValue] = [DewKeys.parse("cmd+d")!]
    let rows = makeEnv(favorites)
    rows.shortcuts.favoritePlaces = 9
    let moved = try XCTUnwrap(ShortcutPreset.plan(.arc, env: rows).keys.first { $0.keys == "cmd+d" })
    XCTAssertEqual(moved.from, CommandID.goToFavorite(7).rawValue)
  }

  /// A key changed after the card stays the person's; the rest comes back, and Undo again finds it back already.
  func testUndoKeepsAKeyChangedSince() {
    let env = makeEnv()
    let plan = ShortcutPreset.plan(.arc, env: env)
    ShortcutPreset.apply(plan, env: env)
    let later = Shortcut("9", [.control, .option, .shift])
    env.shortcuts.setShortcuts([later], for: .togglePinPage)
    let change = ShortcutPresetChange(plan: plan)
    XCTAssertEqual(ShortcutPreset.undo(change, env: env), [env.commandTitle(for: .togglePinPage)!])
    XCTAssertEqual(env.shortcuts.shortcuts(for: .togglePinPage), [later])
    XCTAssertEqual(env.shortcuts.mappingMode, .modern)
    XCTAssertTrue(env.shortcuts.shortcuts(for: .savePage).contains(Shortcut("b")), "the rest is back")
    XCTAssertEqual(ShortcutPreset.undo(change, env: env), [env.commandTitle(for: .togglePinPage)!], "still theirs, nothing else to do")
  }

  // MARK: Keys an older Dew saved

  /// New Window's keys saved by an older Dew list ⌥⌘N, which reads as ⌘N while Search from anywhere keeps ⌥⌘N. Chrome's
  /// split view takes ⌥⌘N: New Window keeps ⌘N (and the person's own key), and no key is left on two commands.
  func testChromeKeepsNewWindowsKeysSavedByAnOlderDew() {
    var settings = CommandSettings()
    let mine = Shortcut("x", [.command, .control])
    settings.remappedCommands[CommandID.newWindow.rawValue] = [Shortcut("n", [.command, .option]), mine]
    let env = makeEnv(settings)
    XCTAssertEqual(env.shortcuts.shortcuts(for: .newWindow), [Shortcut("n", .command), mine], "read as ⌘N today")
    let before = env.settings.settings
    let plan = ShortcutPreset.plan(.chrome, env: env)
    ShortcutPreset.apply(plan, env: env)
    XCTAssertTrue(env.shortcuts.shortcuts(for: .newWindow).contains(Shortcut("n", .command)), "⌘N stays New Window's")
    XCTAssertTrue(env.shortcuts.shortcuts(for: .newWindow).contains(mine))
    XCTAssertTrue(env.shortcuts.conflictingShortcuts.isEmpty, "\(env.shortcuts.conflictingShortcuts.map(\.dewDescription))")
    XCTAssertTrue(ShortcutPreset.undo(ShortcutPresetChange(plan: plan), env: env).isEmpty)
    XCTAssertEqual(env.settings.settings.remappedCommands, before.remappedCommands)
    XCTAssertEqual(env.settings.settings.keysSavedSinceAnywhere, before.keysSavedSinceAnywhere, "read as an older Dew's again")
    XCTAssertEqual(env.shortcuts.shortcuts(for: .newWindow), [Shortcut("n", .command), mine])
  }

  /// Lazy Search's keys saved by an older Dew don't list ⌘J, which reads as added today. Firefox's ⌘K saves its keys
  /// anew and its ⌘J (Downloads) takes the quick search's; Undo puts the older list back as an older Dew's, so ⌘J is the
  /// quick search's again.
  func testUndoGivesTheQuickSearchItsKeyBack() {
    var settings = CommandSettings()
    settings.remappedCommands[CommandID.lazySearch.rawValue] = [Shortcut(.space), Shortcut("/")]
    let env = makeEnv(settings)
    let quick = env.shortcuts.shortcuts(for: .lazySearch)
    XCTAssertTrue(quick.contains(Shortcut("j", .command)), "read with ⌘J today")
    let before = env.settings.settings
    let plan = ShortcutPreset.plan(.firefox, env: env)
    ShortcutPreset.apply(plan, env: env)
    XCTAssertTrue(env.shortcuts.shortcuts(for: .lazySearch).contains(Shortcut("k", .command)), "Firefox's ⌘K")
    XCTAssertTrue(ShortcutPreset.undo(ShortcutPresetChange(plan: plan), env: env).isEmpty)
    XCTAssertEqual(env.settings.settings.remappedCommands, before.remappedCommands)
    XCTAssertEqual(env.settings.settings.keysSavedSinceAnywhere, before.keysSavedSinceAnywhere)
    XCTAssertEqual(env.shortcuts.shortcuts(for: .lazySearch), quick, "⌘J the quick search's again")
  }

  /// Reopen closed page's keys saved by an older Dew list ⇧⌘T: Arc, then Undo, gives it and the quick search their keys
  /// back as they read before.
  func testArcUndoKeepsReopensKeysSavedByAnOlderDew() {
    var settings = CommandSettings()
    settings.switchMappingMode(to: .classic)
    let mine = Shortcut("x", [.command, .control])
    settings.remappedCommands[CommandID.reopenClosedPage.rawValue] = [Shortcut("t", [.command, .shift]), mine]
    let env = makeEnv(settings)
    let quick = env.shortcuts.shortcuts(for: .lazySearch)
    let reopen = env.shortcuts.shortcuts(for: .reopenClosedPage)
    let plan = ShortcutPreset.plan(.arc, env: env)
    ShortcutPreset.apply(plan, env: env)
    XCTAssertEqual(env.shortcuts.shortcuts(for: .reopenClosedPage).first, Shortcut("t", [.command, .shift]), "Arc's ⇧⌘T")
    XCTAssertTrue(ShortcutPreset.undo(ShortcutPresetChange(plan: plan), env: env).isEmpty)
    XCTAssertEqual(env.shortcuts.shortcuts(for: .lazySearch), quick)
    XCTAssertEqual(env.shortcuts.shortcuts(for: .reopenClosedPage), reopen)
  }

  // MARK: Firefox

  /// Firefox's ⌘J opens Downloads: from Classic it takes ⌘J from the quick search, and the card says so.
  func testFirefoxTakesCommandJFromTheQuickSearch() throws {
    var settings = CommandSettings()
    settings.switchMappingMode(to: .classic)
    let env = makeEnv(settings)
    let plan = ShortcutPreset.plan(.firefox, env: env)
    let downloads = try XCTUnwrap(plan.keys.first { $0.keys == DewKeys.parse("cmd+j")!.dewDescription })
    XCTAssertEqual(downloads.command, CommandID.toggleDownloadsManager.rawValue)
    XCTAssertEqual(downloads.from, CommandID.lazySearch.rawValue, "Classic's quick search is ⌘J")
    XCTAssertEqual(downloads.glyphs, "⌘J")
    ShortcutPreset.apply(plan, env: env)
    XCTAssertFalse(env.shortcuts.shortcuts(for: .lazySearch).contains(Shortcut("j", .command)), "⌘J left the quick search")
    XCTAssertTrue(ShortcutPreset.undo(ShortcutPresetChange(plan: plan), env: env).isEmpty)
    XCTAssertEqual(env.shortcuts.shortcuts(for: .lazySearch).last, Shortcut("j", .command), "and came back")
    XCTAssertEqual(env.settings.settings.keysSavedSinceAnywhere, [], "no mark left behind")
  }

  // MARK: Chrome

  /// Classic already is Chrome's: the card is the few keys Chrome has added since, Search from anywhere's ⌥⌘N included
  /// (Chrome's split view), said on the card.
  func testChromeFromClassicTakesSearchFromAnywheresKeysAndSaysSo() throws {
    var settings = CommandSettings()
    settings.switchMappingMode(to: .classic)
    let env = makeEnv(settings)
    let plan = ShortcutPreset.plan(.chrome, env: env)
    XCTAssertFalse(plan.changesStyle)
    let split = try XCTUnwrap(plan.keys.first { $0.command == CommandID.newPageInSide.rawValue && $0.from != nil })
    XCTAssertEqual(split.from, CommandID.searchFromAnyApp.rawValue)
    XCTAssertEqual(plan.yours, ["Open the Delete Browsing Data options (⇧⌘⌫)"])
    XCTAssertLessThan(plan.keys.count, 8, "\(plan.keys.map(\.keys))")
  }

  // MARK: Undo list

  /// The undo list keeps the card as one entry, read back after a relaunch, and says it in a line.
  func testTheUndoListKeepsThePresetAsOneEntry() throws {
    let env = makeEnv()
    let plan = ShortcutPreset.plan(.arc, env: env)
    let entry = HelpChange(what: .shortcutPreset(ShortcutPresetChange(plan: plan)), chat: "c")
    let ledger = HelpChangeLedger(defaults: UserDefaults(suiteName: "preset-\(UUID())")!)
    ledger.record(entry)
    XCTAssertEqual(ledger.changes, [entry])
    XCTAssertTrue(entry.line.hasPrefix("Shortcuts like Arc: Classic, "), entry.line)
    XCTAssertTrue(ledger.recentText().contains("Shortcut style: modern → classic"), ledger.recentText())
    XCTAssertTrue(ledger.recentText().contains("cmd+d → "), ledger.recentText())
    XCTAssertEqual(plan.title, "Set up shortcuts like Arc?")
  }
}
