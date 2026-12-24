
#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import Carbon.HIToolbox
import ObjectiveC
import DewCore

private enum Step { case click(NSPoint), type(String) }

private final class Passes { var list: [CommandTrackSuites.CommitPass] = [] }

/// Keyboard delivery end to end (part of the `cmd` suite): every typed key reaches a page field exactly once — in tabs
/// Dew creates and in tabs Chrome creates itself (`chrome.tabs.create`: Chromium re-dispatches the keys those pages
/// leave unhandled; report: Dashlane's web app typed every character twice) — and typing into an extension popup's
/// field is text, not Dew single-key shortcuts.
///
/// Input: real posted key events when the app is in front. Otherwise (background test mode, another app in front) the
/// same events go straight to the main window while it reports itself key, so Chromium re-dispatches exactly as it
/// does in the foreground; the log says which path ran.
extension CommandTrackSuites {
  /// What the app recorded of a command bar opening's first Core Animation commit (each renderer's
  /// `commandBarFirstCommit(session:)`: KeyboardTypingSuites).
  enum CommandBarFirstCommit: Equatable {
    /// Not recorded in this run (why): the trace is off (a perf run's `--e2e-frames=off`).
    case unavailable(String)
    /// Recorded, but that opening's first commit hasn't come yet.
    case pending
    /// That opening's first commit: nil when it held the bar and its New Page together, else what it held.
    case recorded(problem: String?)
    /// Recorded, but it can't tell (why, with what it held): keys typed after ⌘T reached the bar before its first commit,
    /// and the bar was left for layout. Their edits mark the bar too, so the record can't say whether the opening's own
    /// layout was done. That round isn't checked; the rounds whose typing comes after the commit are.
    case unattributable(String)
  }

  /// The opening `session`'s first commit, waited for (up to 1 s, a run-loop turn between looks): the keys can all be
  /// handled before the commit's observer runs (`--e2e-delivery=send` delivers them at once, and the bar's text is then
  /// whole at the first look). The first record is the one judged, never a later commit.
  @MainActor
  static func awaitCommandBarFirstCommit(session: UUID, ctx: E2EContext) async -> CommandBarFirstCommit {
    let first = commandBarFirstCommit(session: session)
    guard first == .pending else { return first }
    _ = await ctx.poll(timeout: 1) { commandBarFirstCommit(session: session) != .pending }
    return commandBarFirstCommit(session: session)
  }

  static func keyboardTests(_ s: E2ESuite) {
    let web: Set<E2ERequirement> = [.shellDriver, .commandDriver, .fixtures, .realEngine]

    s.test("typing: each key reaches the page once — Dew tab and Chrome-created tab (plain, login, custom, re-dispatching, beforeinput, IME)",
           timeout: 120, requires: web.union([.foreground])) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let monitor = system.monitor
      _ = try await ctx.probeExtension()
      let url = try ctx.fixture("/keyboard/typing.html")
      let dewTab = await d.e2eCreateTab(url: url, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
      try await ctx.waitUntil("Dew tab displayed", timeout: 10) { ctx.isDisplayed(d, w, dewTab) }
      let dew = try ctx.unwrap(d.e2eBrowser(tabID: dewTab), "Dew tab browser")
      try await ctx.waitForJS(dew, "window.__ready === true && document.documentElement.getAttribute('data-dewprobe') === 'cs-ran'", timeout: 15)

      // A tab Chrome creates itself: the probe extension's chrome.tabs.create (page → content script → service worker).
      let chromeURL = try ctx.fixture("/keyboard/typing.html", ["via": "chrome-tabs-create"])
      let before = Set(d.e2eWorkspaces().flatMap(\.tabs).map(\.id))
      _ = try await ctx.js(dew, "(window.postMessage({type: 'dewprobe-request', what: 'open-tab', url: '\(chromeURL.absoluteString)'}, '*'), true)")
      try await ctx.waitUntil("Chrome-created tab adopted as a Dew tab", timeout: 15) {
        d.e2eWorkspaces().flatMap(\.tabs).contains { !before.contains($0.id) && $0.url?.query?.contains("chrome-tabs-create") == true }
      }
      let chromeTab = try ctx.unwrap(d.e2eWorkspaces().flatMap(\.tabs).first { !before.contains($0.id) && $0.url?.query?.contains("chrome-tabs-create") == true }?.id,
                                     "Chrome-created tab")

      let fields: [(id: String, text: String)] = [("plain", "hello"), ("email", "owner@dashlane.test"), ("area", "two words"),
                                                  ("ce", "editable"), ("custom", "custom"), ("redispatch", "again"),
                                                  ("beforeinput", "editor"), ("controlled", "react")]
      for (label, tabID) in [("Dew tab", dewTab), ("Chrome-created tab", chromeTab)] {
        try await ctx.step("\(label): exact text in every field") {
          await d.e2eSelectTab(id: tabID)
          try await ctx.waitUntil("\(label) displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
          let b = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "\(label) browser")
          try await ctx.waitForJS(b, "window.__ready === true", timeout: 10)
          let dropsBefore = monitor.droppedRedispatches
          for field in fields {
            try await ctx.focusField(field.id, in: b, window: w)
            await ctx.typeKeys(field.text, in: w)
            let value = try await ctx.waitForJS(b, "window.__fieldValue('\(field.id)') === '\(field.text)' || window.__fieldValue('\(field.id)').length >= \(field.text.count * 2) ? window.__fieldValue('\(field.id)') : null", timeout: 5)
            let events = try await ctx.js(b, "window.__typing['\(field.id)']")
            ctx.expectEqual(value.string, field.text, "\(label) #\(field.id): exact text")
            ctx.expectEqual(events["trustedKeydowns"].int, field.text.count, "\(label) #\(field.id): each key reached the page once")
          }
          let drops = monitor.droppedRedispatches - dropsBefore
          ctx.log("\(label): Chromium re-dispatches dropped: \(drops)")
          if tabID == dewTab { ctx.expectEqual(drops, 0, "Dew tabs are never re-dispatched") }
          else { ctx.expect(drops > 0, "the Chrome-created tab's unhandled keys were re-dispatched (and dropped)", "\(drops)") }

          // IME-style input: marked text then a commit, through the page view's NSTextInputClient (as an input method does).
          // Chromium routes IME text to the focused widget only, which needs the window really key: foreground only.
          guard NSApp.isActive && w.isKeyWindow else {
            ctx.log("\(label): IME composition check skipped (needs the app in front)")
            return
          }
          try await ctx.focusField("plain", in: b, window: w)
          _ = try await ctx.js(b, "(document.getElementById('plain').value = '', window.__typing.plain.composition = 0, true)")
          let view = try ctx.unwrap(ctx.pageView(in: b.view) as? NSTextInputClient, "page view (NSTextInputClient)")
          view.setMarkedText("n", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
          view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
          view.insertText("日本", replacementRange: NSRange(location: NSNotFound, length: 0))
          _ = await ctx.poll(timeout: 5) { (try? await ctx.js(b, "window.__fieldValue('plain')").string) == "日本" }
          let ime = try await ctx.js(b, "({ value: window.__fieldValue('plain'), composition: window.__typing.plain.composition, input: window.__typing.plain.input })")
          ctx.expectEqual(ime["value"].string, "日本", "\(label): IME composition committed once")
          ctx.expect((ime["composition"].int ?? 0) > 0, "\(label): the page saw the composition", ime.brief())
        }
      }
    }

    s.test("extension popup: typing into its field is text, not Dew single-key shortcuts; ⌘A ⌘C ⌘X ⌘V ⌘Z ⇧⌘Z edit it", timeout: 150, requires: web.union([.foreground])) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let extensions = try ctx.unwrap(system.extensions, "ExtensionsSystem wired")
      let probe = try await ctx.probeExtension()
      try await ctx.waitUntil("probe in the extensions model", timeout: 10) { extensions.model.info(probe.id) != nil }
      let tabID = await d.e2eCreateTab(url: try ctx.fixture("/keyboard/typing.html"), workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
      let tabsBefore = d.e2eWorkspaces().flatMap(\.tabs).count

      // The popover hanging from its icon (the default) and the popup sent to the side panel.
      for (placement, label) in [(ExtensionsSystem.Placement.anchored, "popover"), (.side, "docked popup")] {
        try await ctx.step("\(label): open it, focus its field") {
          extensions.togglePopup(probe.id, placement: placement)
          try await ctx.waitUntil("\(label) open", timeout: 15) { extensions.popup?.placement == placement && extensions.popup?.handle != nil }
          let popup = try ctx.unwrap(extensions.popup?.handle, "popup browser")
          try await ctx.waitForJS(popup, "!!document.getElementById('q')", timeout: 10)
          try await ctx.focusField("q", in: popup, window: w)
          // Opening the docked popup shows the right panel, and the displayed-tabs refresh that follows (~150 ms) gave the
          // keyboard focus back to the page: typed keys then ran Dew shortcuts on the page (seen with a
          // password manager's popup; the earlier background-mode passes never had a key window, so no refocus happened).
          // The popover holds the sidebar open: the same settling must leave the focus in it.
          let lostFocus = await ctx.poll(timeout: 0.5) {
            !((w.firstResponder as? NSView)?.isDescendant(of: popup.view) ?? false)
          }
          ctx.expect(!lostFocus, "\(label): keeps the keyboard focus once the window settles",
                     w.firstResponder.map { NSStringFromClass(type(of: $0)) } ?? "nil")
          try await ctx.waitUntil("engine reports the popup's field focused", timeout: 5) { popup.state.isEditableFocused }
          let snapshot = system.resolver.snapshot(for: w)
          ctx.expectEqual(snapshot.responder, .extensionPopup, "\(label): keyboard focus is the extension popup")
          ctx.expect(snapshot.editableFocused, "\(label): its field is being edited")
          ctx.expect(system.env.strictMappingState(snapshot) == nil, "\(label): no Dew shortcut mapping while typing in it")
        }

        try await ctx.step("\(label): type single-key shortcut letters (d = mark as done, t, x…) into it") {
          let popup = try ctx.unwrap(extensions.popup?.handle, "popup browser")
          let lastCommand = system.env.lastExecutedCommandID
          await ctx.typeKeys("dtxz", in: w)
          if extensions.popup?.handle !== popup || !((w.firstResponder as? NSView)?.isDescendant(of: popup.view) ?? false) {
            ctx.log("after typing: popup open \(extensions.popup?.handle === popup), first responder \(w.firstResponder.map { NSStringFromClass(type(of: $0)) } ?? "nil"), last command \(system.env.lastExecutedCommandID?.rawValue ?? "nil")")
          }
          let value = try await ctx.waitForJS(popup, "document.getElementById('q').value.length >= 4 ? document.getElementById('q').value : null", timeout: 5)
          ctx.expectEqual(value.string, "dtxz", "\(label): its field got the text")
          ctx.expect(system.env.lastExecutedCommandID == lastCommand, "\(label): no Dew command ran",
                     system.env.lastExecutedCommandID?.rawValue ?? "nil")
          ctx.expectEqual(d.e2eWorkspaces().flatMap(\.tabs).count, tabsBefore, "\(label): no page was closed / opened")
          ctx.capture(w, "popup-typing-\(placement == .side ? "docked" : "popover")")
          // Esc while an input method composes cancels the composition and leaves the popover open (a real Esc: foreground only).
          if placement == .anchored, NSApp.isActive, w.isKeyWindow, let input = ctx.pageView(in: popup.view) as? NSTextInputClient {
            input.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            if input.hasMarkedText() {
              await E2EInput.press(.escape, in: w)
              let closed = await ctx.poll(timeout: 0.3) { extensions.popup?.handle !== popup }
              ctx.expect(!closed, "popover: Esc during a composition leaves it open")
              input.unmarkText()
            } else {
              ctx.log("popover: no marked text after setMarkedText; the Esc-during-composition check was skipped")
            }
          }
        }

        // The page's own browser hands a ⌘ key its field didn't take back to Dew, which sends it on to the Edit menu; the
        // popup's browser has to do the same, or ⌘A / ⌘C / ⌘X / ⌘V / ⌘Z / ⇧⌘Z do nothing in its fields.
        try await ctx.step("\(label): ⌘A ⌘C ⌘X ⌘V ⌘Z ⇧⌘Z edit its field") {
          let popup = try ctx.unwrap(extensions.popup?.handle, "popup browser")
          let savedClipboard = NSPasteboard.general.string(forType: .string)
          defer { if let savedClipboard { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(savedClipboard, forType: .string) } }
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString("before", forType: .string)
          try await ctx.focusField("q", in: popup, window: w)
          _ = try await ctx.js(popup, """
            (window.__keys = [], document.addEventListener('keydown', function (e) {
              window.__keys.push((e.metaKey ? 'meta+' : '') + (e.shiftKey ? 'shift+' : '') + e.key)
            }, true), true)
            """)
          let menuBefore = system.monitor.menuKeyEquivalents
          let lastCommand = system.env.lastExecutedCommandID
          @MainActor func field() async -> String? { try? await ctx.js(popup, "document.getElementById('q').value").string }
          let text = try ctx.unwrap(await field(), "the field's text")

          await E2EInput.press("a", modifiers: .command, in: w)
          let selectedAll = await ctx.poll(timeout: 3) { @MainActor in
            (try? await ctx.js(popup, "(function (q) { return q.selectionStart === 0 && q.selectionEnd === q.value.length && q.value.length > 0 })(document.getElementById('q'))").bool) == true
          }
          ctx.expect(selectedAll, "\(label): ⌘A selected the field's text")
          await E2EInput.press("c", modifiers: .command, in: w)
          let copied = await ctx.poll(timeout: 3) { @MainActor in NSPasteboard.general.string(forType: .string) == text }
          ctx.expect(copied, "\(label): ⌘C copied it", NSPasteboard.general.string(forType: .string) ?? "nil")
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString("before", forType: .string)
          await E2EInput.press("x", modifiers: .command, in: w)
          let cut = await ctx.poll(timeout: 3) { @MainActor in await field() == "" && NSPasteboard.general.string(forType: .string) == text }
          let afterCut = await field() ?? "nil"
          ctx.expect(cut, "\(label): ⌘X cut it", "field \(afterCut), clipboard \(NSPasteboard.general.string(forType: .string) ?? "nil")")
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString("pasted", forType: .string)
          await E2EInput.press("v", modifiers: .command, in: w)
          let pasted = await ctx.poll(timeout: 3) { @MainActor in await field() == "pasted" }
          let afterPaste = await field() ?? "nil"
          ctx.expect(pasted, "\(label): ⌘V pasted into it", afterPaste)
          await E2EInput.press("z", modifiers: .command, in: w)
          let undone = await ctx.poll(timeout: 3) { @MainActor in await field() == "" }
          let afterUndo = await field() ?? "nil"
          ctx.expect(undone, "\(label): ⌘Z undid the paste", afterUndo)
          await E2EInput.press("z", modifiers: [.command, .shift], in: w)
          let redone = await ctx.poll(timeout: 3) { @MainActor in await field() == "pasted" }
          let afterRedo = await field() ?? "nil"
          ctx.expect(redone, "\(label): ⇧⌘Z redid it", afterRedo)

          ctx.expect(system.env.lastExecutedCommandID == lastCommand, "\(label): no Dew command ran",
                     system.env.lastExecutedCommandID?.rawValue ?? "nil")
          ctx.expect(extensions.popup?.handle === popup, "\(label): the popup stayed open")
          ctx.expect((w.firstResponder as? NSView)?.isDescendant(of: popup.view) ?? false, "\(label): the popup kept the keyboard",
                     w.firstResponder.map { NSStringFromClass(type(of: $0)) } ?? "nil")
          let keys = (try? await ctx.js(popup, "JSON.stringify(window.__keys || [])").string) ?? "?"
          ctx.log("\(label): keys the popup's page saw \(keys); Edit-menu key equivalents sent \(system.monitor.menuKeyEquivalents - menuBefore); first responder \(w.firstResponder.map { NSStringFromClass(type(of: $0)) } ?? "nil")")
        }

        try await ctx.step("\(label): close it") {
          extensions.closePopup(returnToManager: false)
          try await ctx.waitUntil("\(label) closed", timeout: 5) { extensions.popup == nil }
        }
      }
    }

    // Chrome's popup: the page has Esc first and the popup closes when it passes on it; a key that moves the keyboard to
    // the window (⌘L to the address, ⌘F to the find bar) leaves it open, as Brave's does; Chrome's reserved keys (⌘T…) run
    // before its page, docked too, which can't keep them. The centered popup, a modal, runs nothing behind it.
    s.test("extension popup: Esc goes to its page first; ⌘L and ⌘F leave it open; ⌘T runs before its page; a centered one keeps to the Edit menu",
           timeout: 120, requires: web.union([.foreground])) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let extensions = try ctx.unwrap(system.extensions, "ExtensionsSystem wired")
      let probe = try await ctx.probeExtension()
      try await ctx.waitUntil("probe in the extensions model", timeout: 10) { extensions.model.info(probe.id) != nil }
      let tabID = await d.e2eCreateTab(url: try ctx.fixture("/keyboard/typing.html"), workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
      @MainActor func backToThePage() async throws {
        if system.env.modals.modal != nil { system.env.modals.dismiss() }
        await d.e2eSelectTab(id: tabID)
        try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
      }

      /// The popup open at `placement`, its field focused, its page counting the keys it sees (`window.__keys`) and
      /// canceling those `cancel` names.
      @MainActor func openPopup(_ placement: ExtensionsSystem.Placement = .anchored, cancel: String) async throws -> any BrowserHandle {
        if extensions.popup == nil { extensions.togglePopup(probe.id, placement: placement) }
        try await ctx.waitUntil("popup open", timeout: 15) { extensions.popup?.placement == placement && extensions.popup?.handle != nil }
        let popup = try ctx.unwrap(extensions.popup?.handle, "popup browser")
        try await ctx.waitForJS(popup, "!!document.getElementById('q')", timeout: 10)
        try await ctx.focusField("q", in: popup, window: w)
        _ = try await ctx.js(popup, """
          (window.__keys = [], window.__cancel = \(cancel), document.addEventListener('keydown', function (e) {
            var key = (e.metaKey ? 'meta+' : '') + e.key
            window.__keys.push(key)
            if (window.__cancel.indexOf(key) >= 0) { window.__cancel.splice(window.__cancel.indexOf(key), 1); e.preventDefault() }
          }, true), true)
          """)
        try await ctx.waitUntil("engine reports the popup's field focused", timeout: 5) { popup.state.isEditableFocused }
        return popup
      }

      try await ctx.step("Esc: its page's first; the popover closes when the page passes on it") {
        let popup = try await openPopup(cancel: "['Escape']")
        await E2EInput.press(.escape, in: w)
        try await ctx.waitForJS(popup, "JSON.stringify(window.__keys) === '[\"Escape\"]'", timeout: 3)
        let closed = await ctx.poll(timeout: 0.5) { extensions.popup?.handle !== popup }
        ctx.expect(!closed, "an Esc the page took leaves the popover open")
        let keys = (try? await ctx.js(popup, "JSON.stringify(window.__keys)").string) ?? "?"
        ctx.expectEqual(keys, "[\"Escape\"]", "the page saw that Esc")
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("an Esc the page passed on closes the popover", timeout: 3) { extensions.popup == nil }
      }

      // A shortcut that takes the keyboard out of the popover leaves it open: Esc is then the address editor's or the find
      // bar's, and the popover stays; the next Esc, on the page under it, closes it.
      try await ctx.step("⌘L: the address editor takes the keyboard, the popover stays; Esc closes the editor, not the popover; a second Esc does") {
        let popup = try await openPopup(cancel: "[]")
        await E2EInput.press("l", modifiers: .command, in: w)
        try await ctx.waitUntil("the address editor opens", timeout: 3) { system.env.modals.modal?.isLazySearch == true }
        ctx.expectEqual(system.env.lastExecutedCommandID, .editActivePageLink, "⌘L ran its command")
        try await ctx.waitUntil("the address editor has the keyboard", timeout: 3) {
          if case .textField = system.resolver.snapshot(for: w).responder { return true }
          return false
        }
        ctx.expect(extensions.popup?.handle === popup, "the popover stayed open")
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("Esc closes the address editor", timeout: 3) { system.env.modals.modal == nil }
        _ = await ctx.poll(timeout: 0.3) { extensions.popup?.handle !== popup }
        ctx.expect(extensions.popup?.handle === popup, "the popover stayed open after that Esc")
        // The address editor gives the keyboard back to the page under the popover too: the next Esc is the popover's.
        ctx.expectEqual(system.resolver.snapshot(for: w).responder, .webContent(.primary), "the page has the keyboard after the address editor closed")
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("a second Esc closes the popover", timeout: 3) { extensions.popup == nil }
        try await backToThePage()
      }

      try await ctx.step("⌘F: the find bar takes the keyboard, the popover stays; Esc closes the find bar, not the popover; a second Esc does") {
        let popup = try await openPopup(cancel: "[]")
        await E2EInput.press("f", modifiers: .command, in: w)
        try await ctx.waitUntil("the find field has the keyboard", timeout: 3) { system.resolver.snapshot(for: w).responder == .findField }
        _ = await ctx.poll(timeout: 0.3) { extensions.popup?.handle !== popup }
        ctx.expect(extensions.popup?.handle === popup, "the popover stayed open")
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("Esc closes the find bar", timeout: 3) { system.resolver.snapshot(for: w).responder != .findField }
        _ = await ctx.poll(timeout: 0.3) { extensions.popup?.handle !== popup }
        ctx.expect(extensions.popup?.handle === popup, "the popover stayed open after that Esc")
        // The find bar gives the keyboard back to the page under the popover as it closes: the next Esc is the popover's.
        ctx.expectEqual(system.resolver.snapshot(for: w).responder, .webContent(.primary), "the page has the keyboard after the find bar closed")
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("a second Esc closes the popover", timeout: 3) { extensions.popup == nil }
        try await backToThePage()
      }

      for (placement, label) in [(ExtensionsSystem.Placement.anchored, "popover"), (.side, "docked popup")] {
        try await ctx.step("\(label): ⌘T runs before its page, which can't keep it") {
          _ = try await openPopup(placement, cancel: "['meta+t']")
          let tabs = d.e2eWorkspaces().flatMap(\.tabs).count
          await E2EInput.press("t", modifiers: .command, in: w)
          try await ctx.waitUntil("a new page opened though the popup's page canceled ⌘T", timeout: 3) {
            d.e2eWorkspaces().flatMap(\.tabs).count == tabs + 1
          }
          ctx.expectEqual(system.env.lastExecutedCommandID, .newPage, "\(label): ⌘T ran New Page")
          try await ctx.waitUntil("\(label) closed with the page change", timeout: 3) { extensions.popup == nil }
          try await backToThePage()
        }
      }

      // The centered popup is its window's modal: a key its page passed on reaches the Edit menu's own items only, never a
      // Dew shortcut acting on the page behind it.
      try await ctx.step("centered popup: ⌘W runs nothing behind it; ⌘A still selects its field") {
        let popup = try await openPopup(.center, cancel: "[]")
        await ctx.typeKeys("ab", in: w)
        let tabs = d.e2eWorkspaces().flatMap(\.tabs).count
        let lastCommand = system.env.lastExecutedCommandID
        let menuBefore = system.monitor.menuKeyEquivalents
        await E2EInput.press("w", modifiers: .command, in: w)
        _ = await ctx.poll(timeout: 0.5) {
          d.e2eWorkspaces().flatMap(\.tabs).count != tabs ||
            system.env.lastExecutedCommandID != lastCommand ||
            extensions.popup?.handle !== popup
        }
        ctx.expectEqual(d.e2eWorkspaces().flatMap(\.tabs).count, tabs, "no page was closed")
        ctx.expect(system.env.lastExecutedCommandID == lastCommand, "no Dew command ran", system.env.lastExecutedCommandID?.rawValue ?? "nil")
        ctx.expect(extensions.popup?.handle === popup, "the centered popup stayed open")
        await E2EInput.press("a", modifiers: .command, in: w)
        let selectedAll = await ctx.poll(timeout: 3) { @MainActor in
          (try? await ctx.js(popup, "(function (q) { return q.selectionStart === 0 && q.selectionEnd === q.value.length && q.value.length > 0 })(document.getElementById('q'))").bool) == true
        }
        ctx.expect(selectedAll, "⌘A selected the field's text")
        let keys = (try? await ctx.js(popup, "JSON.stringify(window.__keys)").string) ?? "?"
        let value = (try? await ctx.js(popup, "document.getElementById('q').value").string) ?? "?"
        ctx.log("centered popup: keys its page saw \(keys); field \(value); Edit-menu key equivalents \(system.monitor.menuKeyEquivalents - menuBefore); modal \(system.env.modals.modal.map { String(describing: $0) } ?? "none"); first responder \(w.firstResponder.map { NSStringFromClass(type(of: $0)) } ?? "nil")")
        extensions.closePopup()
        try await ctx.waitUntil("centered popup closed", timeout: 5) { extensions.popup == nil }
      }
    }

    // Found after the re-dispatch fix: ⌘C / ⌘V did nothing in a page's field (Chromium hands a ⌘ key the page
    // didn't handle back to the app so the Edit menu can run it; that re-dispatch was dropped), while a typed ">" / "<"
    // ran ⇧> / ⇧< "Make / Remove subpage" (Chromium reports a typed character's key-down as unhandled).
    s.test("typing: ⌘A / ⌘C / ⌘V / ⌘Z edit a page's field, and typed > / < stay text", timeout: 90, requires: web.union([.foreground])) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let workspace = d.e2eCurrentWorkspaceID()
      _ = await d.e2eCreateTab(url: try ctx.fixture("/keyboard/typing.html", ["n": "above"]), workspaceID: workspace, parentID: nil, select: false)
      let tabID = await d.e2eCreateTab(url: try ctx.fixture("/keyboard/typing.html"), workspaceID: workspace, parentID: nil, select: true)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
      let b = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "browser")
      try await ctx.waitForJS(b, "window.__ready === true", timeout: 15)
      // The test uses the clipboard: put the user's text back afterwards.
      let savedClipboard = NSPasteboard.general.string(forType: .string)
      defer { if let savedClipboard { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(savedClipboard, forType: .string) } }

      try await ctx.step("> and < typed into a field are text, the page stays top level") {
        let lastCommand = system.env.lastExecutedCommandID
        try await ctx.focusField("plain", in: b, window: w)
        await ctx.typeKeys("a>b<c", in: w)
        let value = try await ctx.waitForJS(b, "window.__fieldValue('plain').length >= 5 ? window.__fieldValue('plain') : null", timeout: 5)
        ctx.expectEqual(value.string, "a>b<c", "the field got the text")
        ctx.expect(ctx.tab(d, tabID)?.parentID == nil, "the page wasn't made a subpage")
        ctx.expect(system.env.lastExecutedCommandID == lastCommand, "no Dew command ran", system.env.lastExecutedCommandID?.rawValue ?? "nil")
        ctx.expect(system.env.modals.modal == nil, "no shortcut prompt")
      }

      try await ctx.step("⌘A ⌘C in one field, ⌘V in another, ⌘Z undoes the paste") {
        let menuBefore = system.monitor.menuKeyEquivalents
        try await ctx.focusField("plain", in: b, window: w)
        await E2EInput.press("a", modifiers: .command, in: w)
        await E2EInput.press("c", modifiers: .command, in: w)
        try await ctx.waitUntil("⌘C copied the field's text", timeout: 3) { NSPasteboard.general.string(forType: .string) == "a>b<c" }
        try await ctx.focusField("area", in: b, window: w)
        await E2EInput.press("v", modifiers: .command, in: w)
        let pasted = try await ctx.waitForJS(b, "window.__fieldValue('area').length ? window.__fieldValue('area') : null", timeout: 5)
        ctx.expectEqual(pasted.string, "a>b<c", "⌘V pasted into the other field")
        await E2EInput.press("z", modifiers: .command, in: w)
        let undone = try await ctx.waitForJS(b, "window.__fieldValue('area') === '' ? 'empty' : null", timeout: 5)
        ctx.expectEqual(undone.string, "empty", "⌘Z undid the paste (not Dew's undo)")
        ctx.log("Edit-menu key equivalents via Chromium's re-dispatch: \(system.monitor.menuKeyEquivalents - menuBefore)")
      }
    }

    // Classic shortcuts follow Chrome's order against the page: Chrome's reserved ones (new page, done,
    // next / previous page…) run before the page, which never gets them, also while one of its fields is typed in; the
    // others (⌘L, zoom…) go to the page first. The page here keeps every one of them for itself (preventDefault).
    // A page keeping a Dew shortcut that Dew would run after it: a quick second press says so and offers the command.
    // Command line is ⇧⌘K under "Always the website" (⌘K is the page's there), ⌘K under Dew (not in Focus).
    s.test("page kept shortcut: ⇧⌘K (Always the website) and ⌘K twice on a page that cancels them name the site, with \"Hold fn\" where fn puts Dew first",
           timeout: 60, requires: web.union([.foreground])) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let saved = system.env.settings.settings
      let savedScheme = app.colorScheme
      let savedToday = system.pipeline.today
      defer {
        system.env.settings.settings = saved; system.env.shortcuts.rebuild(); app.colorScheme = savedScheme; system.pipeline.today = savedToday
      }
      // Once a day for the same site and shortcut: each step is a new day.
      var day = 0
      @MainActor func nextDay() { day += 1; let today = "e2e-day-\(day)"; system.pipeline.today = { today } }
      system.env.setShortcutPreference(.preferWebsite)
      let workspace = d.e2eCurrentWorkspaceID()
      let tabID = await d.e2eCreateTab(url: try ctx.fixture("/keys/", ["consume": "meta+k,meta+shift+k"]), workspaceID: workspace, parentID: nil,
                                       select: true)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
      let b = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "browser")
      try await ctx.waitForJS(b, "window.__ready === true", timeout: 15)
      _ = try await ctx.js(b, "(document.activeElement && document.activeElement.blur(), true)")
      @MainActor func toast(_ glyphs: String) -> Toast? { app.toasts.visibleToasts.first { $0.title.hasSuffix(" is using \(glyphs)") } }
      // "Hold fn" only where holding it runs the shortcut before the page: not a layer-behind key (unit tests check each kind).
      let commandK = try ctx.unwrap(system.env.shortcuts.mapping(for: .app).pairs.first { $0.shortcut == Shortcut("k", [.command, .shift]) },
                                    "⇧⌘K")
      let expectsHold = !(system.env.isLayerBehind(commandK.id) || commandK.shortcut.layerBehind)

      for scheme in [ColorSchemeSetting.light, .dark] {
        try await ctx.step("⇧⌘K twice quickly (\(scheme.rawValue)): the page keeps it; \"<site> is using ⇧⌘K\"") {
          app.colorScheme = scheme
          nextDay()
          app.toasts.dismiss(id: "pageKeptShortcut")
          try await UISuites().waitAppearance(ctx, in: w, dark: scheme == .dark)
          await E2EInput.press("k", modifiers: [.command, .shift], in: w)
          await E2EInput.press("k", modifiers: [.command, .shift], in: w)
          try await ctx.waitUntil("the toast", timeout: 3) { toast("⇧⌘K") != nil }
          let shown = try ctx.unwrap(toast("⇧⌘K"), "toast")
          ctx.expectEqual(shown.title, "127.0.0.1 is using ⇧⌘K", "the site and the key")
          ctx.expect(shown.action == nil, "no button")
          ctx.expectEqual(shown.keysLabel, expectsHold ? "Hold" : nil, "the override key's chip only where holding it puts Dew first")
          ctx.expect(system.env.modals.modal == nil, "the page kept it: no command bar")
          let keys = try await ctx.js(b, "(window.__result.keyLog || []).filter(function (e) { return e.type === 'keydown' && e.combo === 'meta+shift+k' }).length")
          ctx.expect((keys.int ?? 0) >= 2, "the page got both ⇧⌘K", "\(keys)")
          try await UISuites().windowAtRest(ctx, "page-kept-shortcut toast at rest", in: w)
          ctx.capture(w, "page-kept-shortcut-\(scheme.rawValue)")
        }
      }

      try await ctx.step("typing in the page's field, under Dew (not in Focus): ⌘K twice, the page keeps it; the toast too") {
        system.env.settings.settings.shortcutPreference = .preferWebsiteInFocusMode
        nextDay()
        app.toasts.dismiss(id: "pageKeptShortcut")
        try await ctx.focusField("field", in: b, window: w)
        await E2EInput.press("k", modifiers: .command, in: w)
        await E2EInput.press("k", modifiers: .command, in: w)
        try await ctx.waitUntil("the toast", timeout: 3) { toast("⌘K") != nil }
        ctx.expectEqual(toast("⌘K")?.title, "127.0.0.1 is using ⌘K", "the site and the key")
        ctx.expectEqual(toast("⌘K")?.keysLabel, expectsHold ? "Hold" : nil, "the override key's chip, in a field too")
        ctx.expect(system.env.modals.modal == nil, "the page kept it: no command bar")
        try await UISuites().windowAtRest(ctx, "page-kept-shortcut field toast at rest", in: w)
        ctx.capture(w, "page-kept-shortcut-field")
        _ = try await ctx.js(b, "(document.activeElement.blur(), true)")
        system.env.setShortcutPreference(.preferWebsite)
      }

      await d.e2eCloseTab(id: tabID)
    }

    // A site opening its own palette on ⌘K without canceling the key (app.useautumn.com: react-hotkeys-hook's default):
    // Chromium hands the key back as unhandled. Under "Always the website" ⌘K stays the site's, and Command line is ⇧⌘K,
    // its menu item too; under Dew (not in Focus) ⌘K is Command line, before the page, as before.
    s.test("site ⌘K: a page using ⌘K without canceling it keeps it under Always the website; Command line is ⇧⌘K there",
           timeout: 60, requires: web.union([.foreground])) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let saved = system.env.settings.settings
      defer { system.env.modals.dismiss(); system.env.settings.settings = saved; system.env.shortcuts.rebuild() }
      system.env.setShortcutPreference(.preferWebsite)
      let workspace = d.e2eCurrentWorkspaceID()
      // Nothing canceled: every key the page gets goes back to Dew as unhandled.
      let tabID = await d.e2eCreateTab(url: try ctx.fixture("/keys/", ["consume": "none"]), workspaceID: workspace, parentID: nil, select: true)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
      let b = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "browser")
      try await ctx.waitForJS(b, "window.__ready === true", timeout: 15)
      _ = try await ctx.js(b, "(document.activeElement && document.activeElement.blur(), true)")
      @MainActor func commandLineShown() -> Bool { system.env.modals.modal == .lazySearch(LazySearchRequest(filter: .command)) }
      func pageGot(_ combo: String) -> String {
        "(window.__result.keyLog || []).filter(function (e) { return e.type === 'keydown' && e.combo === '\(combo)' && !e.consumed }).length"
      }
      let commandsMenu = system.env.menuBarModel().menus.first { $0.title == "Commands" }?.items.first
      ctx.expectEqual(commandsMenu?.shortcut, Shortcut("k", [.command, .shift]), "the menu's Command Line key leaves ⌘K to the page")

      try await ctx.step("Always the website: ⌘K reaches the site, not canceled, and Command line doesn't open over it") {
        await E2EInput.press("k", modifiers: .command, in: w)
        try await ctx.waitForJS(b, "\(pageGot("meta+k")) >= 1", timeout: 3)
        // The page's answer (not handled) comes back to Dew right after: soak past any delayed command-bar open.
        _ = await ctx.poll(timeout: 0.6) { system.env.modals.modal != nil }
        ctx.expect(system.env.modals.modal == nil, "no Command line", "\(String(describing: system.env.modals.modal))")
        ctx.capture(w, "site-cmdk-website-first-cmdk")
      }

      try await ctx.step("Always the website, typing in the page's field: ⌘K is the site's there too (the menu's key isn't ⌘K)") {
        try await ctx.focusField("field", in: b, window: w)
        let before = try await ctx.js(b, pageGot("meta+k")).int ?? 0
        await E2EInput.press("k", modifiers: .command, in: w)
        try await ctx.waitForJS(b, "\(pageGot("meta+k")) >= \(before + 1)", timeout: 3)
        _ = await ctx.poll(timeout: 0.6) { system.env.modals.modal != nil }
        ctx.expect(system.env.modals.modal == nil, "no Command line", "\(String(describing: system.env.modals.modal))")
        _ = try await ctx.js(b, "(document.activeElement.blur(), true)")
      }

      try await ctx.step("Always the website: ⇧⌘K the page passed on opens Command line") {
        await E2EInput.press("k", modifiers: [.command, .shift], in: w)
        try await ctx.waitForJS(b, "\(pageGot("meta+shift+k")) >= 1", timeout: 3)
        try await ctx.waitUntil("Command line", timeout: 3) { commandLineShown() }
        try await UISuites().windowAtRest(ctx, "Command line at rest", in: w)
        ctx.capture(w, "site-cmdk-website-first-shift-cmdk")
        system.env.modals.dismiss()
        try await ctx.waitUntil("closed", timeout: 3) { system.env.modals.modal == nil }
      }

      try await ctx.step("Dew (not in Focus): ⌘K is Command line, before the page") {
        system.env.setShortcutPreference(.preferWebsiteInFocusMode)
        let before = try await ctx.js(b, pageGot("meta+k")).int ?? 0
        await E2EInput.press("k", modifiers: .command, in: w)
        try await ctx.waitUntil("Command line", timeout: 3) { commandLineShown() }
        let after = try await ctx.js(b, pageGot("meta+k")).int ?? 0
        ctx.expectEqual(after, before, "Dew had it first: the page didn't get it")
        ctx.expectEqual(system.env.menuBarModel().menus.first { $0.title == "Commands" }?.items.first?.shortcut, Shortcut("k", .command),
                        "the menu's key is ⌘K again")
        system.env.modals.dismiss()
      }

      await d.e2eCloseTab(id: tabID)
    }

    // The override key held gives Dew the key, where the page would have had it (its field) and where Dew has it anyway
    // (⌃Space on a page, say: with Dew in front it's Dew's, not the site's). Real key events with ⌃ held, through the
    // monitor; the page counts the keys it gets.
    s.test("override key: ⌃ held, Space is Lazy Search on a page and in its field and J the next page; the page gets neither",
           timeout: 60, requires: web) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let saved = system.env.settings.settings
      defer { system.env.settings.settings = saved; system.env.shortcuts.rebuild(); system.env.setOverrideMode(false) }
      system.env.setMappingMode(.modern)
      system.env.settings.settings.enableSingleKeyShortcuts = true
      system.env.settings.settings.shortcutPreference = .preferWebsiteInFocusMode
      system.env.settings.settings.overrideModifier = .control
      system.env.shortcuts.rebuild()
      // A page on each side of it, wherever new pages go: J has a next page.
      let workspace = d.e2eCurrentWorkspaceID()
      let before = await d.e2eCreateTab(url: try ctx.fixture("/keyboard/typing.html", ["n": "before"]), workspaceID: workspace, parentID: nil, select: false)
      let tabID = await d.e2eCreateTab(url: try ctx.fixture("/keys/", ["consume": "none"]), workspaceID: workspace, parentID: nil, select: true)
      let after = await d.e2eCreateTab(url: try ctx.fixture("/keyboard/typing.html", ["n": "after"]), workspaceID: workspace, parentID: nil, select: false)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
      let b = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "browser")
      try await ctx.waitForJS(b, "window.__ready === true", timeout: 15)
      // The keys the page saw go down, by key (`KeyboardEvent.code`): ⌃ itself is its to see, Space and J aren't.
      @MainActor func pageKeys() async throws -> [String] {
        let log = try await ctx.js(b, "(window.__result.keyLog || []).filter(function (e) { return e.type === 'keydown' }).map(function (e) { return e.code })")
        return log.array?.compactMap(\.string) ?? []
      }
      @MainActor func lazySearchOpensAndCloses(_ place: String) async throws {
        await E2EInput.press(.space, modifiers: .control, in: w)
        try await ctx.waitUntil("\(place): Lazy Search", timeout: 3) { system.env.modals.modal?.isLazySearch == true }
        ctx.expectEqual(system.env.lastExecutedCommandID, .lazySearch, "\(place): Space's command")
        try await ctx.waitUntil("\(place): ⌃ let go", timeout: 2) { !system.env.keyboard.overrideMode }
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("\(place): Lazy Search closed", timeout: 3) { system.env.modals.modal == nil }
      }

      try await ctx.step("on the page, no field: ⌃Space is Lazy Search, as Space is; the page gets no Space") {
        _ = try await ctx.js(b, "(document.activeElement && document.activeElement.blur(), true)")
        try await lazySearchOpensAndCloses("on the page")
        let keys = try await pageKeys()
        ctx.expect(!keys.contains("Space"), "the page didn't get Space", keys.joined(separator: " "))
      }

      try await ctx.step("typing in the page's field: ⌃Space is Lazy Search; nothing is typed") {
        try await ctx.focusField("field", in: b, window: w)
        try await lazySearchOpensAndCloses("in the field")
        let keys = try await pageKeys()
        ctx.expect(!keys.contains("Space"), "the page didn't get Space", keys.joined(separator: " "))
      }

      try await ctx.step("typing in the page's field: ⌃J is the next page (it was the ⌃H / J / K / L focus key's)") {
        await d.e2eSelectTab(id: tabID)
        try await ctx.waitUntil("on the page", timeout: 3) { d.e2eActiveTabID() == tabID }
        try await ctx.focusField("field", in: b, window: w)
        await E2EInput.press("j", modifiers: .control, in: w)
        try await ctx.waitUntil("on another page", timeout: 3) { d.e2eActiveTabID() != tabID }
        ctx.expectEqual(system.env.lastExecutedCommandID, .nextPage, "J's command")
        await d.e2eSelectTab(id: tabID)
        try await ctx.waitUntil("back on the page", timeout: 3) { d.e2eActiveTabID() == tabID }
        let keys = try await pageKeys()
        ctx.expect(!keys.contains("KeyJ"), "the page didn't get J", keys.joined(separator: " "))
        let typed = try await ctx.js(b, "document.getElementById('field').value")
        ctx.expectEqual(typed.string, "", "nothing typed in the field")
      }

      for id in [before, tabID, after] { await d.e2eCloseTab(id: id) }
    }

    // Save page: ⌘S goes to the page first, so a site that saves on ⌘S keeps it
    // and one that doesn't gets Save page; `b` typed in a page's field is text, not Save page.
    s.test("Save page: ⌘S stays with a page that keeps it, saves one that doesn't; b in a page's field is text",
           timeout: 90, requires: web.union([.foreground])) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let library = app.library
      let saved = system.env.settings.settings
      defer { system.env.settings.settings = saved; system.env.shortcuts.rebuild() }
      system.env.setShortcutPreference(.preferDew)
      let workspace = d.e2eCurrentWorkspaceID()

      let keeperURL = try ctx.fixture("/keys/", ["consume": "meta+s", "n": "keeper"])
      let keeper = await d.e2eCreateTab(url: keeperURL, workspaceID: workspace, parentID: nil, select: true)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, keeper) }
      let kb = try ctx.unwrap(d.e2eBrowser(tabID: keeper), "browser")
      try await ctx.waitForJS(kb, "window.__ready === true", timeout: 15)
      library.removeFromShelves(url: keeperURL)
      // ⌘S goes to the page first only while the page has the keyboard: a new page gets it a moment after it's ready, and
      // a ⌘S before that is Dew's (Save page), as it should be.
      @MainActor func pageHasKeys(_ b: any BrowserHandle) async throws {
        try await ctx.waitUntil("the page has the keyboard", timeout: 3) { (w.firstResponder as? NSView)?.isDescendant(of: b.view) == true }
      }
      try await ctx.step("⌘S on a page that keeps ⌘S: the page has it, nothing is saved") {
        _ = try await ctx.js(kb, "(document.activeElement && document.activeElement.blur(), true)")
        try await pageHasKeys(kb)
        await E2EInput.press("s", modifiers: .command, in: w)
        try await ctx.waitForJS(kb, "(window.__result.keyLog || []).some(function (e) { return e.type === 'keydown' && e.combo === 'meta+s' && e.consumed })",
                                timeout: 3)
        _ = await ctx.poll(timeout: 0.5) { library.isShelved(keeperURL) || system.env.modals.modal != nil }
        ctx.expect(!library.isShelved(keeperURL), "not saved: the page kept ⌘S")
        ctx.expect(system.env.modals.modal == nil, "no picker either")
      }
      await d.e2eCloseTab(id: keeper)

      let plainURL = try ctx.fixture("/keys/", ["consume": "meta+shift+p", "n": "plain"])
      let plain = await d.e2eCreateTab(url: plainURL, workspaceID: workspace, parentID: nil, select: true)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, plain) }
      let pb = try ctx.unwrap(d.e2eBrowser(tabID: plain), "browser")
      try await ctx.waitForJS(pb, "window.__ready === true", timeout: 15)
      library.removeFromShelves(url: plainURL)
      try await ctx.step("⌘S on a page that doesn't keep it: Save page puts it in Unsorted") {
        _ = try await ctx.js(pb, "(document.activeElement && document.activeElement.blur(), true)")
        try await pageHasKeys(pb)
        await E2EInput.press("s", modifiers: .command, in: w)
        try await ctx.waitUntil("saved to Unsorted", timeout: 3) { library.unsortedPages.contains { $0.url.map(ShelfItem.addressKey) == ShelfItem.addressKey(plainURL) } }
        ctx.capture(w, "save-page-command-s")
      }
      try await ctx.step("b typed in the page's field is text: no Save page, no picker") {
        let before = library.shelfItems.count
        try await ctx.focusField("field", in: pb, window: w)
        await E2EInput.press("b", in: w)
        try await ctx.waitForJS(pb, "document.getElementById('field').value === 'b'", timeout: 3)
        ctx.expect(system.env.modals.modal == nil, "no shelf picker")
        ctx.expectEqual(library.shelfItems.count, before, "nothing saved")
        _ = try await ctx.js(pb, "(document.activeElement.blur(), true)")
      }
      library.removeFromShelves(url: plainURL)
      await d.e2eCloseTab(id: plain)
    }

    // Single keys on a page, as a timing tool presses them: single-key shortcuts on, two pages
    // opened with the dew tool, `dew focus` and `dew go` to the second, then a plain D (Mark as done) and a plain Z (undo)
    // posted at the HID level, as the probe posts them. D closes the page with one "Marked as done" toast that has
    // Undo, as `dew --json ui state` reports it; Z brings the page back and the toast goes. Nothing clicks the page first:
    // the keyboard is where `dew go` left it. Physical test Macs only (real key events need the posting right).
    s.test("single keys: D on a page marks it done with one Undo toast, Z brings it back (after dew go)",
           timeout: 90, requires: web.union([.foreground])) { ctx in
      let (d, w, foreground) = try await ctx.commandTrackShell()
      guard foreground else { try ctx.skip("needs Dew in front: the keys are real key events") }
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let saved = system.env.settings.settings
      defer { system.env.settings.settings = saved; system.env.shortcuts.rebuild() }
      // The rig's setup: Modern's single keys, or single-key shortcuts on under Classic.
      let (dewArgs, _) = try await UISuites().dewTool(ctx, delegate)
      @MainActor func dew(_ args: String...) async -> UISuites.DewResult { await dewArgs(args) }
      if system.env.shortcuts.mappingMode != .modern && !system.env.settings.settings.enableSingleKeyShortcuts {
        let set = await dew("settings", "set", "single-key-shortcuts", "true")
        ctx.expect(set.status == 0, "dew settings set single-key-shortcuts true", set.stderr)
      }
      @MainActor func json(_ args: String...) async -> JSONValue { JSONValue.parse(Data(await dewArgs(args).stdout.utf8)) }
      @MainActor func toastTitles() async -> [String]? { await json("ui", "state")["toasts"].array?.compactMap(\.string) }
      @MainActor func listed(_ id: String) async -> Bool { (await json("tabs")).array?.contains { $0["id"].string == id } ?? false }
      @MainActor func keys() async -> String {
        let snapshot = system.resolver.snapshot(for: NSApp.keyWindow)
        let focus = await json("ui", "state")["focus"]
        return "key window \(NSApp.keyWindow.map { String(describing: type(of: $0)) } ?? "nil") (main \(NSApp.keyWindow === w)), "
          + "first responder \(NSApp.keyWindow?.firstResponder.map { String(describing: type(of: $0)) } ?? "nil"), "
          + "snapshot \(snapshot.window) \(snapshot.responder) editable \(snapshot.editableFocused), focused area \(app.focusedArea), "
          + "ui state focus \(focus["kind"].string ?? "-")/\(focus["area"].string ?? "-")/\(focus["view"].string ?? "-")"
      }
      /// A key press as a timing tool's probe posts it: at the HID level, to whatever has the keyboard.
      @MainActor func hidPress(_ keyCode: CGKeyCode) async {
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
          E2ERealInput.post(CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: down))
          // Real HID key hold spacing between keyDown and keyUp.
          await ctx.sleep(0.04)
        }
      }

      _ = await dew("focus")
      var ids: [String] = []
      for n in ["single-d-1", "single-d-2"] {
        let url = try ctx.fixture("/tab", ["n": n]).absoluteString
        let opened = await dew("open", url)
        ids.append(try ctx.unwrap((opened.json as? [String: Any])?["id"] as? String, "page \(n)'s id (\(opened.stderr))"))
      }
      let (first, second) = (ids[0], ids[1])
      ctx.onCleanup { await d.e2eCloseTab(id: second); await d.e2eCloseTab(id: first) }
      let secondTab = try ctx.unwrap(UUID(uuidString: second).flatMap(app.findTab), "the second page")
      let went = await dew("go", second)
      ctx.expect(went.status == 0, "dew go", went.stderr)
      try await ctx.waitUntil("the second page displayed", timeout: 10) { ctx.isDisplayed(d, w, second) }
      try await ctx.waitUntil("no toast before the key", timeout: 6) { await toastTitles() == [] }
      try await ctx.env.ensureForeground(w)
      let before = await keys()
      ctx.log("before D: \(before)")

      try await ctx.step("D: the page is marked done, with one Undo toast") {
        let lastCommand = system.env.lastExecutedCommandID
        let pressed = e2eNowNs()
        await hidPress(2)   // kVK_ANSI_D
        let closed = await ctx.poll(timeout: 3) { secondTab.liveState.pendingDeletion || !(app.currentWorkspace?.tabs.contains(secondTab) ?? false) }
        let titles = await toastTitles()
        let after = await keys()
        ctx.log("after D (\((e2eNowNs() - pressed) / 1_000_000) ms): \(after); last command \(system.env.lastExecutedCommandID?.rawValue ?? "nil") (was \(lastCommand?.rawValue ?? "nil")); toasts \(titles ?? [])")
        ctx.expect(closed, "D marked the page done")
        let stillListed = await listed(second)
        ctx.log("dew tabs lists it after D: \(stillListed)")
        ctx.expectEqual(titles, [BrowserActions.markedAsDoneTitle], "one toast in ui state: \"Marked as done\"")
        ctx.expect(app.toasts.visibleToasts.contains { $0.title == BrowserActions.markedAsDoneTitle && $0.action?.title == "Undo" },
                   "with Undo", "\(app.toasts.visibleToasts.map { "\($0.title) [\($0.action?.title ?? "-")]" })")
      }

      try await ctx.step("Z: the page comes back and the toast goes") {
        await hidPress(6)   // kVK_ANSI_Z
        try await ctx.waitUntil("dew tabs lists the page again", timeout: 3) { await listed(second) }
        try await ctx.waitUntil("no toast left in ui state", timeout: 6) { await toastTitles() == [] }
      }
    }

    s.test("classic shortcuts: Chrome's reserved ones run before the page, also while typing; the others go to the page first",
           timeout: 90, requires: web.union([.foreground])) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let savedMode = system.env.settings.settings.shortcutMappingMode
      system.env.setMappingMode(.classic)
      defer { system.env.setMappingMode(savedMode) }
      let workspace = d.e2eCurrentWorkspaceID()
      _ = await d.e2eCreateTab(url: try ctx.fixture("/keyboard/typing.html", ["n": "other"]), workspaceID: workspace, parentID: nil, select: false)
      let consume = "meta+t,meta+w,control+tab,control+shift+tab,meta+l,meta+="
      let tabID = await d.e2eCreateTab(url: try ctx.fixture("/keys/", ["consume": consume]), workspaceID: workspace, parentID: nil, select: true)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
      let b = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "browser")
      try await ctx.waitForJS(b, "window.__ready === true", timeout: 15)
      // The key-downs the page saw (`?consume=` makes it keep them), as "meta+t" style combos.
      @MainActor func pageKeys() async throws -> [String] {
        let log = try await ctx.js(b, "(window.__result.keyLog || []).filter(function (e) { return e.type === 'keydown' }).map(function (e) { return e.combo })")
        return log.array?.compactMap(\.string) ?? []
      }

      // They step through Recent Pages as ⌘Tab does: ⌃Tab to the page used before this one, ⌃⇧Tab to the one used longest
      // ago, which is another test's page when earlier tests in the launch left some. So each goes away from the field's
      // page and a ⌃Tab comes back to it.
      try await ctx.step("⌃⇧Tab / ⌃Tab while typing in the page's field: another page and back; the page never gets them") {
        try await ctx.focusField("field", in: b, window: w)
        await E2EInput.press(.tab, modifiers: [.control, .shift], in: w)
        try await ctx.waitUntil("on another page", timeout: 3) { d.e2eActiveTabID() != tabID }
        await E2EInput.press(.tab, modifiers: .control, in: w)
        try await ctx.waitUntil("back on the page", timeout: 3) { d.e2eActiveTabID() == tabID }
        try await ctx.focusField("field", in: b, window: w)
        await E2EInput.press(.tab, modifiers: .control, in: w)
        try await ctx.waitUntil("on the page used before it", timeout: 3) { d.e2eActiveTabID() != tabID }
        await E2EInput.press(.tab, modifiers: .control, in: w)
        try await ctx.waitUntil("back on the page again", timeout: 3) { d.e2eActiveTabID() == tabID }
        let keys = try await pageKeys()
        ctx.expect(!keys.contains("control+tab") && !keys.contains("control+shift+tab"), "the page didn't get ⌃Tab or ⌃⇧Tab", keys.joined(separator: " "))
      }

      try await ctx.step("⌘L and ⌘= go to the page first: it keeps them, no Lazy Search and no zoom") {
        try await ctx.focusField("field", in: b, window: w)
        await E2EInput.press("l", modifiers: .command, in: w)
        // Out of the field too: Dew mustn't zoom before the page there.
        _ = try await ctx.js(b, "(document.activeElement.blur(), true)")
        try await ctx.waitUntil("field left", timeout: 3) { !b.state.isEditableFocused }
        let zoom = b.state.zoomLevel
        await E2EInput.press("=", modifiers: .command, in: w)
        try await ctx.waitUntil("the page got ⌘L and ⌘=", timeout: 3) {
          let keys = (try? await pageKeys()) ?? []
          return keys.contains("meta+l") && keys.contains("meta+=")
        }
        _ = await ctx.poll(timeout: 0.4) { system.env.modals.modal != nil || b.state.zoomLevel != zoom }
        let keys = try await pageKeys()
        ctx.expect(keys.contains("meta+l") && keys.contains("meta+="), "the page got ⌘L and ⌘=", keys.joined(separator: " "))
        ctx.expect(system.env.modals.modal == nil, "no Lazy Search")
        ctx.expectEqual(b.state.zoomLevel, zoom, "the page wasn't zoomed")
      }

      try await ctx.step("⌘T while typing: a new page; the page never gets it") {
        try await ctx.focusField("field", in: b, window: w)
        await E2EInput.press("t", modifiers: .command, in: w)
        try await ctx.waitUntil("Lazy Search for a new page", timeout: 3) { system.env.lastExecutedCommandID == .newPage && system.env.modals.modal != nil }
        let keys = try await pageKeys()
        ctx.expect(!keys.contains("meta+t"), "the page didn't get ⌘T", keys.joined(separator: " "))
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("Lazy Search closed", timeout: 3) { system.env.modals.modal == nil }
        await d.e2eSelectTab(id: tabID)
        try await ctx.waitUntil("back on the page", timeout: 3) { d.e2eActiveTabID() == tabID }
      }

      // The New Page's own search is its page's field: ⌃Tab and ⌃⇧Tab leave it for another page, as from a page's field.
      try await ctx.step("⌃Tab / ⌃⇧Tab from a New Page's own search field: another page") {
        for modifiers: NSEvent.ModifierFlags in [.control, [.control, .shift]] {
          await E2EInput.press("t", modifiers: .command, in: w)
          try await ctx.waitUntil("\(modifiers): the New Page's own search has the keyboard", timeout: 3) {
            system.env.isEmbeddedNewPageSearch(system.env.modals.modal)
              && (w.firstResponder as? NSTextView).map(CommandBarFieldRegistry.isCommandBarFieldEditor) == true
          }
          let newPage = d.e2eActiveTabID()
          await E2EInput.press(.tab, modifiers: modifiers, in: w)
          try await ctx.waitUntil("\(modifiers): on another page", timeout: 3) { d.e2eActiveTabID() != newPage }
          await d.e2eSelectTab(id: tabID)
          try await ctx.waitUntil("back on the page", timeout: 3) { d.e2eActiveTabID() == tabID }
        }
      }

      try await ctx.step("⌘W while typing: the page is done, although it keeps ⌘W for itself") {
        try await ctx.focusField("field", in: b, window: w)
        await E2EInput.press("w", modifiers: .command, in: w)
        try await ctx.waitUntil("page done", timeout: 3) { ctx.tab(d, tabID) == nil }
      }
    }

    // The typing ring (page card) and "Currently typing" icon (top bar) say single keys type rather than run shortcuts:
    // shown in Modern and in Classic with single keys on, not in Classic with single keys off. Switched while the
    // field stays focused, each way; the focus tracking itself is unchanged.
    s.test("typing ring: shown in Modern and Classic with single keys, hidden in Classic without, switched live",
           timeout: 60, requires: web) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let saved = (mode: system.env.settings.settings.shortcutMappingMode, singleKeys: system.env.settings.settings.enableSingleKeyShortcuts,
                   autoHide: app.preferences.enableAutoHideTopBar)
      defer {
        system.env.setMappingMode(saved.mode)
        system.env.settings.settings.enableSingleKeyShortcuts = saved.singleKeys
        app.preferences.enableAutoHideTopBar = saved.autoHide
      }
      app.preferences.enableAutoHideTopBar = false  // the top bar's icon in the captures
      let tabID = await d.e2eCreateTab(url: try ctx.fixture("/keyboard/typing.html"), workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
      let b = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "browser")
      try await ctx.waitForJS(b, "window.__ready === true", timeout: 15)
      try await ctx.focusField("plain", in: b, window: w)
      try await ctx.waitUntil("the engine reports the field focused", timeout: 4) { b.state.isEditableFocused }

      let states: [(name: String, mode: ShortcutMappingMode, singleKeys: Bool, shows: Bool)] = [
        ("modern", .modern, true, true),
        ("classic-single-keys", .classic, true, true),
        ("classic-no-single-keys", .classic, false, false),
        ("modern-again", .modern, true, true),
        ("classic-no-single-keys-again", .classic, false, false),
        ("classic-single-keys-on-again", .classic, true, true),
      ]
      for state in states {
        if system.env.settings.settings.shortcutMappingMode != state.mode { system.env.setMappingMode(state.mode) }
        system.env.settings.settings.enableSingleKeyShortcuts = state.singleKeys
        _ = await ctx.poll(timeout: 0.6) { !b.state.isEditableFocused }
        try await UISuites().windowAtRest(ctx, "typing ring \(state.name) at rest", in: w)
        ctx.expectEqual(app.showsTypingIndicator, state.shows, "\(state.name): ring and typing icon \(state.shows ? "shown" : "hidden")")
        ctx.expect(b.state.isEditableFocused, "\(state.name): the field is still focused (tracking unchanged)")
        ctx.capture(w, "typing-ring-\(state.name)")
      }
    }

    // The typing look eases in on its spring only after the person's own key, click or scroll: a field the page focuses
    // by script gets the ring at once, with no spring (a spring redraws the window every frame beside the page's own:
    // about 1.3 Speedometer points on the M4). The ring itself shows either way. Two tests: the page's own focus changes
    // need no real input (they run in background mode); the person's click does.
    s.test("typing ring: a field focused or blurred by the page's script shows or hides it at once, with no spring",
           timeout: 60, requires: web) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tabID = await d.e2eCreateTab(url: try ctx.fixture("/keyboard/typing.html"), workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
      let b = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "browser")
      try await ctx.waitForJS(b, "window.__ready === true", timeout: 15)
      guard app.showsTypingIndicator else { try ctx.skip("the typing ring is off in this mapping") }
      // Real-timer wait past PeekCardEdgesView.lookSpringAfterInput so prior input does not trigger a spring.
      await ctx.sleep(Double(PeekCardEdgesView.lookSpringAfterInput) + 0.3)
      let before = PeekCardEdgesView.lookSpringsStarted
      let pulsesBefore = TypingHaloView.pulsesStarted
      let ring = TypingLook.current == .ring
      ctx.expectEqual(PeekCardEdgesView.lastOutlineWidth, 1, "the outline at rest (1 pt) before the focus")
      try await ctx.focusField("plain", in: b, window: w)  // by script: no key or click
      try await ctx.waitUntil("the engine reports the field focused", timeout: 4) { b.state.isEditableFocused }
      try await ctx.waitUntil("typing state follows script-focused field", timeout: 3) {
        app.isEditableFocused && PeekCardEdgesView.lastOutlineWidth == (ring ? 2 : 1)
      }
      _ = await ctx.poll(timeout: 0.3) {
        PeekCardEdgesView.lookSpringsStarted != before || TypingHaloView.pulsesStarted != pulsesBefore
      }
      try await UISuites().windowAtRest(ctx, "typing ring script focus at rest", in: w)
      ctx.expect(app.isEditableFocused, "the typing state follows the script-focused field")
      // The ring (`DEW_TYPING_LOOK=ring`) at once; the halo and none keep the outline at rest.
      ctx.expectEqual(PeekCardEdgesView.lastOutlineWidth, ring ? 2 : 1, "the outline \(ring ? "in its typing look (2 pt) at once" : "kept at rest (1 pt): no ring")")
      ctx.expectEqual(PeekCardEdgesView.lookSpringsStarted - before, 0, "no spring for a focus change made by the page")
      ctx.expectEqual(TypingHaloView.pulsesStarted - pulsesBefore, 0, "no halo pulse for a focus change made by the page")
      ctx.capture(w, "typing-ring-script-focus")
      _ = try await ctx.js(b, "(document.activeElement && document.activeElement.blur(), true)")
      try await ctx.waitUntil("the field lost the focus", timeout: 4) { !b.state.isEditableFocused }
      try await ctx.waitUntil("the outline back to 1 pt at once", timeout: 2) { PeekCardEdgesView.lastOutlineWidth == 1 }
      ctx.expectEqual(PeekCardEdgesView.lookSpringsStarted - before, 0, "no spring for the page's blur either")
      ctx.expectEqual(TypingHaloView.pulsesStarted - pulsesBefore, 0, "no halo pulse for the page's blur either")
    }

    s.test("typing ring: a field the person clicks into eases it in on its spring",
           timeout: 60, requires: web) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tabID = await d.e2eCreateTab(url: try ctx.fixture("/keyboard/typing.html"), workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
      let b = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "browser")
      try await ctx.waitForJS(b, "window.__ready === true", timeout: 15)
      guard app.showsTypingIndicator else { try ctx.skip("the typing ring is off in this mapping") }
      guard AnimationPolicy.app.enabled else { try ctx.skip("animations are off in Settings: no spring either way") }
      try await ctx.waitUntil("the outline at rest (1 pt) before the click", timeout: 2) { PeekCardEdgesView.lastOutlineWidth == 1 }
      let clicked = PeekCardEdgesView.lookSpringsStarted
      let pulsesBefore = TypingHaloView.pulsesStarted
      await E2EInput.click(at: try await ctx.windowPoint(for: "#custom", handle: b), in: w)
      try await ctx.waitUntil("the clicked field has the focus", timeout: 4) { b.state.isEditableFocused }
      let reduceMotion = Motion.reduceMotion
      switch TypingLook.current {
      case .ring:
        try await ctx.waitUntil("the person's click into a field eases the ring in", timeout: 3) { PeekCardEdgesView.lookSpringsStarted > clicked }
        ctx.expect(PeekCardEdgesView.lookSpringsStarted > clicked, "the person's click into a field eases the ring in")
      case .halo:
        if !reduceMotion {
          try await ctx.waitUntil("the person's click into a field plays a halo pulse", timeout: 3) { TypingHaloView.pulsesStarted > pulsesBefore }
        }
        _ = await ctx.poll(timeout: 0.3) {
          PeekCardEdgesView.lookSpringsStarted != clicked || PeekCardEdgesView.lastOutlineWidth != 1
        }
        ctx.expectEqual(TypingHaloView.pulsesStarted - pulsesBefore, reduceMotion ? 0 : 1,
                        "the person's click into a field plays \(reduceMotion ? "no pulse (Reduce Motion)" : "one halo pulse")")
        ctx.expectEqual(PeekCardEdgesView.lastOutlineWidth, 1, "no ring: the outline stays at rest")
        ctx.expectEqual(PeekCardEdgesView.lookSpringsStarted - clicked, 0, "no ring spring")
        // Typing on: no second pulse, nothing held.
        await E2EInput.type("abc", in: w)
        _ = await ctx.poll(timeout: 0.4) { TypingHaloView.pulsesStarted - pulsesBefore != (reduceMotion ? 0 : 1) }
        ctx.expectEqual(TypingHaloView.pulsesStarted - pulsesBefore, reduceMotion ? 0 : 1, "typing on pulses no more")
        // Switching tabs right after a key (⌃Tab, ⌘1…) to a page whose field has the focus, and back: no pulse (the
        // field's own focus didn't change).
        let otherID = await d.e2eCreateTab(url: try ctx.fixture("/keyboard/typing.html"), workspaceID: d.e2eCurrentWorkspaceID(),
                                           parentID: nil, select: false)
        await E2EInput.type("d", in: w)
        await d.e2eSelectTab(id: otherID)
        try await ctx.waitUntil("the other page displayed", timeout: 10) { ctx.isDisplayed(d, w, otherID) }
        await d.e2eSelectTab(id: tabID)
        try await ctx.waitUntil("back on the typing page", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
        _ = await ctx.poll(timeout: 0.4) { TypingHaloView.pulsesStarted - pulsesBefore != (reduceMotion ? 0 : 1) }
        ctx.expectEqual(TypingHaloView.pulsesStarted - pulsesBefore, reduceMotion ? 0 : 1, "switching tabs and back pulses no more")
        // A page that blurs and refocuses its field as the person types: no new pulse.
        await E2EInput.type("e", in: w)
        _ = try await ctx.js(b, "(() => { const e = document.querySelector('#custom'); window.__refocused = false; e.blur(); setTimeout(() => { e.focus(); window.__refocused = true; }, 100); return true; })()")
        try await ctx.waitForJS(b, "window.__refocused === true", timeout: 3)
        try await ctx.waitUntil("the page took its field's focus back", timeout: 3) { b.state.isEditableFocused }
        _ = await ctx.poll(timeout: 0.4) { TypingHaloView.pulsesStarted - pulsesBefore != (reduceMotion ? 0 : 1) }
        ctx.expect(b.state.isEditableFocused, "the page took its field's focus back")
        ctx.expectEqual(TypingHaloView.pulsesStarted - pulsesBefore, reduceMotion ? 0 : 1, "the page's own blur and refocus pulses no more")
        // Reduce Motion (Motion's test stand-in for the system's setting): the person's click plays no pulse, and without
        // it the same click back into the field does (out of the field longer than `TypingHalo.refocusQuiet` both times).
        let savedOverride = Motion.reduceMotionOverride
        ctx.onCleanup { Motion.reduceMotionOverride = savedOverride }
        @MainActor func clickBackIn(_ what: String) async throws -> Int {
          _ = try await ctx.js(b, "(document.activeElement && document.activeElement.blur(), true)")
          try await ctx.waitUntil("the field lost the focus (\(what))", timeout: 4) { !b.state.isEditableFocused }
          // Real-timer wait past TypingHalo.refocusQuiet so clicking back in can pulse again.
          await ctx.sleep(TypingHalo.refocusQuiet + 0.2)
          let before = TypingHaloView.pulsesStarted
          await E2EInput.click(at: try await ctx.windowPoint(for: "#custom", handle: b), in: w)
          try await ctx.waitUntil("the clicked field has the focus again (\(what))", timeout: 4) { b.state.isEditableFocused }
          _ = await ctx.poll(timeout: 0.3) { TypingHaloView.pulsesStarted - before > 1 }
          return TypingHaloView.pulsesStarted - before
        }
        Motion.reduceMotionOverride = true
        let reduced = try await clickBackIn("Reduce Motion")
        ctx.expectEqual(reduced, 0, "with Reduce Motion the click plays no pulse")
        ctx.expectEqual(PeekCardEdgesView.lastOutlineWidth, 1, "and no ring in its place")
        Motion.reduceMotionOverride = savedOverride
        let backIn = try await clickBackIn("back in")
        ctx.expectEqual(backIn, reduceMotion ? 0 : 1, "back in after leaving the field: one pulse")
      case .none:
        _ = await ctx.poll(timeout: 0.3) {
          TypingHaloView.pulsesStarted != pulsesBefore || PeekCardEdgesView.lastOutlineWidth != 1
        }
        ctx.expectEqual(TypingHaloView.pulsesStarted - pulsesBefore, 0, "no pulse with DEW_TYPING_LOOK=none")
        ctx.expectEqual(PeekCardEdgesView.lastOutlineWidth, 1, "no ring with DEW_TYPING_LOOK=none")
      }
    }

    // Split screen: the side page's halo (14 pt of glow, the cards 8 pt apart) is cut out over the main card, as the
    // cards' levitation shadow is, so nothing is drawn over the main page. The window's animation clock held at the
    // pulse's peak: the main page's edge next to the side card is the same as before the click, the gutter isn't.
    s.test("typing halo: in split screen the side page's pulse stays off the main page", timeout: 90,
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      guard TypingLook.current == .halo else { try ctx.skip("the halo look only") }
      guard AnimationPolicy.app.enabled, !Motion.reduceMotion else { try ctx.skip("no pulse with animations off or Reduce Motion") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      guard app.showsTypingIndicator else { try ctx.skip("the typing look is off in this mapping") }
      let panel = app.rightPanel
      let (wasType, wasShowing) = (panel.sideViewType, panel.showing)
      let ids = try await ctx.workspace(d, "Halo split", tree: [("main", [])], urls: [try ctx.fixture("/nav/a.html")])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ids.ws }, "workspace")
      await d.e2eSelectWorkspace(id: ids.ws)
      let mainID = try ctx.unwrap(ids["main"], "main page")
      _ = try await ctx.readyBrowser(d, w, mainID)
      let side = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/keyboard/typing.html"), switchToTab: true,
                                                      displayInSideView: true), "side page")
      let sideID = side.id.uuidString
      let root = try ctx.unwrap(w.contentView?.layer, "the window's root layer")
      ctx.onCleanup {
        root.speed = 1; root.timeOffset = 0; root.beginTime = 0
        workspace.liveState.focusedOn = .primary
        if panel.showing { app.toggleSplitScreen() }
        panel.sideViewType = wasType
        if wasShowing { panel.showing = true }
      }
      try await ctx.waitUntil("the split screen shows the side page", timeout: 10) {
        panel.showing && d.e2eBrowser(tabID: sideID)?.view.window === w
      }
      let sideBrowser = try ctx.unwrap(d.e2eBrowser(tabID: sideID), "the side page's browser")
      try await ctx.waitForJS(sideBrowser, "window.__ready === true", timeout: 15)
      // The cards as the shell lays them out (top-left points of the window's content, which fills the window).
      let content = try ctx.unwrap(w.contentView, "content view")
      let geo = ShellGeometry(.shell(of: app, windowSize: content.bounds.size))
      let mainCard = geo.mainCard
      let sideCard = try ctx.unwrap(geo.sideCard, "the side card")
      ctx.expect(sideCard.minX > mainCard.maxX, "the side card is right of the main card (\(mainCard), \(sideCard))")
      // Real-timer wait past PeekCardEdgesView.lookSpringAfterInput so the prior tab open does not trigger a spring.
      await ctx.sleep(Double(PeekCardEdgesView.lookSpringAfterInput) + 0.3)
      let rest = try ctx.unwrap(E2ECapture.windowImage(w), "the window before the click")
      let held = root.convertTime(CACurrentMediaTime(), from: nil)
      root.speed = 0
      root.timeOffset = held
      let pulses = TypingHaloView.pulsesStarted
      await E2EInput.click(at: try await ctx.windowPoint(for: "#custom", handle: sideBrowser), in: w)
      try await ctx.waitUntil("the side page's field has the focus", timeout: 4) { side.liveState.isEditableFocused }
      root.timeOffset = held + 0.065
      CATransaction.flush()
      // Let the window server composite the frozen pulse frame (root.speed == 0).
      await ctx.sleep(0.1)
      let peak = try ctx.unwrap(E2ECapture.windowImage(w), "the window at the pulse's peak")
      root.speed = 1; root.timeOffset = 0; root.beginTime = 0
      ctx.expectEqual(TypingHaloView.pulsesStarted - pulses, 1, "the click into the side page's field pulsed")
      ctx.capture(w, "halo-split-after")
      // Mean change per color channel (0-255) over a strip in top-left window points.
      @MainActor func change(_ strip: CGRect) -> Double {
        func pixels(_ image: CGImage) -> [UInt8]? {
          let (width, height) = (image.width, image.height)
          var data = [UInt8](repeating: 0, count: width * height * 4)
          guard let context = CGContext(data: &data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
          context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
          return data
        }
        guard let a = pixels(rest), let b = pixels(peak), rest.width == peak.width, rest.height == peak.height else { return -1 }
        let scale = CGFloat(rest.width) / w.frame.width
        let x0 = max(0, Int(strip.minX * scale)), x1 = min(rest.width, Int(strip.maxX * scale))
        let y0 = max(0, Int(strip.minY * scale)), y1 = min(rest.height, Int(strip.maxY * scale))
        var sum = 0.0, count = 0.0
        for y in y0..<max(y0, y1) { for x in x0..<max(x0, x1) { for c in 0..<3 {
          let i = (y * rest.width + x) * 4 + c
          sum += abs(Double(a[i]) - Double(b[i])); count += 1
        } } }
        return count > 0 ? sum / count : -1
      }
      let middle = mainCard.insetBy(dx: 0, dy: mainCard.height / 4)
      // The main card's last 12 pt before its edge (its 1 pt outline left out), and the gutter between the cards.
      let mainEdge = change(CGRect(x: mainCard.maxX - 14, y: middle.minY, width: 12, height: middle.height))
      let gutter = change(CGRect(x: mainCard.maxX + 1, y: middle.minY, width: max(1, sideCard.minX - mainCard.maxX - 2), height: middle.height))
      ctx.log("split halo: main page edge change \(mainEdge), gutter change \(gutter)")
      ctx.expect(mainEdge >= 0 && mainEdge < 0.5, "nothing drawn over the main page next to the side card (change \(mainEdge))")
      ctx.expect(gutter > 2, "the side page's halo shows in the gutter (change \(gutter))")
    }

    // The typing look in pictures, light and dark: the page at rest, a 0.9 s clip from the person's click into a field as
    // they type (the halo's pulse, or the ring easing in with `DEW_TYPING_LOOK=ring`), and the look held while typing.
    s.test("typing look: captures of the person starting to type, light and dark", timeout: 240,
           requires: web.union([.foreground])) { ctx in
      guard ProcessInfo.processInfo.environment["DEW_E2E_TYPING_CAPTURES"] == "1" else {
        try ctx.skip("captures and clips only with DEW_E2E_TYPING_CAPTURES=1")
      }
      let (d, w, _) = try await ctx.commandTrackShell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let appearance = NSApp.appearance
      ctx.onCleanup { NSApp.appearance = appearance }
      let tabID = await d.e2eCreateTab(url: try ctx.fixture("/keyboard/typing.html"), workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
      let b = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "browser")
      try await ctx.waitForJS(b, "window.__ready === true", timeout: 15)
      guard app.showsTypingIndicator else { try ctx.skip("the typing look is off in this mapping") }
      let look = TypingLook.current.rawValue
      for (name, appearanceName) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        NSApp.appearance = NSAppearance(named: appearanceName)
        _ = try await ctx.js(b, "(document.activeElement && document.activeElement.blur(), true)")
        try await ctx.waitUntil("no field focused (\(name))", timeout: 4) { !b.state.isEditableFocused }
        // Real-timer wait past PeekCardEdgesView.lookSpringAfterInput before capturing the rest frame.
        await ctx.sleep(Double(PeekCardEdgesView.lookSpringAfterInput) + 0.5)
        ctx.capture(w, "typing-\(look)-\(name)-0-rest")
        let pulses = TypingHaloView.pulsesStarted
        let springs = PeekCardEdgesView.lookSpringsStarted
        // A clip at real speed, frame by frame: the window's animation clock (its root layer's time) is held still and
        // moved on 15 ms per frame, so every ring spring or halo pulse plays at its real timing however long a capture
        // takes. The page itself draws as it does; "hello" is typed one letter every 8 frames (120 ms).
        let root = try ctx.unwrap(w.contentView?.layer, "the window's root layer")
        let held = root.convertTime(CACurrentMediaTime(), from: nil)
        root.speed = 0
        root.timeOffset = held
        ctx.onCleanup { root.speed = 1; root.timeOffset = 0; root.beginTime = 0 }
        await E2EInput.click(at: try await ctx.windowPoint(for: "#custom", handle: b), in: w)
        try await ctx.waitUntil("the clicked field has the focus (\(name))", timeout: 4) { b.state.isEditableFocused }
        let letters = Array("hello")
        var typed = 0
        for frame in 0..<60 {
          if frame % 8 == 6, typed < letters.count {
            await E2EInput.type(String(letters[typed]), in: w)
            typed += 1
          }
          root.timeOffset = held + Double(frame) * 0.015
          CATransaction.flush()
          // Frame-by-frame clip compositing flush while root.speed == 0.
          await ctx.sleep(0.05)
          ctx.capture(w, String(format: "typing-%@-%@-1-clip-%02d-%03dms", look, name, frame, frame * 15))
        }
        // Let the clock go on from where it was held.
        let reached = root.timeOffset
        root.speed = 1
        root.timeOffset = 0
        root.beginTime = 0
        // motion: resumes the window's held clock where the clip left it; not an animation's length
        root.beginTime = root.convertTime(CACurrentMediaTime(), from: nil) - reached
        try await UISuites().windowAtRest(ctx, "typing look settled (\(name))", in: w)
        ctx.capture(w, "typing-\(look)-\(name)-2-typing")
        ctx.log("\(look) \(name): \(TypingHaloView.pulsesStarted - pulses) halo pulse(s), \(PeekCardEdgesView.lookSpringsStarted - springs) ring spring(s)")
        let pulsed = TypingHaloView.pulsesStarted - pulses
        let sprung = PeekCardEdgesView.lookSpringsStarted - springs
        let haloLook = TypingHaloLook.look(for: app.palette.resolvedColorScheme)
        ctx.log("\(name): theme tone \(app.palette.resolvedColorScheme), halo \(haloLook == .strong ? "strong" : "soft")")
        let moves = AnimationPolicy.app.enabled && !Motion.reduceMotion
        switch TypingLook.current {
        case .halo: ctx.expectEqual(pulsed, moves ? 1 : 0, "\(name): one pulse for the click in, none for the typing")
        case .ring: ctx.expectEqual(sprung, AnimationPolicy.app.enabled ? 1 : 0, "\(name): the ring springs in once")
        case .none: ctx.expectEqual(pulsed + sprung, 0, "\(name): neither with DEW_TYPING_LOOK=none")
        }
      }
    }

    // Whether the halo pulses on every key stroke, answered by a clip at real speed: the person clicks into
    // a field and types a whole sentence, clicks out, clicks back in and types again. The window's animation clock is held
    // and moved on 30 ms per frame (the ring's spring and the pulse at their real timing); a key every 150 ms. Frames are
    // kept at 1x (the clip, not stills). The halo pulses exactly twice: once per click in, never per key.
    s.test("typing look: a real-speed clip of typing a sentence, clicking out and back in", timeout: 900,
           requires: web.union([.foreground])) { ctx in
      guard ProcessInfo.processInfo.environment["DEW_E2E_TYPING_CAPTURES"] == "1" else {
        try ctx.skip("captures and clips only with DEW_E2E_TYPING_CAPTURES=1")
      }
      let (d, w, _) = try await ctx.commandTrackShell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let appearance = NSApp.appearance
      ctx.onCleanup { NSApp.appearance = appearance }
      let tabID = await d.e2eCreateTab(url: try ctx.fixture("/keyboard/typing.html"), workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
      let b = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "browser")
      try await ctx.waitForJS(b, "window.__ready === true", timeout: 15)
      guard app.showsTypingIndicator else { try ctx.skip("the typing look is off in this mapping") }
      let look = TypingLook.current.rawValue
      let root = try ctx.unwrap(w.contentView?.layer, "the window's root layer")
      @MainActor func frame1x(_ name: String) {
        guard let image = E2ECapture.windowImage(w) else { return }
        let width = image.width / 2, height = image.height / 2
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        if let small = context.makeImage(), let png = E2ECapture.pngData(small) {
          ctx.attach(png, name: E2EContext.slug(name) + ".png", allowedWhenPrivate: E2EPrivacy.keepsCaptures)
        }
      }
      for (name, appearanceName) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        NSApp.appearance = NSAppearance(named: appearanceName)
        _ = try await ctx.js(b, "(document.querySelectorAll('input').forEach(e => e.value = ''), document.activeElement && document.activeElement.blur(), true)")
        try await ctx.waitUntil("no field focused (\(name))", timeout: 4) { !b.state.isEditableFocused }
        // Real-timer wait past PeekCardEdgesView.lookSpringAfterInput before starting the sentence clip.
        await ctx.sleep(Double(PeekCardEdgesView.lookSpringAfterInput) + 0.5)
        let field = try await ctx.windowPoint(for: "#custom", handle: b)
        // Back in at the field's right end, so the caret goes after the sentence (a click puts it where it lands).
        let fieldWidth = try await ctx.js(b, "document.querySelector('#custom').getBoundingClientRect().width").double ?? 0
        let fieldEnd = NSPoint(x: field.x + max(0, fieldWidth / 2 - 8), y: field.y)
        let outside = try await ctx.windowPoint(for: "h3", handle: b)
        var script: [Int: Step] = [10: .click(field)]
        var at = 16
        for letter in "Typing a whole sentence at a normal pace." { script[at] = .type(String(letter)); at += 5 }
        at += 20
        script[at] = .click(outside)
        at += 30
        script[at] = .click(fieldEnd)
        at += 6
        for letter in " And again." { script[at] = .type(String(letter)); at += 5 }
        let frames = at + 30
        let pulses = TypingHaloView.pulsesStarted
        let springs = PeekCardEdgesView.lookSpringsStarted
        let held = root.convertTime(CACurrentMediaTime(), from: nil)
        root.speed = 0
        root.timeOffset = held
        ctx.onCleanup { root.speed = 1; root.timeOffset = 0; root.beginTime = 0 }
        for frame in 0..<frames {
          switch script[frame] {
          case .click(let point)?: await E2EInput.click(at: point, in: w)
          case .type(let text)?: await E2EInput.type(text, in: w)
          case nil: break
          }
          root.timeOffset = held + Double(frame) * 0.03
          CATransaction.flush()
          // Frame-by-frame clip compositing flush while root.speed == 0.
          await ctx.sleep(0.03)
          frame1x(String(format: "sentence-%@-%@-%03d-%05dms", look, name, frame, frame * 30))
        }
        let reached = root.timeOffset
        root.speed = 1
        root.timeOffset = 0
        root.beginTime = 0
        // motion: resumes the window's held clock where the clip left it; not an animation's length
        root.beginTime = root.convertTime(CACurrentMediaTime(), from: nil) - reached
        let pulsed = TypingHaloView.pulsesStarted - pulses
        ctx.log("\(look) \(name): \(frames) frames, \(pulsed) halo pulse(s), \(PeekCardEdgesView.lookSpringsStarted - springs) ring spring(s)")
        if TypingLook.current == .halo {
          ctx.expectEqual(pulsed, Motion.reduceMotion ? 0 : 2, "\(name): one pulse per click into the field, none per key")
        }
        let typedText = try await ctx.js(b, "document.querySelector('#custom').value").string
        ctx.expect(typedText?.hasSuffix("And again.") == true, "\(name): the typed text reached the field (\(typedText ?? "nil"))")
      }
    }

    // The bug this guards: typed right after ⌘T, the command bar could drop the first letter ("ttp://…").
    // ⌘T runs before the page in both mappings (Chrome's reserved new tab; Modern too), and its handler
    // lays the bar out and focuses its field: typed keys go straight in, none waits. ⌘L goes to the page first.
    s.test("command bar: typed right after ⌘T, from a page or a new page, every letter lands (Modern and Classic)", timeout: 150,
           requires: web.union([.foreground])) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let savedMode = system.env.settings.settings.shortcutMappingMode
      defer { system.env.setMappingMode(savedMode) }
      /// Esc until the bar closes. ⌘T's bar is the New Page's own search: Esc clears its text, then gives the New Page up
      /// for the page before it. One with nothing to give up for (a workspace's only page) keeps its search, empty, until
      /// its page leaves the pane.
      @MainActor func escape(_ what: String, in window: NSWindow) async throws {
        for _ in 0..<3 where c.e2eIsCommandBarOpen {
          let hadText = !c.e2eCommandBarText.isEmpty
          await E2EInput.press(.escape, in: window)
          if hadText {
            _ = await ctx.poll(timeout: 1) { !c.e2eIsCommandBarOpen || c.e2eCommandBarText.isEmpty }
          } else {
            _ = await ctx.poll(timeout: 0.3) { !c.e2eIsCommandBarOpen }
            if c.e2eIsCommandBarOpen, system.env.isEmbeddedNewPageSearch(system.env.modals.modal) { break }
          }
        }
        if c.e2eIsCommandBarOpen, system.env.isEmbeddedNewPageSearch(system.env.modals.modal) {
          ctx.expectEqual(c.e2eCommandBarText, "", "\(what): Esc empties the New Page's own search it keeps")
          return
        }
        try await ctx.waitUntil(what, timeout: 3) { !c.e2eIsCommandBarOpen }
      }
      await c.e2eSeedHistory(count: 300)
      let pageID = await d.e2eCreateTab(url: try ctx.fixture("/keyboard/typing.html"), workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, pageID) }

      // Where each typed key landed: the bar's field (and what it held then) or something else.
      var landed: [String] = []
      let logger = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty, let typed = event.characters else { return event }
        let responder = w.firstResponder
        let inBar = responder.map(CommandBarFieldRegistry.isCommandBarFieldEditor) == true
        let editor = responder as? NSTextView
        landed.append("\(typed)→\(inBar ? "bar[\(editor?.string ?? "")|\(editor.map { NSStringFromRange($0.selectedRange()) } ?? "-")]" : responder.map { NSStringFromClass(type(of: $0)) } ?? "nil")")
        return event
      }
      ctx.onCleanup { if let logger { NSEvent.removeMonitor(logger) } }

      var dropped: [String] = [], notDirect: [String] = [], split: [String] = []
      // Why the first-commit check can't tell in this run, if it can't (`CommandBarFirstCommit.unavailable`).
      var firstCommitOff: String?
      // Rounds whose first commit was judged, and those it couldn't judge (keys typed before it, `.unattributable`).
      var checkedRounds = 0, notAttributable: [String] = []
      let heldBefore = system.monitor.heldForCommandBar, handedBefore = system.monitor.releasedForCommandBar
      for round in 0..<16 {
        // Even rounds from the web page selected again, odd ones from where the last round's Esc left the window. The first
        // key right after ⌘T's release (E2EInput.press settles ~50 ms), 40 ms after that, or every key already queued when
        // ⌘T is handled.
        let mapping: ShortcutMappingMode = round < 8 ? .modern : .classic
        if system.env.settings.settings.shortcutMappingMode != mapping { system.env.setMappingMode(mapping) }
        let fromPage = round % 2 == 0
        if fromPage {
          await d.e2eSelectTab(id: pageID)
          try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, pageID) }
          await ctx.sleep(0.3)  // Past the 100 ms page refresh the switch asked for, which nothing here can see.
        }
        let delay: Double? = [0, 0.04, nil, nil][round / 2 % 4]
        let typed = "https://e2e-\(round).test/first-letter"
        landed = []
        if let delay {
          await E2EInput.press("t", modifiers: .command, in: w)
          if delay > 0 {
            // Intentional typing-cadence gap (40 ms) between ⌘T release and typing.
            await ctx.sleep(delay)
          }
          await E2EInput.type(typed, in: w)
        } else {
          for event in Self.keyEvents("t", modifiers: .command, in: w) + typed.flatMap({ Self.keyEvents($0, in: w) }) {
            E2EInput.dispatch(event)
          }
        }
        let mode = delay.map { "\(Int($0 * 1000)) ms after the release" } ?? "queued"
        let complete = await ctx.poll(timeout: 3) { c.e2eCommandBarText == typed }
        // This opening, before anything else can open another.
        let session = system.env.modals.modalID
        if !complete {
          ctx.log("round \(round) (\(mapping), \(fromPage ? "page" : "new page"), \(mode)): bar has \"\(c.e2eCommandBarText)\", modal \(system.env.modals.modal?.screenName ?? "none"); keys: \(landed.joined(separator: ", "))")
          dropped.append("\(mapping) \(mode): \(c.e2eCommandBarText)")
        }
        // The key's own handler gave the field the keyboard: no key waited, for the page or the field.
        if let opening = system.monitor.lastCommandBarOpening, opening.session == system.env.modals.modalID {
          if !opening.focusedInHandler || opening.heldForField > 0 || opening.heldForPage > 0 {
            notDirect.append("\(mapping) \(mode) \(fromPage ? "page" : "new page"): focused in handler \(opening.focusedInHandler), held for the page \(opening.heldForPage), for the field \(opening.heldForField)")
          }
        } else {
          notDirect.append("\(mapping) \(mode): no opening recorded")
        }
        // The bar and the New Page it opened with went out in one commit (from inside the app, where it's recorded).
        switch await Self.awaitCommandBarFirstCommit(session: session, ctx: ctx) {
        case .unavailable(let why): firstCommitOff = why
        case .pending: split.append("\(mapping) \(mode) \(fromPage ? "page" : "new page"): no commit recorded for the opening within 1 s")
        case .recorded(problem: .none): checkedRounds += 1
        case .recorded(problem: let problem?): checkedRounds += 1; split.append("\(mapping) \(mode) \(fromPage ? "page" : "new page"): \(problem)")
        case .unattributable(let why): notAttributable.append("\(mapping) \(mode) \(fromPage ? "page" : "new page"): \(why)")
        }
        try await escape("Esc closes the command bar", in: w)
        await ctx.sleep(0.3)  // Past the page refresh Esc asked for: right after it, ⌘T's own waits 100 ms.
      }
      ctx.expect(dropped.isEmpty, "every round kept every typed letter", dropped.joined(separator: " | "))
      ctx.expect(notDirect.isEmpty, "⌘T's handler focused the field: typed keys went straight in", notDirect.joined(separator: " | "))
      if let firstCommitOff {
        ctx.log("⌘T's first commit not checked: \(firstCommitOff)")
      } else {
        if !notAttributable.isEmpty {
          ctx.log("⌘T's first commit not checked in \(notAttributable.count) round(s), keys typed before it: \(notAttributable.joined(separator: " | "))")
        }
        ctx.expect(checkedRounds > 0, "⌘T's first commit was checked in at least one round", "every round's typing came before its first commit")
        ctx.expect(split.isEmpty, "⌘T's first commit had the bar and its New Page together", split.joined(separator: " | "))
      }
      let held = system.monitor.heldForCommandBar - heldBefore, handed = system.monitor.releasedForCommandBar - handedBefore
      ctx.expectEqual(held, 0, "no key typed after ⌘T had to wait")
      ctx.expectEqual(handed, held, "every held key went to the bar's field")

      // A switch made under 0.1 s after the last one (a held j) waits for the 100 ms refresh. A bar opened meanwhile
      // (⌘K) lays out only itself: the page shown under it stays the one before until that refresh. Only ⌘T's own New
      // Page is shown at once. An attempt where the bar was seen open only after 95 ms tells nothing
      // (the refresh may have run) and is tried again.
      try await ctx.step("⌘K while a page switch waits for its 100 ms refresh: the page under the bar stays the one before until it runs") {
        system.env.setMappingMode(.modern)
        let firstID = await d.e2eCreateTab(url: try ctx.fixture("/tab", ["n": "debounce one"]), workspaceID: d.e2eCurrentWorkspaceID(),
                                           parentID: nil, select: false)
        let secondID = await d.e2eCreateTab(url: try ctx.fixture("/tab", ["n": "debounce two"]), workspaceID: d.e2eCurrentWorkspaceID(),
                                            parentID: nil, select: false)
        let first = try ctx.unwrap(UUID(uuidString: firstID).flatMap { app.library.tab(withID: $0) }, "the first page switched to")
        let second = try ctx.unwrap(UUID(uuidString: secondID).flatMap { app.library.tab(withID: $0) }, "the second page switched to")
        var verdict: (shownBefore: Bool, ms: Double)?
        var tries: [String] = []
        var noBar = 0
        for _ in 0..<6 where verdict == nil {
          await d.e2eSelectTab(id: pageID)
          try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, pageID) }
          // Real-timer wait past the 100 ms rapid-switch debounce window so goToTab(first) takes the next-turn path.
          await ctx.sleep(0.3)
          app.actions.goToTab(first)  // shown on the next turn
          try await ctx.waitUntil("the first switch shown", timeout: 1) { app.displayedPrimaryTab === first }
          let asked = ProcessInfo.processInfo.systemUptime
          app.actions.goToTab(second)  // under 0.1 s after the first: the 100 ms refresh, started after `asked`
          guard !app.nextTurnRefreshPending, app.displayedPrimaryTab === first, app.mainPaneTab === second else {
            tries.append("the second switch wasn't left to the 100 ms refresh")
            try await ctx.waitUntil("the second switch shown", timeout: 1) { app.displayedPrimaryTab === second }
            continue
          }
          for event in Self.keyEvents("k", modifiers: .command, in: w) { E2EInput.dispatch(event) }
          let opened = await ctx.poll(timeout: 1) { c.e2eIsCommandBarOpen }
          let ms = (ProcessInfo.processInfo.systemUptime - asked) * 1000
          let shownBefore = app.displayedPrimaryTab === first
          if !opened {
            noBar += 1
            tries.append("⌘K opened no bar")
          } else if ms < 95 {
            verdict = (shownBefore, ms)
          } else {
            tries.append("the bar seen open \(Int(ms)) ms after the switch")
          }
          try await ctx.waitUntil("the waiting refresh shows the page switched to", timeout: 1) { app.displayedPrimaryTab === second }
          if opened {
            try await escape("Esc closes the command bar", in: w)
          }
          try await UISuites().windowAtRest(ctx, "after debounce round", in: w)
        }
        if let verdict {
          ctx.expect(verdict.shownBefore, "⌘K's bar opened over the page shown before; the switch waited for its refresh",
                     "seen \(Int(verdict.ms)) ms after the switch: the page switched to was already shown")
        } else {
          ctx.log("⌘K over a waiting switch not checked: \(tries.joined(separator: " | "))")
        }
        // A ⌘K that opens nothing is a failure, not a timing miss (review): a shortcut lost after a rapid switch.
        ctx.expect(noBar == 0, "every ⌘K over a waiting switch opened the bar", "\(noBar) opened none: \(tries.joined(separator: " | "))")
      }

      for mapping in [ShortcutMappingMode.modern, .classic] {
        try await ctx.step("\(mapping), ⌘L, typing at once: the keys wait for the page, then replace the address, and it stays so") {
          system.env.setMappingMode(mapping)
          let heldBefore = system.monitor.heldForCommandBar, handedBefore = system.monitor.releasedForCommandBar
          await d.e2eSelectTab(id: pageID)
          try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, pageID) }
          await ctx.sleep(0.3)  // Past the 100 ms page refresh the switch asked for, which nothing here can see.
          for event in Self.keyEvents("l", modifiers: .command, in: w) + "abc".flatMap({ Self.keyEvents($0, in: w) }) {
            E2EInput.dispatch(event)
          }
          try await ctx.waitUntil("the bar has what was typed", timeout: 3) { c.e2eCommandBarText == "abc" }
          _ = await ctx.poll(timeout: 0.4) {
            let editor = w.firstResponder as? NSTextView
            let caretOK = editor.map { $0.selectedRange().location == 3 && NSMaxRange($0.selectedRange()) == ($0.string as NSString).length } == true
            return c.e2eCommandBarText != "abc" || !caretOK
          }
          let editor = w.firstResponder as? NSTextView
          ctx.expectEqual(c.e2eCommandBarText, "abc", "nothing reselected or rewrote it later")
          // An inline completion (a real profile's history) may follow it, selected to the end.
          ctx.expect(editor.map { $0.selectedRange().location == 3 && NSMaxRange($0.selectedRange()) == ($0.string as NSString).length } == true,
                     "the caret after the typed text", editor.map { "\(NSStringFromRange($0.selectedRange())) of \(($0.string as NSString).length)" } ?? "no editor")
          let opening = system.monitor.lastCommandBarOpening
          ctx.expect(opening?.focusedInHandler == true && opening?.heldForField == 0, "the page's answer focused the field",
                     "focused in handler \(opening?.focusedInHandler ?? false), held for the field \(opening?.heldForField ?? -1)")
          ctx.expectEqual(system.monitor.releasedForCommandBar - handedBefore, system.monitor.heldForCommandBar - heldBefore,
                          "the keys held while the page decided went to the field")
          try await escape("Esc closes the command bar", in: w)
        }

        try await ctx.step("\(mapping), Esc while the page still has ⌘L: no bar, and the letters typed for it go too") {
          await d.e2eSelectTab(id: pageID)
          try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, pageID) }
          let b = try ctx.unwrap(d.e2eBrowser(tabID: pageID), "page browser")
          try await ctx.focusField("plain", in: b, window: w)
          _ = try await ctx.js(b, "(document.getElementById('plain').value = '', true)")
          for event in Self.keyEvents("l", modifiers: .command, in: w) + "ab".flatMap({ Self.keyEvents($0, in: w) })
            + Self.keyEvents(.escape, in: w) {
            E2EInput.dispatch(event)
          }
          _ = await ctx.poll(timeout: 1) {
            if c.e2eIsCommandBarOpen { return true }
            return (try? await ctx.js(b, "window.__fieldValue('plain')").string) != ""
          }
          ctx.expect(!c.e2eIsCommandBarOpen, "no command bar")
          let value = try await ctx.js(b, "window.__fieldValue('plain')")
          ctx.expectEqual(value.string, "", "the page's field got none of them")
        }
      }

      try await ctx.step("⌘L kept by the page, then ⌘T at once: the letters typed after ⌘T go to its bar, the older ⌘L opens nothing") {
        await d.e2eSelectTab(id: pageID)
        try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, pageID) }
        let b = try ctx.unwrap(d.e2eBrowser(tabID: pageID), "page browser")
        _ = try await ctx.js(b, "(window.__keepCmdL = function (e) { if (e.metaKey && e.key === 'l') e.preventDefault(); }, document.addEventListener('keydown', window.__keepCmdL, true), true)")
        try await ctx.focusField("plain", in: b, window: w)
        _ = try await ctx.js(b, "(document.getElementById('plain').value = '', true)")
        for event in Self.keyEvents("l", modifiers: .command, in: w) + Self.keyEvents("x", in: w)
          + Self.keyEvents("t", modifiers: .command, in: w) + "abc".flatMap({ Self.keyEvents($0, in: w) }) {
          E2EInput.dispatch(event)
        }
        try await ctx.waitUntil("⌘T's bar has what was typed after it", timeout: 3) { c.e2eCommandBarText == "abc" }
        let opening = system.monitor.lastCommandBarOpening
        ctx.expect(opening?.focusedInHandler == true && opening?.heldForField == 0, "⌘T's handler focused its field at once")
        _ = await ctx.poll(timeout: 0.8) {
          c.e2eCommandBarText != "abc" || system.env.modals.modalID != opening?.session
        }
        ctx.expectEqual(c.e2eCommandBarText, "abc", "nothing else reached it (the x typed for ⌘L's bar went with it)")
        ctx.expect(system.env.modals.modalID == opening?.session, "the older ⌘L didn't open a bar over it")
        _ = try await ctx.js(b, "(document.removeEventListener('keydown', window.__keepCmdL, true), true)")
        try await escape("Esc closes the command bar", in: w)
      }

      try await ctx.step("a page that keeps ⌘L: the keys typed after it still reach the page, each press before its release") {
        await d.e2eSelectTab(id: pageID)
        try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, pageID) }
        let b = try ctx.unwrap(d.e2eBrowser(tabID: pageID), "page browser")
        _ = try await ctx.js(b, "(document.addEventListener('keydown', function (e) { if (e.metaKey && e.key === 'l') e.preventDefault(); }, true), true)")
        _ = try await ctx.js(b, "(window.__order = [], ['keydown', 'keyup'].forEach(function (type) { document.getElementById('plain').addEventListener(type, function (e) { if (!e.metaKey && e.key.length === 1) window.__order.push((type === 'keydown' ? 'down ' : 'up ') + e.key); }, true); }), true)")
        try await ctx.focusField("plain", in: b, window: w)
        for event in Self.keyEvents("l", modifiers: .command, in: w) + "abc".flatMap({ Self.keyEvents($0, in: w) }) {
          E2EInput.dispatch(event)
        }
        let value = try await ctx.waitForJS(b, "window.__fieldValue('plain').length >= 3 ? window.__fieldValue('plain') : null", timeout: 3)
        ctx.expectEqual(value.string, "abc", "typed into the page's field, in order")
        let order = try await ctx.waitForJS(b, "window.__order.length >= 6 ? window.__order.join(', ') : null", timeout: 2)
        ctx.expectEqual(order.string, "down a, up a, down b, up b, down c, up c", "each key's press, then its release")
        ctx.expect(!c.e2eIsCommandBarOpen, "no command bar")
      }

      // More windows: the bar shows in the active window only, so ⌘T there lays out that window's bar.
      try await ctx.step("a second window: ⌘T there, typing at once: its own bar's field has the keyboard at once") {
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let windows = try ctx.unwrap(app.services.windows, "windows")
        let first = windows.active
        // The new window opens on the first workspace no window shows (`BrowserWindows.openNewWindow`): one of the
        // test's own, with a page, so it opens on that page, not on a new workspace with its name field open.
        let spare = app.actions.createWorkspace(title: "Second window", icon: "star", isPrivate: false, goTo: false)
        ctx.onLateCleanup {
          guard app.library.workspace(withID: spare.id) === spare, !app.library.isShownInOtherWindow(spare),
                app.currentWorkspace !== spare else { return }
          app.actions.deleteWorkspace(spare, undoable: false, userInitiated: false)
        }
        _ = await d.e2eCreateTab(url: try ctx.fixture("/tab", ["n": "second window"]), workspaceID: spare.id.uuidString,
                                 parentID: nil, select: true)
        try await ctx.env.ensureForeground(w)
        // New Window's own key in the style the rounds above leave on (⌘N in both styles since ⌥⌘N became Search from
        // anywhere's inside Dew), or a key it was given.
        let newWindow = try ctx.unwrap(system.env.shortcuts.shortcuts(for: .newWindow).first, "New Window's key")
        await LagInput.press(newWindow, in: w)
        try await ctx.waitUntil("New Window's key (\(newWindow)) opens a second window, the active one", timeout: 4) {
          windows.open.count == 2 && windows.active !== first && windows.active?.window?.isKeyWindow == true
        }
        let second = try ctx.unwrap(windows.active, "second window's state")
        let w2 = try ctx.unwrap(second.window, "second window")
        ctx.onCleanup { if !second.isClosed { w2.close() } }
        try await ctx.env.ensureForeground(w2)
        // A new window on a new workspace opens with its bar: closed first, ⌘T would close it.
        if c.e2eIsCommandBarOpen {
          try await escape("Esc closes the new window's bar", in: w2)
        }
        await ctx.sleep(0.3)  // Past the page refresh opening it asked for: right after it, ⌘T's own waits 100 ms.
        for event in Self.keyEvents("t", modifiers: .command, in: w2) + "abc".flatMap({ Self.keyEvents($0, in: w2) }) {
          E2EInput.dispatch(event)
        }
        try await ctx.waitUntil("the second window's bar has what was typed", timeout: 3) { c.e2eCommandBarText == "abc" }
        let opening = system.monitor.lastCommandBarOpening
        ctx.expect(opening?.focusedInHandler == true && opening?.heldForField == 0 && opening?.heldForPage == 0,
                   "⌘T's handler focused the second window's field at once",
                   "focused in handler \(opening?.focusedInHandler ?? false), held for the page \(opening?.heldForPage ?? -1), for the field \(opening?.heldForField ?? -1)")
        ctx.expect(CommandBarFieldRegistry.field?.window === w2, "the bar is in the second window")
        try await escape("Esc closes the command bar", in: w2)
        w2.close()
        try await ctx.waitUntil("the second window closes", timeout: 4) { windows.open.count == 1 && second.isClosed }
      }
      await d.e2eCloseTab(id: pageID)
    }

    s.test("command bar: a person's keys typed before the bar's window is key wait for it, then land in order", timeout: 60,
           requires: web.union([.foreground])) { ctx in
      let (_, w, _) = try await ctx.commandTrackShell()
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let monitor = system.monitor
      let other = NSWindow(contentRect: NSRect(x: w.frame.midX, y: w.frame.midY, width: 240, height: 120), styleMask: [.titled],
                           backing: .buffered, defer: false)
      other.isReleasedWhenClosed = false
      ctx.env.registerOwnWindow(other)
      ctx.onCleanup {
        system.env.modals.dismiss()
        other.close()
        w.makeKeyAndOrderFront(nil)
      }
      other.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("another window is key", timeout: 3) { other.isKeyWindow && !w.isKeyWindow }
      system.env.modals.present(.lazySearch(LazySearchRequest()))
      try await ctx.waitUntil("the bar's field has the focus, its window not key", timeout: 3) {
        w.firstResponder.map(CommandBarFieldRegistry.isCommandBarFieldEditor) == true && !w.isKeyWindow
      }
      @MainActor func text() -> String? { system.env.currentLazySearchModel()?.searchText }
      let held = monitor.heldForCommandBar
      await E2EInput.type("abc", in: w)
      _ = await ctx.poll(timeout: 0.5) { text() != "" }
      ctx.expectEqual(text(), "", "nothing in the field while another window is key")
      ctx.expect(monitor.heldForCommandBar > held && !w.isKeyWindow, "the keys wait", "held \(monitor.heldForCommandBar - held)")
      w.makeKeyAndOrderFront(nil)
      _ = await ctx.poll(timeout: 2) { text() == "abc" }
      ctx.expectEqual(text(), "abc", "its window key: the keys land, in order")
    }

    // ⌘T's New Page hides the page left behind once the window has committed its first frame: that frame
    // goes out without the hide's work, and must not show the old page. On a red page, as the window server shows the
    // window: no frame from the card's first on has red beside it, in place and deferred; then the page's view is hidden.
    // The New Page's own search: ⌘T opens the page with its field in one frame and keeps every key typed right after
    // it, from a page or from a New Page. Esc steps (text, then the page), so each round ends with as many as it takes.
    s.test("command bar: typed right after ⌘T into the New Page's own search, every letter lands in one first commit", timeout: 150,
           requires: web.union([.foreground])) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let pageID = await d.e2eCreateTab(url: try ctx.fixture("/keyboard/typing.html"), workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, pageID) }
      var dropped: [String] = [], notDirect: [String] = [], split: [String] = [], inPage: [String] = []
      var checkedRounds = 0, firstCommitOff: String?
      for round in 0..<6 {
        let fromPage = round % 2 == 0
        if fromPage {
          await d.e2eSelectTab(id: pageID)
          try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, pageID) }
          await ctx.sleep(0.3)  // Past the 100 ms page refresh the switch asked for, which nothing here can see.
        }
        let delay: Double? = [0, 0.04, nil][round % 3]
        let typed = "https://e2e-own-\(round).test/x"
        if let delay {
          await E2EInput.press("t", modifiers: .command, in: w)
          if delay > 0 {
            // Intentional typing-cadence gap (40 ms) between ⌘T release and typing.
            await ctx.sleep(delay)
          }
          await E2EInput.type(typed, in: w)
        } else {
          for event in Self.keyEvents("t", modifiers: .command, in: w) + typed.flatMap({ Self.keyEvents($0, in: w) }) {
            E2EInput.dispatch(event)
          }
        }
        let tag = "\(delay.map { "\(Int($0 * 1000)) ms" } ?? "queued") \(fromPage ? "page" : "new page")"
        let complete = await ctx.poll(timeout: 3) { c.e2eCommandBarText == typed }
        let session = system.env.modals.modalID
        if !complete { dropped.append("\(tag): \(c.e2eCommandBarText)") }
        if !system.env.isEmbeddedNewPageSearch(system.env.modals.modal) { inPage.append("\(tag): \(system.env.modals.modal?.screenName ?? "none")") }
        if let opening = system.monitor.lastCommandBarOpening, opening.session == session {
          if !opening.focusedInHandler || opening.heldForField > 0 || opening.heldForPage > 0 {
            notDirect.append("\(tag): focused in handler \(opening.focusedInHandler), held \(opening.heldForPage)/\(opening.heldForField)")
          }
        } else {
          notDirect.append("\(tag): no opening recorded")
        }
        switch await Self.awaitCommandBarFirstCommit(session: session, ctx: ctx) {
        case .unavailable(let why): firstCommitOff = why
        case .pending: split.append("\(tag): no commit recorded within 1 s")
        case .recorded(problem: .none): checkedRounds += 1
        case .recorded(problem: let problem?): checkedRounds += 1; split.append("\(tag): \(problem)")
        case .unattributable: break
        }
        // Esc clears the text, then gives the New Page up for the page before it.
        for _ in 0..<3 where c.e2eIsCommandBarOpen {
          let hadText = !c.e2eCommandBarText.isEmpty
          await E2EInput.press(.escape, in: w)
          if hadText {
            _ = await ctx.poll(timeout: 1) { !c.e2eIsCommandBarOpen || c.e2eCommandBarText.isEmpty }
          } else {
            _ = await ctx.poll(timeout: 0.3) { !c.e2eIsCommandBarOpen }
          }
        }
        try await ctx.waitUntil("Esc gives the New Page up", timeout: 3) { !c.e2eIsCommandBarOpen }
        await ctx.sleep(0.3)  // Past the page refresh Esc asked for: right after it, ⌘T's own waits 100 ms.
      }
      ctx.expect(inPage.isEmpty, "⌘T opened the New Page's own search, not the floating bar", inPage.joined(separator: " | "))
      ctx.expect(dropped.isEmpty, "every round kept every typed letter", dropped.joined(separator: " | "))
      ctx.expect(notDirect.isEmpty, "⌘T's handler focused the page's field: typed keys went straight in", notDirect.joined(separator: " | "))
      if let firstCommitOff {
        ctx.log("first commit not checked: \(firstCommitOff)")
      } else {
        ctx.expect(checkedRounds > 0, "the first commit was checked in at least one round", "every round's typing came before it")
        ctx.expect(split.isEmpty, "the first commit had the field and its New Page together", split.joined(separator: " | "))
      }
    }

    // The keys for the two searches: ⌘J opens the floating bar over the page you're on in both styles, also while one of
    // the page's fields has the keyboard (the field has it first, and passes it on), and closes it again;
    // ⌘T opens a New Page with its own search, where ⌘J never opens a bar over it: in Classic it keeps the caret in that
    // search's field, what's typed kept, and in Modern leaves and brings back that search; in Modern, Space opens the
    // floating bar too. ⇧⌘T reopens a closed page in both, as in Chrome.
    s.test("command bar: ⌘J opens the quick search over a page and closes it again in Classic and Modern, ⌘T the New Page's own search (⌘J there: Classic stays in its field, Modern leaves and brings it back), Space the quick search in Modern",
           timeout: 120, requires: web) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = system.env
      let savedMode = env.shortcuts.mappingMode
      ctx.onCleanup {
        env.modals.dismiss()
        env.setMappingMode(savedMode)
      }
      let pageID = await d.e2eCreateTab(url: try ctx.fixture("/keyboard/typing.html"), workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, pageID) }
      let b = try ctx.unwrap(d.e2eBrowser(tabID: pageID), "page browser")
      _ = try await ctx.waitForJS(b, "document.readyState === 'complete'", timeout: 10)

      /// The floating bar is up over the loaded page: not a New Page, not the New Page's own search.
      @MainActor func expectQuickSearch(_ what: String) async throws {
        try await ctx.waitUntil("\(what): a bar opens", timeout: 3) { c.e2eIsCommandBarOpen }
        let modal = env.modals.modal
        var overPage = false
        if case .lazySearch(let request)? = modal { overPage = !request.createLastTab }
        ctx.expect(overPage && !env.isEmbeddedNewPageSearch(modal), "\(what): the quick search (the floating bar)",
                   modal?.screenName ?? "none")
        ctx.expect(app.focusedTab?.id.uuidString == pageID, "\(what): over the page it was pressed on")
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("\(what): Esc closes it", timeout: 3) { !c.e2eIsCommandBarOpen }
        ctx.expect(app.focusedTab?.id.uuidString == pageID, "\(what): the page is still there")
        try await UISuites().windowAtRest(ctx, "\(what): after Esc", in: w)
      }

      /// ⌘T: a New Page with its own search; Esc steps back to the page.
      @MainActor func expectNewPage(_ what: String) async throws {
        await E2EInput.press("t", modifiers: .command, in: w)
        try await ctx.waitUntil("\(what): a bar opens", timeout: 3) { c.e2eIsCommandBarOpen }
        ctx.expect(env.isEmbeddedNewPageSearch(env.modals.modal) && app.focusedTab?.isNewPage == true,
                   "\(what): ⌘T opens a New Page with its own search", env.modals.modal?.screenName ?? "none")
        for _ in 0..<3 where c.e2eIsCommandBarOpen {
          let hadText = !c.e2eCommandBarText.isEmpty
          await E2EInput.press(.escape, in: w)
          if hadText {
            _ = await ctx.poll(timeout: 1) { !c.e2eIsCommandBarOpen || c.e2eCommandBarText.isEmpty }
          } else {
            _ = await ctx.poll(timeout: 0.3) { !c.e2eIsCommandBarOpen }
          }
        }
        try await ctx.waitUntil("\(what): Esc gives the New Page up", timeout: 3) { app.focusedTab?.id.uuidString == pageID }
        try await UISuites().windowAtRest(ctx, "\(what): after New Page Esc", in: w)
      }

      /// With the caret in the New Page's own field (the page's own keys, as a page's field passes them on): the quick
      /// search's key stays in that field under Classic (no bar over it, its words and caret kept), and under Modern that field's own
      /// (it leaves it, cleared, and again brings it back); ⌘L the field itself, its text selected, ⌘T with text kept, ⌘W
      /// done with the New Page and its search.
      @MainActor func keysInTheNewPagesField(_ what: String, mode: ShortcutMappingMode, quick: (Character, NSEvent.ModifierFlags)) async throws {
        await E2EInput.press("t", modifiers: .command, in: w)
        try await ctx.waitUntil("\(what): the New Page's own search", timeout: 3) { env.isEmbeddedNewPageSearch(env.modals.modal) }
        let newPage = app.focusedTab?.id
        try await ctx.waitUntil("\(what): field focused", timeout: 3) {
          (w.firstResponder as? NSTextView).map(CommandBarFieldRegistry.isCommandBarFieldEditor) == true
        }
        await E2EInput.type("git", in: w)
        let typed = await ctx.poll(timeout: 2) { c.e2eCommandBarText == "git" }
        ctx.expect(typed, "\(what): typed into the New Page's own field", c.e2eCommandBarText)
        await E2EInput.press(quick.0, modifiers: quick.1, in: w)
        if mode == .modern {
          let left = await ctx.poll(timeout: 2) { env.modals.modal == nil }
          ctx.expect(left && app.focusedTab?.id == newPage, "\(what): the quick search's key in the New Page's field leaves it, no second bar",
                     env.modals.modal?.screenName ?? "none")
          await E2EInput.press(quick.0, modifiers: quick.1, in: w)
          let back = await ctx.poll(timeout: 3) { env.isEmbeddedNewPageSearch(env.modals.modal) && !env.floatingLazySearchShown }
          ctx.expect(back && c.e2eCommandBarText == "", "\(what): again, its own search back, cleared as it left", c.e2eCommandBarText)
          try await ctx.waitUntil("\(what): field focused again", timeout: 3) {
            (w.firstResponder as? NSTextView).map(CommandBarFieldRegistry.isCommandBarFieldEditor) == true
          }
          await E2EInput.type("git", in: w)
          let retyped = await ctx.poll(timeout: 2) { c.e2eCommandBarText == "git" }
          ctx.expect(retyped, "\(what): typed into it again", c.e2eCommandBarText)
        } else {
          _ = await ctx.poll(timeout: 0.3) {
            !env.isEmbeddedNewPageSearch(env.modals.modal) || env.floatingLazySearchShown || app.focusedTab?.id != newPage
          }
          ctx.expect(env.isEmbeddedNewPageSearch(env.modals.modal) && !env.floatingLazySearchShown && app.focusedTab?.id == newPage,
                     "\(what): the quick search's key in the New Page's field stays there, no bar over it", env.modals.modal?.screenName ?? "none")
          await E2EInput.type("s", in: w)
          let kept = await ctx.poll(timeout: 2) { c.e2eCommandBarText == "gits" }
          ctx.expect(kept, "\(what): its words and caret kept (typing goes on after them)", c.e2eCommandBarText)
        }
        try await UISuites().windowAtRest(ctx, "\(what): before ⌘L", in: w)
        await E2EInput.press("l", modifiers: .command, in: w)
        try await ctx.waitUntil("\(what): ⌘L selects field text", timeout: 3) {
          env.isEmbeddedNewPageSearch(env.modals.modal) &&
            (w.firstResponder as? NSTextView).map { $0.selectedRange().length == ($0.string as NSString).length } == true
        }
        ctx.expect(env.isEmbeddedNewPageSearch(env.modals.modal) && app.focusedTab?.id == newPage,
                   "\(what): ⌘L in the field: the New Page's field is its address field", env.modals.modal?.screenName ?? "none")
        await E2EInput.type("hub", in: w)
        let replaced = await ctx.poll(timeout: 2) { c.e2eCommandBarText == "hub" }
        ctx.expect(replaced, "\(what): ⌘L selected the field's text (typing replaced it)", c.e2eCommandBarText)
        await E2EInput.press("t", modifiers: .command, in: w)
        _ = await ctx.poll(timeout: 0.3) {
          !env.isEmbeddedNewPageSearch(env.modals.modal) || app.focusedTab?.id != newPage || c.e2eCommandBarText != "hub"
        }
        ctx.expect(env.isEmbeddedNewPageSearch(env.modals.modal) && app.focusedTab?.id == newPage && c.e2eCommandBarText == "hub",
                   "\(what): ⌘T in the field with text: the New Page and its words stay", c.e2eCommandBarText)
        await E2EInput.press("w", modifiers: .command, in: w)
        let done = await ctx.poll(timeout: 3) { app.focusedTab?.id != newPage && !c.e2eIsCommandBarOpen }
        ctx.expect(done, "\(what): ⌘W in the field: done with the New Page, its search with it",
                   "\(app.focusedTab?.url?.absoluteString ?? "none"), \(env.modals.modal?.screenName ?? "none")")
        await d.e2eSelectTab(id: pageID)
        try await ctx.waitUntil("\(what): page displayed", timeout: 10) { ctx.isDisplayed(d, w, pageID) }
        try await UISuites().windowAtRest(ctx, "\(what): page at rest", in: w)
      }

      for mode in [ShortcutMappingMode.classic, .modern] {
        env.setMappingMode(mode)
        try await UISuites().windowAtRest(ctx, "\(mode): mapping mode settled", in: w)
        await d.e2eSelectTab(id: pageID)
        try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, pageID) }
        let quick: (Character, NSEvent.ModifierFlags) = ("j", .command)
        let name = "⌘J"
        ctx.expectEqual(env.shortcuts.hintShortcut(for: .lazySearch),
                        mode == .classic ? Shortcut("j", .command) : Shortcut(.space), "\(mode): the quick search's key shown")
        ctx.expectEqual(env.shortcuts.hintShortcut(for: .reopenClosedPage), Shortcut("t", [.command, .shift]),
                        "\(mode): Reopen closed page's key, Chrome's ⇧⌘T")
        // Over the loaded page, the page not typing.
        w.makeFirstResponder(nil)
        try await ctx.waitUntil("first responder cleared", timeout: 2) { w.firstResponder === w || w.firstResponder == nil }
        await E2EInput.press(quick.0, modifiers: quick.1, in: w)
        try await expectQuickSearch("\(mode) \(name) over the page")
        // Pressed again with the bar's field typing: it closes, the page as it was.
        await E2EInput.press(quick.0, modifiers: quick.1, in: w)
        try await ctx.waitUntil("\(mode) \(name): a bar opens", timeout: 3) { c.e2eIsCommandBarOpen }
        try await ctx.waitUntil("\(mode) \(name): bar field focused", timeout: 3) {
          (w.firstResponder as? NSTextView).map(CommandBarFieldRegistry.isCommandBarFieldEditor) == true
        }
        await E2EInput.press(quick.0, modifiers: quick.1, in: w)
        try await ctx.waitUntil("\(mode) \(name) again: the bar closes", timeout: 3) { !c.e2eIsCommandBarOpen }
        ctx.expect(app.focusedTab?.id.uuidString == pageID, "\(mode) \(name) again: the page is still there")
        try await UISuites().windowAtRest(ctx, "\(mode) \(name): bar closed", in: w)
        // While a field of the page has the keyboard.
        _ = try await ctx.waitForJS(b, "(() => { const f = document.querySelector('input, textarea') || document.body.appendChild(document.createElement('input')); f.focus(); return document.activeElement === f })()", timeout: 5)
        try await ctx.waitUntil("page field focused", timeout: 3) { b.state.isEditableFocused }
        await E2EInput.press(quick.0, modifiers: quick.1, in: w)
        try await expectQuickSearch("\(mode) \(name) while the page's field is typed in")
        try await expectNewPage("\(mode)")
        try await keysInTheNewPagesField("\(mode)", mode: mode, quick: quick)
        if mode == .modern {
          // Space types into a page's field: the page's field let go of first.
          _ = try await ctx.waitForJS(b, "(document.activeElement && document.activeElement.blur(), true)", timeout: 5)
          w.makeFirstResponder(nil)
          try await ctx.waitUntil("page field blurred", timeout: 3) { !b.state.isEditableFocused }
          await E2EInput.press(.space, in: w)
          try await expectQuickSearch("Modern Space over the page")
        }
      }
      await d.e2eCloseTab(id: pageID)
    }

    // The New Page's own search is that page's, in its pane: the page leaving the pane takes it away (nothing hidden stays
    // up, ⌘T then opens a New Page again); with the keyboard in the other pane's page, that page's Esc and keys are its
    // own; a parked search (the other pane's New Page has the session) takes no click but brings its session back, and
    // its rows still scroll; the Side Page's New Page's ⌘ keys act on it, never main's page; the split closing takes its
    // search away.
    s.test("command bar: the New Page's own search is its page's (a page from the sidebar, the other pane's keys, a parked search)",
           timeout: 240, requires: web.union([.foreground])) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = system.env
      ctx.onCleanup { env.modals.dismiss() }
      let url = try ctx.fixture("/keyboard/typing.html")
      let pageID = await d.e2eCreateTab(url: url, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, pageID) }

      /// The New Page search host showing `pane`'s page.
      @MainActor func host(inSide: Bool) -> NewPageSearchHost? {
        func find(_ view: NSView) -> NewPageSearchHost? {
          if let host = view as? NewPageSearchHost, host.inSide == inSide, host.window != nil, !host.isHiddenOrHasHiddenAncestor { return host }
          for sub in view.subviews { if let hit = find(sub) { return hit } }
          return nil
        }
        return w.contentView.flatMap(find)
      }
      /// The New Page's own search is up, for `page`.
      @MainActor func ownSearch(for page: UUID?) -> Bool {
        guard env.isEmbeddedNewPageSearch(env.modals.modal), case .lazySearch(let request)? = env.modals.modal else { return false }
        return request.newPageID == page
      }

      // 1. The page taken from the sidebar (its row's selection) while the New Page's search has words: nothing stays up
      // hidden, and ⌘T opens a New Page with its own search.
      await E2EInput.press("t", modifiers: .command, in: w)
      try await ctx.waitUntil("⌘T: the New Page's own search", timeout: 3) { ownSearch(for: app.focusedTab?.id) }
      let firstNewPage = app.focusedTab?.id
      try await ctx.waitUntil("New Page field focused", timeout: 3) {
        (w.firstResponder as? NSTextView).map(CommandBarFieldRegistry.isCommandBarFieldEditor) == true
      }
      await E2EInput.type("abc", in: w)
      _ = await ctx.poll(timeout: 2) { c.e2eCommandBarText == "abc" }
      await d.e2eSelectTab(id: pageID)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, pageID) }
      let gone = await ctx.poll(timeout: 2) { env.modals.modal == nil }
      ctx.expect(gone, "the page from the sidebar: the New Page's search went with its page", env.modals.modal?.screenName ?? "none")
      await E2EInput.press("t", modifiers: .command, in: w)
      let again = await ctx.poll(timeout: 3) { ownSearch(for: app.focusedTab?.id) && app.focusedTab?.isNewPage == true }
      ctx.expect(again, "then ⌘T: a New Page with its own search", "\(app.focusedTab?.url?.absoluteString ?? "none"), \(env.modals.modal?.screenName ?? "none")")
      await E2EInput.type("x", in: w)
      let typedThere = await ctx.poll(timeout: 2) { c.e2eCommandBarText == "x" }
      ctx.expect(typedThere, "and its field takes the keys", c.e2eCommandBarText)
      ctx.log("first New Page \(firstNewPage?.uuidString ?? "-"), now \(app.focusedTab?.id.uuidString ?? "-")")
      for _ in 0..<3 where c.e2eIsCommandBarOpen {
        let hadText = !c.e2eCommandBarText.isEmpty
        await E2EInput.press(.escape, in: w)
        if hadText {
          _ = await ctx.poll(timeout: 1) { !c.e2eIsCommandBarOpen || c.e2eCommandBarText.isEmpty }
        } else {
          _ = await ctx.poll(timeout: 0.3) { !c.e2eIsCommandBarOpen }
        }
      }
      try await ctx.waitUntil("back on the page", timeout: 3) { app.focusedTab?.id.uuidString == pageID }

      // 2. Split: the New Page's own search in main with words, a page in the Side Page with the keyboard. Esc is that
      // page's (the New Page keeps its words), and Dew's keys work there.
      let side = try ctx.unwrap(app.actions.createTab(in: app.currentWorkspace, url: url, switchToTab: true, displayInSideView: true), "side page")
      try await ctx.waitUntil("side page shown", timeout: 10) { app.currentWorkspace?.secondaryTab === side }
      try await ctx.waitUntil("side browser", timeout: 10) { d.e2eBrowser(tabID: side.id.uuidString) != nil }
      let sideBrowser = try ctx.unwrap(d.e2eBrowser(tabID: side.id.uuidString), "side browser")
      _ = try await ctx.waitForJS(sideBrowser, "document.readyState === 'complete'", timeout: 10)
      _ = try await ctx.js(sideBrowser, "(window.__escapes = 0, document.addEventListener('keydown', e => { if (e.key === 'Escape') window.__escapes++ }, true), true)")
      _ = app.setKeyboardFocus(.primary)
      try await UISuites().windowAtRest(ctx, "primary focused", in: w)
      await E2EInput.press("t", modifiers: .command, in: w)
      try await ctx.waitUntil("⌘T in main: the New Page's own search", timeout: 3) { ownSearch(for: app.currentWorkspace?.primaryTab?.id) }
      let mainNewPage = app.currentWorkspace?.primaryTab
      try await ctx.waitUntil("main New Page field focused", timeout: 3) {
        (w.firstResponder as? NSTextView).map(CommandBarFieldRegistry.isCommandBarFieldEditor) == true
      }
      await E2EInput.type("git", in: w)
      _ = await ctx.poll(timeout: 2) { c.e2eCommandBarText == "git" }
      ctx.expect(app.setKeyboardFocus(.secondary), "the keyboard to the Side Page's page")
      _ = try await ctx.waitForJS(sideBrowser, "(() => { const f = document.querySelector('input, textarea') || document.body.appendChild(document.createElement('input')); f.focus(); return document.activeElement === f })()", timeout: 5)
      try await ctx.waitUntil("side field focused", timeout: 3) { sideBrowser.state.isEditableFocused }
      await E2EInput.press(.escape, in: w)
      let reached = await ctx.poll(timeout: 2) { ((try? await ctx.js(sideBrowser, "window.__escapes"))?.double ?? 0) >= 1 }
      ctx.expect(reached, "Esc in the Side Page's page reaches that page")
      ctx.expect(app.currentWorkspace?.primaryTab === mainNewPage && mainNewPage?.isNewPage == true, "the New Page stays in main")
      ctx.expect(host(inSide: false)?.search?.model.searchText == "git", "with its words",
                 host(inSide: false)?.search?.model.searchText ?? "no field")
      ctx.expect(!env.isEmbeddedNewPageSearch(env.modals.modal), "nothing of it over the page with the keyboard",
                 env.modals.modal?.screenName ?? "none")
      await E2EInput.press("j", modifiers: .command, in: w)
      let quick = await ctx.poll(timeout: 2) { env.floatingLazySearchShown }
      ctx.expect(quick, "⌘J in the Side Page's page: the quick search", env.modals.modal?.screenName ?? "none")
      env.modals.dismiss()
      try await ctx.waitUntil("quick search dismissed", timeout: 3) { env.modals.modal == nil }

      // 3. Parked: a New Side Page's search takes the session; a click on main's parked field brings main's back (its
      // words), and nothing is picked or given up.
      await d.e2eCloseTab(id: side.id.uuidString)
      try await ctx.waitUntil("side tab closed", timeout: 3) { app.currentWorkspace?.secondaryTab !== side }
      _ = app.setKeyboardFocus(.primary)
      if !ownSearch(for: mainNewPage?.id) { env.restoreEmbeddedNewPageSearch() }
      try await ctx.waitUntil("main's own search", timeout: 3) { ownSearch(for: mainNewPage?.id) }
      env.newPageCommand(inSide: true)
      try await ctx.waitUntil("a New Side Page's own search", timeout: 3) { ownSearch(for: app.currentWorkspace?.secondaryTab?.id) }
      let sideNewPage = app.currentWorkspace?.secondaryTab
      try await ctx.waitUntil("parked search mounted", timeout: 3) { host(inSide: false)?.search != nil }
      try await UISuites().windowAtRest(ctx, "parked search at rest", in: w)
      let parked = try ctx.unwrap(host(inSide: false), "main's New Page")
      let field = try ctx.unwrap(parked.search, "main's parked field")
      let point = field.convert(NSPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil)
      await ParkedClick.click(point, in: w)
      let moved = await ctx.poll(timeout: 3) { ownSearch(for: mainNewPage?.id) }
      ctx.expect(moved, "a click on the parked field: main's own search back", env.modals.modal?.screenName ?? "none")
      ctx.expect(parked.search?.model.searchText == "git", "with its words", parked.search?.model.searchText ?? "no field")
      ctx.expect(mainNewPage?.isNewPage == true && app.currentWorkspace?.primaryTab === mainNewPage, "nothing picked in main")
      ctx.expect(app.currentWorkspace?.secondaryTab === sideNewPage && sideNewPage?.isNewPage == true, "the Side New Page stays")

      // 4. Parked with more rows than shown: the scroll wheel over them still scrolls them (only a press is the page's).
      var rowsShown = 0
      for letter in ["e", "a", "o", "s"] where rowsShown < 7 {
        await E2EInput.press("a", modifiers: .command, in: w)
        await E2EInput.type(letter, in: w)
        _ = await ctx.poll(timeout: 2) {
          parked.search?.model.searchText == letter && (parked.search?.model.flatOptions.count ?? 0) >= 7
        }
        rowsShown = parked.search?.model.flatOptions.count ?? 0
      }
      ctx.expect(rowsShown >= 7, "7 or more rows in main's search (\(rowsShown))")
      env.newPageCommand(inSide: true)
      try await ctx.waitUntil("the Side New Page's search again: main's parked", timeout: 3) { ownSearch(for: sideNewPage?.id) }
      try await ctx.waitUntil("parked rows laid out", timeout: 3) { parked.cardFrames.rows != nil }
      try await UISuites().windowAtRest(ctx, "parked rows at rest", in: w)
      @MainActor func list(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, let doc = scroll.documentView, doc.frame.height > scroll.contentView.bounds.height + 1,
           !scroll.isHiddenOrHasHiddenAncestor { return scroll }
        for sub in view.subviews { if let hit = list(in: sub) { return hit } }
        return nil
      }
      if let search = parked.search, let rows = parked.cardFrames.rows, let scroller = list(in: search) {
        let before = scroller.contentView.bounds.origin.y
        let center = parked.convert(NSPoint(x: rows.midX, y: rows.midY), to: nil)
        for _ in 0..<6 {
          E2EInput.scroll(dy: -40, at: center, in: w)
          if await ctx.poll(timeout: 0.1, interval: 0.02, { abs(scroller.contentView.bounds.origin.y - before) > 4 }) { break }
        }
        let scrolled = await ctx.poll(timeout: 2) { abs(scroller.contentView.bounds.origin.y - before) > 4 }
        ctx.expect(scrolled, "the wheel over the parked rows scrolls them", "\(before) → \(scroller.contentView.bounds.origin.y)")
        ctx.expect(ownSearch(for: sideNewPage?.id), "and leaves the session where it is", env.modals.modal?.screenName ?? "none")
      } else {
        ctx.expect(false, "main's parked rows, scrollable", "rows \(String(describing: parked.cardFrames.rows))")
      }
      env.modals.dismiss()
      if let sideNewPage { await d.e2eCloseTab(id: sideNewPage.id.uuidString) }
      if let mainNewPage { await d.e2eCloseTab(id: mainNewPage.id.uuidString) }

      // 5. The Side Page's New Page beside main's loaded page: ⌘L in its field is its own field (never main's address bar),
      // ⌘W closes it (never main's page).
      @MainActor func open(_ tab: BrowserTab?) -> Bool { tab.map { t in app.currentWorkspace?.tabs.contains { $0 === t } == true } ?? false }
      await d.e2eSelectTab(id: pageID)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, pageID) }
      let mainPage = app.currentWorkspace?.primaryTab
      _ = app.setKeyboardFocus(.primary)
      try await UISuites().windowAtRest(ctx, "primary focused", in: w)
      env.newPageCommand(inSide: true)
      try await ctx.waitUntil("a New Side Page's own search beside the page", timeout: 3) { ownSearch(for: app.currentWorkspace?.secondaryTab?.id) }
      let sideBeside = app.currentWorkspace?.secondaryTab
      try await ctx.waitUntil("side New Page field focused", timeout: 3) {
        (w.firstResponder as? NSTextView).map(CommandBarFieldRegistry.isCommandBarFieldEditor) == true
      }
      await E2EInput.type("doc", in: w)
      _ = await ctx.poll(timeout: 2) { c.e2eCommandBarText == "doc" }
      await E2EInput.press("l", modifiers: .command, in: w)
      _ = await ctx.poll(timeout: 0.5) { !ownSearch(for: sideBeside?.id) || c.e2eCommandBarText != "doc" }
      ctx.expect(ownSearch(for: sideBeside?.id) && c.e2eCommandBarText == "doc", "Side ⌘L: the Side New Page's own field, its words",
                 "\(env.modals.modal?.screenName ?? "none"): \(c.e2eCommandBarText)")
      await E2EInput.press("w", modifiers: .command, in: w)
      let sideClosed = await ctx.poll(timeout: 3) { !open(sideBeside) }
      ctx.expect(sideClosed, "Side ⌘W: done with the Side New Page")
      ctx.expect(open(mainPage) && app.currentWorkspace?.primaryTab === mainPage, "main's page stays, still in main")
      ctx.expect(!env.isNewPageSearchSession(env.modals.modal), "its search went with it", env.modals.modal?.screenName ?? "none")

      // 6. The split closed while the Side New Page's search has words: its search goes, nothing stays up hidden.
      env.modals.dismiss()
      env.newPageCommand(inSide: true)
      try await ctx.waitUntil("a New Side Page's own search", timeout: 3) { ownSearch(for: app.currentWorkspace?.secondaryTab?.id) }
      let sideToHide = app.currentWorkspace?.secondaryTab
      try await ctx.waitUntil("side New Page field focused", timeout: 3) {
        (w.firstResponder as? NSTextView).map(CommandBarFieldRegistry.isCommandBarFieldEditor) == true
      }
      await E2EInput.type("x", in: w)
      _ = await ctx.poll(timeout: 2) { c.e2eCommandBarText == "x" }
      app.toggleSplitScreen()
      try await ctx.waitUntil("the split closed", timeout: 3) { !app.sidePageShown }
      let hidden = await ctx.poll(timeout: 2) { env.modals.modal == nil }
      ctx.expect(hidden, "the split closed: the Side New Page's search went", env.modals.modal?.screenName ?? "none")
      ctx.expect(open(sideToHide), "the Side New Page itself isn't discarded")
      // New Side Page with the split closed: that Side New Page comes back into view, with its own search.
      env.newPageCommand(inSide: true)
      let back = await ctx.poll(timeout: 3) { app.sidePageShown && ownSearch(for: sideToHide?.id) }
      ctx.expect(back && app.currentWorkspace?.secondaryTab === sideToHide, "New Side Page, split closed: the split opens on it, its own search",
                 "shown \(app.sidePageShown), \(env.modals.modal?.screenName ?? "none")")
      env.modals.dismiss()
      if let sideToHide { await d.e2eCloseTab(id: sideToHide.id.uuidString) }
      await d.e2eCloseTab(id: pageID)
    }

    s.test("command bar: ⌘T's first frame has the New Page, the page left behind hidden after it", timeout: 90,
           requires: web.union([.inProcessGPU, .captures])) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      defer { AppState.defersEngineUntilCommitted = true }
      let pageID = await d.e2eCreateTab(url: try ctx.fixture("/keyboard/typing.html"), workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, pageID) }
      let b = try ctx.unwrap(d.e2eBrowser(tabID: pageID), "page browser")
      // Red once the fixture itself is in: a check that saw a body could still be on the tab's first blank page, which
      // the fixture's document then replaced (the body was null right after it).
      _ = try await ctx.waitForJS(b, "location.pathname.endsWith('/keyboard/typing.html') && document.readyState === 'complete' && !!document.body && (document.body.innerHTML = '', document.documentElement.style.background = document.body.style.background = 'rgb(220, 0, 0)', true)", timeout: 10)
      // Where the card shows (its field's row and the rows under it), and a corner of the page below it.
      await E2EInput.press("t", modifiers: .command, in: w)
      try await ctx.waitUntil("the bar's field", timeout: 3) { CommandBarFieldRegistry.field?.window === w }
      let field = try ctx.unwrap(CommandBarFieldRegistry.field.map { $0.convert($0.bounds, to: nil) }, "the field's frame")
      let cardRegion = NSRect(x: field.minX, y: field.minY - 40, width: field.width, height: field.height + 40)
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("Esc closes the command bar", timeout: 3) { !c.e2eIsCommandBarOpen }
      // The page's own red (220, 0, 0): never the New Page's backdrop, whose art can be an orange sun at that corner.
      func isRed(_ sample: E2EScreenSampler.Sample) -> Bool { sample.r - max(sample.g, sample.b) > 100 && max(sample.g, sample.b) < 80 }

      for defers in [true, false] {
        AppState.defersEngineUntilCommitted = defers
        let label = defers ? "hidden after the first frame" : "hidden in ⌘T's handler"
        let (frames, passes) = try await Self.cardFrames(ctx, d, w, c, system, pageID: pageID, page: b, cardRegion: cardRegion)
        let opening = try ctx.unwrap(system.monitor.lastCommandBarOpening, "the opening")
        // The pass that committed the New Page and the card: just before its commit, and just after.
        let commit = try ctx.unwrap(opening.commitPoint, "the card's commit point")
        let beforeCommit = try ctx.unwrap(passes.last { !$0.afterCommit && $0.time <= commit }, "the pass before the commit")
        let afterCommit = try ctx.unwrap(passes.first { $0.afterCommit && $0.time >= commit }, "the pass after the commit")
        ctx.expect(beforeCommit.pageVisible == defers, "\(label): the page left behind \(defers ? "still shown" : "already hidden") as the window commits")
        ctx.expect(!afterCommit.pageVisible, "\(label): hidden right after that commit, in the same pass (not by the 100 ms refresh)")
        let onScreen = try ctx.unwrap(E2EScreenSampler.firstChange(in: frames.map(\.card), before: opening.keyTimestamp), "the card reached the screen")
        let before = try ctx.unwrap(frames.last { $0.card.time < opening.keyTimestamp }?.corner, "the page's corner before ⌘T")
        let after = frames.filter { $0.card.time >= onScreen }
        ctx.log("\(label): card on screen \(String(format: "%.0f", (onScreen - opening.keyTimestamp) * 1000)) ms after ⌘T (commit point \(opening.commitPoint.map { String(format: "%.0f", ($0 - opening.keyTimestamp) * 1000) } ?? "-")); corner before \(before); \(frames.count) frames")
        ctx.log("\(label) frames: " + frames.map { "\(String(format: "%.0f", ($0.card.time - opening.keyTimestamp) * 1000)) card \($0.card) corner \($0.corner)" }.joined(separator: " | "))
        ctx.expect(isRed(before), "the page is red before ⌘T", "\(before)")
        ctx.expect(!after.isEmpty && !after.contains { isRed($0.corner) }, "\(label): from the card's first frame on, the New Page beside it, never the page left behind",
                   after.filter { isRed($0.corner) }.map { "\(String(format: "%.0f", ($0.card.time - opening.keyTimestamp) * 1000)) ms \($0.corner)" }.joined(separator: ", "))
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("Esc closes the command bar", timeout: 3) { !c.e2eIsCommandBarOpen }
      }
      await d.e2eCloseTab(id: pageID)
    }

    // ⌘ arrows in a page's field move the caret, and Dew runs nothing after: Chromium reports the move handled. The second
    // pass matches arrow keys whatever fn macOS gives them, so without that ⌘← would toggle the sidebar and ⌘↓ switch
    // workspace as the caret moved. Key events posted to the app: a ⌘ key reaches the page's view as a key equivalent,
    // which AppKit offers to a window whether or not it's key, so this runs in background mode too.
    s.test("arrows: ⌘← and ⌘↓ in a page's input, textarea and contenteditable move the caret, and Dew runs nothing after",
           timeout: 90, requires: web) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = system.env
      let saved = env.settings.settings
      ctx.onCleanup { env.settings.settings = saved; env.shortcuts.rebuild() }
      env.setMappingMode(.classic)
      env.settings.settings.shortcutPreference = .preferWebsite
      env.shortcuts.rebuild()
      let tree = try await ctx.workspace(d, "Arrows in fields", tree: [("fields", [])], urls: [try ctx.fixture("/keyboard/arrows.html")])
      await d.e2eSelectTab(id: tree["fields"])
      let b = try await ctx.readyBrowser(d, w, tree["fields"])
      let marker: CommandID = "e2eArrowsInFieldsMarker"
      // Field, caret placed at, ⌘← lands at, ⌘↓ lands at (offsets in the field's text).
      for (field, at, lineStart, textEnd) in [("line", 6, 0, 16), ("area", 15, 11, 33), ("ce", 3, 10, 31)] {
        for (name, key, expected) in [("⌘←", E2EInput.Key.leftArrow, lineStart), ("⌘↓", .downArrow, textEnd)] {
          try await ctx.focusField(field, in: b, window: w)
          _ = try await ctx.js(b, "window.__place('\(field)', \(at))")
          try await ctx.waitUntil("#\(field) has the keyboard", timeout: 4) {
            let snapshot = system.resolver.snapshot(for: w)
            return snapshot.responder == .webContent(.primary) && snapshot.editableFocused
          }
          let left = app.layout.showLeftPanel
          env.run(marker)
          await E2EInput.press(key, modifiers: .command, in: w)
          try await ctx.waitForJS(b, "window.__probe().caret === '\(expected):\(expected)'", timeout: 3)
          _ = await ctx.poll(timeout: 0.5) {
            env.lastExecutedCommandID != marker || app.layout.showLeftPanel != left || d.e2eCurrentWorkspaceID() != tree.ws
          }
          ctx.expectEqual(env.lastExecutedCommandID, marker, "#\(field) \(name): Dew ran nothing after the page")
          ctx.expectEqual(app.layout.showLeftPanel, left, "#\(field) \(name): the sidebar stayed")
          ctx.expectEqual(d.e2eCurrentWorkspaceID(), tree.ws, "#\(field) \(name): the workspace stayed")
          if app.layout.showLeftPanel != left { app.layout.showLeftPanel = left }
          if d.e2eCurrentWorkspaceID() != tree.ws { await d.e2eSelectWorkspace(id: tree.ws) }
        }
      }
    }
  }

  /// The page's engine visibility just before and just after Core Animation's commit, on each main run loop pass.
  struct CommitPass { var time: TimeInterval; var afterCommit: Bool; var pageVisible: Bool }

  /// ⌘T from `pageID`, with the window as the window server shows it captured back to back: for each frame that
  /// changed, the card's region and a corner of the page below it, read from that one frame; and the run loop's passes.
  @MainActor static func cardFrames(_ ctx: E2EContext, _ d: any E2EShellDriving, _ w: NSWindow, _ c: any E2ECommandDriving, _ system: CommandSystem,
                                    pageID: String, page b: any BrowserHandle, cardRegion: NSRect)
    async throws -> (frames: [(card: E2EScreenSampler.Sample, corner: E2EScreenSampler.Sample)], passes: [CommitPass]) {
    await d.e2eSelectTab(id: pageID)
    try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, pageID) }
    await ctx.sleep(0.3)  // Past the 100 ms page refresh the switch asked for, which nothing here can see.
    let pageFrame = b.view.convert(b.view.bounds, to: nil)
    let corner = NSRect(x: pageFrame.minX + 20, y: pageFrame.minY + 20, width: 40, height: 40)
    // Left of the card (822 pt wide around its field), so the glass never covers it.
    ctx.expect(corner.maxX < cardRegion.minX - 60, "the page's corner is beside the card", "corner \(corner), field row \(cardRegion)")
    let both = cardRegion.union(corner)
    let runtime = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state").runtime
    let page = try ctx.unwrap(UUID(uuidString: pageID), "the page's id")
    let passes = Passes()
    let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
    let observers = [(false, 1_999_000), (true, 2_000_100)].map { afterCommit, order in
      CFRunLoopObserverCreateWithHandler(nil, activities, true, order) { _, _ in
        MainActor.assumeIsolated {
          passes.list.append(CommitPass(time: ProcessInfo.processInfo.systemUptime, afterCommit: afterCommit, pageVisible: runtime.visibleTabIDs.contains(page)))
        }
      }!
    }
    let sampler = try ctx.unwrap(E2EScreenSampler(window: w, rect: both, keepsImages: true), "window sampler")
    for observer in observers { CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes) }
    try await ctx.firstCapture(sampler, settle: 0.1)
    for event in keyEvents("t", modifiers: .command, in: w) { E2EInput.dispatch(event) }
    let opened = await ctx.poll(timeout: 3) { c.e2eIsCommandBarOpen }
    if opened {
      _ = await ctx.poll(timeout: 2) { system.monitor.lastCommandBarOpening?.commitPoint != nil }
      await ctx.sleep(0.4)  // Frames past the 100 ms page refresh: the page left behind must not come back in them.
    }
    for observer in observers { CFRunLoopObserverInvalidate(observer) }
    let samples = sampler.stop()
    try ctx.require(opened, "the bar is open")
    let frames = samples.compactMap { frame -> (card: E2EScreenSampler.Sample, corner: E2EScreenSampler.Sample)? in
      guard let image = frame.image, let card = E2EScreenSampler.mean(of: image, part: cardRegion, of: both, at: frame.time),
            let beside = E2EScreenSampler.mean(of: image, part: corner, of: both, at: frame.time) else { return nil }
      return (card, beside)
    }
    return (frames, passes.list)
  }

  /// A key's press and release (with its modifiers' flagsChanged around it), to post in one go.
  @MainActor static func keyEvents(_ character: Character, modifiers: NSEvent.ModifierFlags = [], in w: NSWindow) -> [NSEvent] {
    E2EInput.Key.character(character).map { keyEvents($0, modifiers: modifiers, in: w) } ?? []
  }

  @MainActor static func keyEvents(_ key: E2EInput.Key, modifiers: NSEvent.ModifierFlags = [], in w: NSWindow) -> [NSEvent] {
    let command = modifiers.contains(.command)
    return [command ? E2EInput.flagsChanged(.command, keyCode: UInt16(kVK_Command), in: w) : nil,
            E2EInput.keyEvent(.keyDown, key: key, modifiers: modifiers, in: w),
            E2EInput.keyEvent(.keyUp, key: key, modifiers: modifiers, in: w),
            command ? E2EInput.flagsChanged([], keyCode: UInt16(kVK_Command), in: w) : nil].compactMap { $0 }
  }
}

#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// KeyboardTypingSuites' ⌘T first-commit check: the first Core Animation commit after ⌘T opened the command bar
// (`CommandBarCommits.firstCommit`, kept under E2E) held the bar, shown and laid out, and the main card already showing
// the New Page it opened with, with no pass of the root or the sidebar's rows left for a later commit. Before that, the
// key's handler laid out only the bar, and the page came a commit later (two screen updates ~100-160 ms apart, where
// one is the aim).
//
// Keys queued behind ⌘T can all be handled before that commit, and each marks the bar for layout too, so a commit with
// typed keys and the bar left for layout can't say whose layout is pending: that round is reported unattributable (not
// checked, logged), never passed. A bar left unlaid with no key typed before the commit fails.
//
// The New Page is the window's own: New Page's backdrop in a regular window, the incognito New Page (no backdrop, no
// wallpaper) in an incognito one, so the check holds in whichever workspace the test runs.
extension CommandTrackSuites {
  /// The opening `session`'s first commit as recorded; `.unavailable` when the app records none in this run (a perf
  /// run's `--e2e-frames=off`, without `DEW_COUNTS=1`: no observer is installed there).
  @MainActor
  static func commandBarFirstCommit(session: UUID) -> CommandBarFirstCommit {
    guard CommandBarCommits.records else {
      return .unavailable("the app's first-commit trace is off in this run (--e2e-frames=off)")
    }
    guard let first = CommandBarCommits.firstCommit, first.session == session else { return .pending }
    if first.isWhole && first.showsItsNewPage { return .recorded(problem: nil) }
    if first.typedOverBar && first.showsItsNewPage { return .unattributable(first.summary) }
    return .recorded(problem: first.summary)
  }
}

// CommandBarCloseSuites: the rows only ever lay out the rows whose page changed, with or without
// DEW_COMMAND_CLOSE_OLD=1, so the old arm's "every row in view" check doesn't apply.
extension CommandTrackSuites {
  static var closeOldArmLaysOutEveryRow: Bool { false }
}

/// A real click (HID-level CGEvents, as a person's mouse) for the New Page's parked search.
@MainActor private enum ParkedClick {
  static let source = CGEventSource(stateID: .hidSystemState)
  static func click(_ point: NSPoint, in window: NSWindow) async {
    let s = window.convertPoint(toScreen: point)
    let p = CGPoint(x: s.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - s.y)
    for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
      E2ERealInput.post(CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: .left))
      // Real HID event spacing between mouseMoved, leftMouseDown, and leftMouseUp.
      try? await Task.sleep(nanoseconds: 90_000_000)
    }
  }
}
