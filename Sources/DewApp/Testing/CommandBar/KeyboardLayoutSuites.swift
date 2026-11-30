#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import Carbon.HIToolbox
import DewCore

/// The active keyboard layout's keys, really pressed: HID events, whose characters the system makes from the selected
/// input source, through the monitor, the pipeline, the page and the menus.
/// On a US layout it's the baseline; a test Mac runs it with other layouts selected.
extension CommandTrackSuites {
  static func keyboardLayoutTests(_ s: E2ESuite) {
    let web: Set<E2ERequirement> = [.shellDriver, .commandDriver, .fixtures, .realEngine, .foreground]

    s.test("keyboard layout: the active layout's keys — shortcuts on the keys printing their characters or the key macOS gives them, ⌘ + the number row, a page's event.key / code, the menus' keys, a layout switch",
           timeout: 150, requires: web) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let env = system.env
      try await ctx.env.ensureForeground(w)
      let original = try ctx.unwrap(E2EInputSources.currentID(), "current keyboard layout")
      let layout = try ctx.unwrap(KeyboardLayoutCharacters(sourceID: original), "\(original)'s key data")
      ctx.log("layout \(original)")
      ctx.onCleanup {
        if E2EInputSources.currentID() != original { E2EInputSources.select(original) }
      }

      let url = try ctx.fixture("/keyboard/layout.html")
      let tab = await d.e2eCreateTab(url: url, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, tab) }
      let b = try ctx.unwrap(d.e2eBrowser(tabID: tab), "page browser")
      try await ctx.waitForJS(b, "window.__ready === true", timeout: 15)

      /// The page has the keyboard, no field focused: where Dew's shortcuts apply.
      @MainActor func focusPage() async throws {
        _ = try await ctx.js(b, "(document.activeElement && document.activeElement.blur(), true)")
        if let view = ctx.pageView(in: b.view) { w.makeFirstResponder(view) }
        await ctx.sleep(0.15)
      }

      /// Runs `combo` and waits for `command` to be what Dew ran last.
      @MainActor func expectCommand(_ combo: E2EInputSources.Combo, _ command: CommandID, _ what: String) async {
        await E2EInputSources.press(combo)
        let ok = await ctx.poll(timeout: 2.5) { env.lastExecutedCommandID == command }
        ctx.expect(ok, "\(original): \(what) — \(combo) runs \(command.rawValue)", "ran \(env.lastExecutedCommandID?.rawValue ?? "nothing")")
      }

      /// Closes what a ⌘T opened (the command bar, the new page) and comes back to the fixture.
      @MainActor func undoNewPage(_ before: Set<String>) async {
        await E2EInputSources.press(.init(keyCode: UInt16(kVK_Escape), flags: [], label: "⎋"))
        _ = await ctx.poll(timeout: 2) { env.modals.modal == nil }
        for id in d.e2eWorkspaces().flatMap(\.tabs).map(\.id) where !before.contains(id) { await d.e2eCloseTab(id: id) }
        await d.e2eSelectTab(id: tab)
        _ = await ctx.poll(timeout: 5) { ctx.isDisplayed(d, w, tab) }
      }

      // 1. ⌘T: the key printing T under ⌘ (the layout's ⌘ table).
      try await ctx.step("⌘T is the key printing T") {
        try await focusPage()
        let t = try ctx.unwrap(E2EInputSources.key(printing: "t", on: layout, flags: .command), "a key printing t under ⌘")
        let before = Set(d.e2eWorkspaces().flatMap(\.tabs).map(\.id))
        await expectCommand(t, .newPage, "⌘T")
        await undoNewPage(before)
      }

      // 2. ⌘ + the number row's first key is ⌘1, whatever it prints (AZERTY's &).
      try await ctx.step("⌘ + the number row is the digit") {
        try await focusPage()
        let one = E2EInputSources.Combo(keyCode: 18, flags: .command, label: layout.eventCharacters(forKeyCode: 18, flags: []) ?? "?")
        if ["com.apple.keylayout.Dvorak-Left", "com.apple.keylayout.Dvorak-Right"].contains(original) {
          ctx.log("\(original): its number row is rearranged, ⌘ + it follows the labels")
        } else {
          // ⌘1 is the window's first workspace; when that's Quick it goes through Go to Quick (`goToWorkspace(_:)`),
          // which opens a New Page with Lazy Search there.
          let quick = env.context.numberedWorkspaceIDs.first == Workspace.quickWorkspaceId
          let before = Set(d.e2eWorkspaces().flatMap(\.tabs).map(\.id))
          await expectCommand(one, quick ? .goToQuick : .goToWorkspace(0), "⌘1")
          if quick { await undoNewPage(before) }
        }
      }

      // 3. ⌘ shortcuts on characters: the key printing it under ⌘ (off the number row), else the key macOS gives it
      // (AppKit's key-equivalent localization, as the app asked it: `SystemKeyTranslator.prepareCommandKeys`), else
      // none. The label shows that key.
      // Back / Forward have a key on every Latin layout: where no key prints [ or ], the
      // app must have macOS's (an empty answer is a broken probe, not a layout without them). The keys themselves are
      // the unit tests' (`KeyboardLayoutTests.appKitAnswers`, measured here).
      let translator = system.pipeline.translator
      for character: Character in ["[", "]"] where E2EInputSources.key(printing: character, on: layout, flags: .command, offTheNumberRow: true) == nil {
        ctx.expect(translator.commandKeyCode(for: character, modifiers: .command) != nil, "\(original): macOS gives ⌘\(character) a key")
      }
      try await ctx.step("⌘[ ⌘] ⌘- ⌘; on the key printing them, or the key macOS gives them") {
        for (character, command) in [("[", CommandID.goBackInActive), ("]", .goForwardInActive), ("-", .zoomOut), (";", .toggleFocus)] {
          try await focusPage()
          if let combo = E2EInputSources.key(printing: Character(character), on: layout, flags: .command, offTheNumberRow: true) {
            await expectCommand(combo, command, "⌘\(character)")
          } else if let keyCode = translator.commandKeyCode(for: Character(character), modifiers: .command) {
            // The key's own character (a dead key's too: French ^, Spanish ´).
            let label = layout.shortcutCharacters(forKeyCode: keyCode, command: false).label
            await expectCommand(.init(keyCode: keyCode, flags: .command, label: label.map(String.init) ?? "?"), command,
                                "⌘\(character) on the key macOS gives it")
            if command != .toggleFocus {
              ctx.expectEqual(env.shortcuts.displayShortcut(for: command)?.key.character, label,
                              "\(original): ⌘\(character)'s label is the key macOS gives it")
            }
          } else {
            ctx.log("\(original): no key prints \(character) and macOS gives ⌘\(character) none")
          }
        }
      }

      // 3b. Classic's ⇧⌘[ / ⇧⌘] (previous / next page, before the page): with ⇧ too, the key printing [ or the key
      // macOS gives ⇧⌘[ (asked with ⇧⌘).
      try await ctx.step("⇧⌘[ / ⇧⌘] in Classic") {
        let mode = env.shortcuts.mappingMode
        if mode != .classic { env.setMappingMode(.classic) }
        defer { if mode != .classic { env.setMappingMode(mode) } }
        for (character, command) in [("[", CommandID.previousPageInActive), ("]", .nextPageInActive)] {
          try await focusPage()
          let flags: ShortcutModifiers = [.command, .shift]
          if let combo = E2EInputSources.key(printing: Character(character), on: layout, flags: flags, offTheNumberRow: true) {
            await expectCommand(combo, command, "⇧⌘\(character)")
          } else if let keyCode = translator.commandKeyCode(for: Character(character), modifiers: flags) {
            let label = layout.shortcutCharacters(forKeyCode: keyCode, command: false).label.map(String.init) ?? "?"
            ctx.log("\(original): macOS gives ⇧⌘\(character) key \(keyCode) (\(label))")
            await expectCommand(.init(keyCode: keyCode, flags: flags, label: label), command, "⇧⌘\(character) on the key macOS gives it")
          } else {
            ctx.log("\(original): no key prints \(character) and macOS gives ⇧⌘\(character) none")
          }
        }
      }

      // 4. The page: event.key is the layout's character, event.code the physical key; typed text is the layout's.
      try await ctx.step("a page sees the layout's keys") {
        try await ctx.focusField("field", in: b, window: w)
        _ = try await ctx.js(b, "window.__reset()")
        let codes: [(UInt16, String)] = [(12, "KeyQ"), (0, "KeyA"), (6, "KeyZ"), (13, "KeyW"), (16, "KeyY"), (18, "Digit1")]
        let typed = codes.map { layout.eventCharacters(forKeyCode: $0.0, flags: []) ?? "" }
        for (code, _) in codes { await E2EInputSources.press(.init(keyCode: code, flags: [], label: "")) }
        let value = try? await ctx.waitForJS(b, "window.__fieldValue().length >= \(typed.joined().count) ? window.__fieldValue() : null", timeout: 5)
        ctx.expectEqual(value?.string, typed.joined(), "\(original): typed text is the layout's")
        let keys = try await ctx.js(b, "window.__keys")
        let seen = (0..<codes.count).map { keys[$0]["key"].string ?? "?" }
        let physical = (0..<codes.count).map { keys[$0]["code"].string ?? "?" }
        ctx.expectEqual(seen, typed, "\(original): event.key")
        ctx.expectEqual(physical, codes.map(\.1), "\(original): event.code is the physical key")
        ctx.log("\(original): page keys \(zip(seen, physical).map { "\($0)/\($1)" })")
      }

      // 5. The menus' key equivalents are the labels Dew shows (`ShortcutStore.keycap`), rebuilt for this layout: a letter
      // with ⇧ as its capital, which AppKit reads as the ⇧ (`Shortcut.menuKeyEquivalent`).
      try await ctx.step("the menus show the keys pressed on this layout") {
        var checked: [String] = []
        @MainActor func walk(_ menu: NSMenu) {
          for item in menu.items {
            if let submenu = item.submenu { walk(submenu) }
            guard !item.keyEquivalent.isEmpty, let raw = item.representedObject as? String,
                  let shown = env.shortcuts.displayShortcut(for: CommandID(rawValue: raw)) else { continue }
            ctx.expectEqual(item.keyEquivalent, shown.menuKeyEquivalent.key, "\(original): \(item.title)'s key")
            ctx.expect(!item.allowsAutomaticKeyEquivalentLocalization, "\(original): \(item.title) isn't moved by AppKit again", "")
            checked.append("\(item.title) \(shown.glyphDescription)")
          }
        }
        if let main = NSApp.mainMenu { walk(main) }
        ctx.expect(!checked.isEmpty, "\(original): menu items with keys", "")
        ctx.log("\(original): menus \(checked)")
      }

      // 6. A layout switch is followed at once: the system's input-source notification rebuilds the shortcuts before any
      // key (what a switch made while another app is in front relies on; the harness can't put Dew back in front on
      // the test Mac, so Dew stays in front here), and the next ⌘T is the new layout's.
      try await ctx.step("a layout switch is followed before the next key") {
        guard let other = E2EInputSources.enabledLatinLayouts().first(where: { $0 != original }),
              let otherLayout = KeyboardLayoutCharacters(sourceID: other) else {
          ctx.log("no second Latin layout enabled: switch not checked")
          return
        }
        E2EInputSources.select(other)
        let followed = await ctx.poll(timeout: 3) { env.shortcuts.layoutID == other }
        ctx.expect(followed, "\(original) → \(other): the shortcuts follow without a key", env.shortcuts.layoutID ?? "nil")
        try await focusPage()
        let t = try ctx.unwrap(E2EInputSources.key(printing: "t", on: otherLayout, flags: .command), "a key printing t on \(other)")
        let before = Set(d.e2eWorkspaces().flatMap(\.tabs).map(\.id))
        await expectCommand(t, .newPage, "⌘T after switching to \(other)")
        await undoNewPage(before)
        E2EInputSources.select(original)
        _ = await ctx.poll(timeout: 5) { E2EInputSources.currentID() == original }
      }
    }
  }
}

/// Input sources and real key presses for the layout E2E.
@MainActor
enum E2EInputSources {
  struct Combo: CustomStringConvertible {
    let keyCode: UInt16
    let flags: ShortcutModifiers
    let label: String
    var description: String { "\(flags.glyphs)\(label) (key \(keyCode))" }
  }

  static func currentID() -> String? {
    guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else { return nil }
    return id(source)
  }

  static func id(_ source: TISInputSource) -> String? {
    guard let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
    return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
  }

  /// Enabled ASCII-capable keyboard layouts.
  static func enabledLatinLayouts() -> [String] {
    let properties = [kTISPropertyInputSourceType as String: kTISTypeKeyboardLayout as String] as CFDictionary
    let list = TISCreateInputSourceList(properties, false)?.takeRetainedValue() as? [TISInputSource] ?? []
    return list.filter { source in
      guard let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsASCIICapable) else { return false }
      return CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(pointer).takeUnretainedValue())
    }.compactMap(id)
  }

  static func select(_ layoutID: String) {
    let properties = [kTISPropertyInputSourceID as String: layoutID] as CFDictionary
    guard let source = (TISCreateInputSourceList(properties, false)?.takeRetainedValue() as? [TISInputSource])?.first else { return }
    TISSelectInputSource(source)
  }

  /// The main-block key printing `character` (lowercased) with `flags`' ⌘ table, as the system types it
  /// (`offTheNumberRow`: not a number-row key, which is its digit under ⌘).
  static func key(printing character: Character, on layout: KeyboardLayoutCharacters, flags: ShortcutModifiers,
                  offTheNumberRow: Bool = false) -> Combo? {
    let table: ShortcutModifiers = flags.contains(.command) ? .command : []
    guard let code = KeyboardLayoutCharacters.mainBlockKeyCodes.first(where: {
      !(offTheNumberRow && KeyboardLayoutCharacters.digitRowKeyCodes.contains($0))
        && layout.eventCharacters(forKeyCode: $0, flags: table)?.lowercased() == String(character)
    }) else { return nil }
    return Combo(keyCode: code, flags: flags, label: layout.eventCharacters(forKeyCode: code, flags: []) ?? "?")
  }

  /// A real key press at the HID level: the system makes its characters from the selected input source.
  static func press(_ combo: Combo) async {
    var flags: CGEventFlags = []
    if combo.flags.contains(.command) { flags.insert(.maskCommand) }
    if combo.flags.contains(.shift) { flags.insert(.maskShift) }
    if combo.flags.contains(.option) { flags.insert(.maskAlternate) }
    if combo.flags.contains(.control) { flags.insert(.maskControl) }
    let source = CGEventSource(stateID: .hidSystemState)
    for down in [true, false] {
      let event = CGEvent(keyboardEventSource: source, virtualKey: combo.keyCode, keyDown: down)
      event?.flags = flags
      event?.post(tap: .cghidEventTap)
      try? await Task.sleep(nanoseconds: 40_000_000)
    }
    try? await Task.sleep(nanoseconds: 60_000_000)
  }
}
