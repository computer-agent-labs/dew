#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Settings' search: Settings opened plain has the focus in the title row's field,
/// so typing shows the settings that match as a page in place of the tab's; Enter on the first jumps to
/// its tab (or the one it's on) and marks its row with Dew's brackets; Esc clears the text first, then closes Settings. Stills of each
/// state, light and dark.
extension UISuites {
  func addSettingsSearchTests(_ s: E2ESuite) {
    s.test("settings search: open plain, type, Enter marks the row; Esc clears, then closes; stills light and dark",
           timeout: 240, requires: [.shellDriver, .foreground, .captures]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let savedScheme = app.colorScheme
      let savedAfter = SettingsJump.after
      // The mark stays until the stills are taken: its hold never ends here.
      SettingsJump.after = { _, _ in }
      ctx.onCleanup {
        SettingsJump.after = savedAfter
        SettingsJump.clear()
        env.modals.dismiss()
        app.colorScheme = savedScheme
      }
      @MainActor func mark() -> NSView? {
        func find(_ v: NSView) -> NSView? {
          if v.identifier?.rawValue == "settings.search.mark" { return v }
          for sub in v.subviews { if let found = find(sub) { return found } }
          return nil
        }
        return w.contentView.flatMap { find($0.superview ?? $0) }
      }
      @MainActor func openPlain() async throws {
        env.modals.dismiss()
        await ctx.sleep(0.3)
        env.modals.present(.accountPreferences(nil))
        try await ctx.waitUntil("Settings with its search field", timeout: 4) { E2EViewFrames.frame("preferences.search", in: w) != nil }
        await ctx.sleep(0.5)
      }
      @MainActor func still(_ name: String) async {
        await ctx.sleep(0.6)
        w.displayIfNeeded()
        CATransaction.flush()
        ctx.capture(w, "settings-search/\(name)")
      }

      for (look, scheme) in [("light", ColorSchemeSetting.light), ("dark", .dark)] {
        app.colorScheme = scheme
        await ctx.sleep(0.6)

        // At rest: the field in the title row, focused (typing goes straight in).
        try await openPlain()
        await still("1-rest/\(look)")

        // Typing "dark": Theme comes first (its words: dark mode), on the results page.
        await E2EInput.type("dark", in: w)
        try await ctx.waitUntil("Theme is the first result", timeout: 3) {
          E2EViewFrames.frame("preferences.search.result.settings.theme", in: w) != nil
        }
        ctx.expect(E2EViewFrames.frame("preferences.search.page", in: w) != nil, "the results are a page")
        if look == "light" {
          ctx.expectEqual(SettingsSearch.search("dark", in: SettingsSearch.entries()).first?.anchor, "settings.theme", "Theme first")
        }
        // A search with live rows: switches, menus and chevrons.
        for _ in 0..<4 { await E2EInput.press(.delete, in: w) }
        await E2EInput.type("shortcut", in: w)
        try await ctx.waitUntil("Shortcut style is listed", timeout: 3) {
          E2EViewFrames.frame("preferences.search.result.settings.shortcut-mapping", in: w) != nil
        }
        await still("2-typing-shortcut/\(look)")
        // "fit": Fit pages that are slightly too wide, with its switch.
        for _ in 0..<8 { await E2EInput.press(.delete, in: w) }
        await E2EInput.type("fit", in: w)
        try await ctx.waitUntil("Fit pages that are slightly too wide is listed", timeout: 3) {
          E2EViewFrames.frame("preferences.search.result.settings.fit-wide-pages", in: w) != nil
        }
        await still("2b-typing-fit/\(look)")
        // "previews": Page previews with its switch.
        for _ in 0..<3 { await E2EInput.press(.delete, in: w) }
        await E2EInput.type("previews", in: w)
        try await ctx.waitUntil("Page previews is listed", timeout: 3) {
          E2EViewFrames.frame("preferences.search.result.settings.page-previews", in: w) != nil
        }
        await still("2c-typing-previews/\(look)")

        // Esc with text clears it; Settings stays.
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("the results are gone", timeout: 2) {
          E2EViewFrames.frame("preferences.search.result.settings.shortcut-mapping", in: w) == nil
        }
        ctx.expect(env.modals.modal == .accountPreferences(nil), "Esc with text keeps Settings open")

        // Enter on "protected video": Advanced, the row scrolled into sight and marked.
        await E2EInput.type("protected video", in: w)
        try await ctx.waitUntil("Play protected video with WebKit is listed", timeout: 3) {
          E2EViewFrames.frame("preferences.search.result.settings.play-protected-video-with-webkit", in: w) != nil
        }
        await E2EInput.press(.returnKey, in: w)
        try await ctx.waitUntil("Advanced is shown", timeout: 3) { env.modals.shownPreferencesCategory == .advanced }
        try await ctx.waitUntil("the row is marked", timeout: 3) { mark() != nil }
        if let row = E2EViewFrames.visibleFrame("settings.play-protected-video-with-webkit", in: w), let m = mark() {
          let markFrame = m.convert(m.bounds, to: nil)
          ctx.expect(abs(markFrame.midY - row.midY) < 2 && abs(markFrame.height - row.height) < 2, "the brackets sit on the row",
                     "mark \(markFrame) row \(row)")
        } else {
          ctx.expect(false, "Play protected video with WebKit is in sight after the jump")
        }
        await still("3-jump-protected-video/\(look)")
        SettingsJump.clear()

        // Enter on a row of the tab that's open (General's Ask before quitting): the row under the results is marked at
        // once, and the search's own clearing doesn't take the mark away.
        try await openPlain()
        await E2EInput.type("before quitting", in: w)
        try await ctx.waitUntil("Ask before quitting is listed", timeout: 3) {
          E2EViewFrames.frame("preferences.search.result.settings.quit-protection", in: w) != nil
        }
        await E2EInput.press(.returnKey, in: w)
        try await ctx.waitUntil("Ask before quitting is marked on General", timeout: 3) { mark() != nil }
        await ctx.sleep(0.3)
        ctx.expect(mark() != nil, "the mark stays after the jump")
        ctx.expect(env.modals.shownPreferencesCategory == .general, "still General")
        SettingsJump.clear()

        // Esc with an empty field closes Settings.
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("Settings closes", timeout: 3) { env.modals.modal == nil }
      }
    }

    // ⌘Z after the search's words were cleared while it keeps the keys (Esc with text, the field's ✕): the typing that was
    // cleared doesn't come back as an undo that names words no longer there (it threw out of range and quit Dew).
    s.test("settings search: ⌘Z after Esc or the ✕ cleared the typed words leaves the field empty, Settings open",
           timeout: 90, requires: [.shellDriver, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      ctx.onCleanup { env.modals.dismiss() }
      // ⌘Z in the field with nothing of its own to undo goes on to Dew's last step: with earlier tests' steps on the app's
      // stack it would undo one of theirs (a page moved, then marked done, back in the list).
      app.undoStack.removeAll { _ in true }
      try await ctx.env.ensureForeground(w)
      env.modals.present(.accountPreferences(nil))
      try await ctx.waitUntil("Settings with its search field", timeout: 4) { E2EViewFrames.frame("preferences.search", in: w) != nil }
      await ctx.sleep(0.5)
      /// The title row's field: the search field where `preferences.search` is.
      @MainActor func searchField() -> PrefSearchField? {
        guard let at = E2EViewFrames.frame("preferences.search", in: w) else { return nil }
        func find(_ v: NSView) -> PrefSearchField? {
          if let f = v as? PrefSearchField, f.convert(f.bounds, to: nil).intersects(at) { return f }
          for sub in v.subviews { if let found = find(sub) { return found } }
          return nil
        }
        return w.contentView.flatMap { find($0.superview ?? $0) }
      }
      let search = try ctx.unwrap(searchField(), "Settings' search field")
      @MainActor func editor() -> NSTextView? { w.firstResponder as? NSTextView }
      @MainActor func undoByKey(_ label: String) async throws {
        await E2EInput.press("z", modifiers: .command, in: w, via: .send)
        await ctx.sleep(0.3)
        ctx.expect(env.modals.modal == .accountPreferences(nil), "\(label): Settings stays open")
        ctx.expectEqual(search.text, "", "\(label): the field stays empty")
      }
      try await ctx.waitUntil("the search field has the keys", timeout: 3) { editor() != nil }
      // Typing undone once (its own Undo), then more typing.
      await E2EInput.type("abc def", in: w, via: .send)
      await E2EInput.press("z", modifiers: .command, in: w, via: .send)
      try await ctx.waitUntil("⌘Z undoes the typing", timeout: 2) { search.text.isEmpty }

      // Esc with words clears them and the field keeps the keys.
      await E2EInput.type("ghi", in: w, via: .send)
      await E2EInput.press(.escape, in: w, via: .send)
      try await ctx.waitUntil("Esc clears the words", timeout: 2) { search.text.isEmpty }
      ctx.expect(editor() != nil, "the field keeps the keys after Esc")
      try await undoByKey("⌘Z after Esc")

      // The ✕ at the field's end.
      await E2EInput.type("jkl", in: w, via: .send)
      try await ctx.waitUntil("the ✕ shows", timeout: 2) { search.subviews.contains { $0 is BasicButton && !$0.isHidden } }
      search.layoutSubtreeIfNeeded()
      let clear = try ctx.unwrap(search.subviews.first { $0 is BasicButton && !$0.isHidden }, "the ✕")
      let at = clear.convert(NSPoint(x: clear.bounds.midX, y: clear.bounds.midY), to: nil)
      await E2EInput.click(at: at, in: w)
      try await ctx.waitUntil("the ✕ clears the words", timeout: 2) { search.text.isEmpty }
      ctx.expect(editor() != nil, "the field keeps the keys after the ✕")
      try await undoByKey("⌘Z after the ✕")
    }

    // Rows whose controls moved into a sheet over Settings › AI (`AISettingsSheets`) are found as before; Enter marks
    // their row on the page and opens nothing, as Waypoints' row (Settings has one way of showing a sub-view).
    s.test("settings search: Enter on How Tidy sorts, Folders or auto mode's sign-ins marks its row on AI and opens no sheet; with Use your files off, its switch",
           timeout: 120, requires: [.shellDriver, .foreground, .captures]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let ai = try E2EDew.backend(ctx).ai
      let saved = (enabled: ai.enabled, chat: ai.isSwitchedOn(.chat), files: ai.isSwitchedOn(.files), tidy: ai.isSwitchedOn(.tidyTabs))
      let savedAfter = SettingsJump.after
      SettingsJump.after = { _, _ in }
      ctx.onCleanup {
        SettingsJump.after = savedAfter
        SettingsJump.clear()
        env.modals.dismiss()
        ai.enabled = saved.enabled
        ai.set(.chat, on: saved.chat)
        ai.set(.files, on: saved.files)
        ai.set(.tidyTabs, on: saved.tidy)
      }
      ai.enabled = true
      ai.set(.chat, on: true)
      ai.set(.files, on: true)
      ai.set(.tidyTabs, on: true)
      @MainActor func mark() -> NSView? {
        func find(_ v: NSView) -> NSView? {
          if v.identifier?.rawValue == "settings.search.mark" { return v }
          for sub in v.subviews { if let found = find(sub) { return found } }
          return nil
        }
        return w.contentView.flatMap { find($0.superview ?? $0) }
      }
      @MainActor func search(_ text: String, for anchor: String) async throws {
        SettingsJump.clear()
        env.modals.dismiss()
        await ctx.sleep(0.3)
        env.modals.present(.accountPreferences(nil))
        try await ctx.waitUntil("Settings with its search field", timeout: 4) { E2EViewFrames.frame("preferences.search", in: w) != nil }
        await ctx.sleep(0.5)
        await E2EInput.type(text, in: w)
        try await ctx.waitUntil("\(anchor) is listed", timeout: 3) { E2EViewFrames.frame("preferences.search.result.\(anchor)", in: w) != nil }
        await E2EInput.press(.returnKey, in: w)
      }
      @MainActor func expectMarked(_ frame: String, _ what: String) async throws {
        try await ctx.waitUntil("\(what) is marked", timeout: 3) { mark() != nil }
        if let target = E2EViewFrames.frame(frame, in: w), let m = mark() {
          let marked = m.convert(m.bounds, to: nil)
          ctx.expect(abs(marked.midY - target.midY) < 2 && abs(marked.height - target.height) < 2, "the brackets sit on \(what)",
                     "mark \(marked) \(what) \(target)")
        } else {
          ctx.expect(false, "\(what) is on screen after the jump")
        }
      }

      try await search("how tidy", for: "settings.tidy-instructions")
      try await ctx.waitUntil("AI is shown", timeout: 3) { env.modals.shownPreferencesCategory == .dewAgent }
      // How Tidy sorts is in Page features' sheet: the jump marks Page features' row, which opens it.
      try await expectMarked("preferences.find.page-features", "Page features' row")
      ctx.expect(env.modals.shownSettingsSheetID == nil, "no sheet: the row opens it")
      await ctx.sleep(0.4)
      ctx.capture(w, "settings-search/4-jump-tidy-row")

      // Folders are behind Use your files' Manage: "ai folders" finds that switch's row. Results go by tab, and
      // Appearance's Sidebar spacing line names folders too, so "folders" alone holds that row first.
      try await search("ai folders", for: "preferences.find.ai-\(AIFeature.files.rawValue)")
      try await expectMarked("preferences.find.ai-\(AIFeature.files.rawValue)", "Use your files' row")
      ctx.expect(env.modals.shownSettingsSheetID == nil, "no sheet: the row's Manage opens it")
      await ctx.sleep(0.4)
      ctx.capture(w, "settings-search/5-jump-folders-row")

      // Auto mode's sign-ins switch is in its sheet: the jump marks Auto mode's row, whose Configure opens it.
      try await search("allow sign", for: "preferences.find.auto-sign-ins")
      try await expectMarked("preferences.find.auto-mode", "Auto mode's row")
      ctx.expect(env.modals.shownSettingsSheetID == nil, "no sheet: Configure opens it")

      // Ask Dew off hides the switches nested under it: the jump lands on Ask Dew's.
      ai.set(.chat, on: false)
      ctx.onCleanup { ai.set(.chat, on: true) }
      try await search("ai folders", for: "preferences.find.ai-\(AIFeature.files.rawValue)")
      try await expectMarked("settings.\(AIFeature.chat.settingKey)", "Ask Dew's switch")
    }
  }
}
