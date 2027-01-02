#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import Carbon.HIToolbox
import CryptoKit
import DewCore
import DewEngine
import GRDB
import Observation

private final class Slide { var leaving = 0, mirrored = 0 }

/// Command-bar features end to end in the real app with the real engine (`scripts/run-e2e.sh cmd`):
/// the built-in password manager on a local login form, the extensions UX with the probe extension, browser import from a
/// fixture Chrome profile, and the command bar over a live page. Screens are attached as PNGs (needs `--in-process-gpu`
/// for web content).
final class CommandTrackSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("cmd") { s in
      s.summary = "Passwords (save prompt, suggestions, fill) on a fixture login form, extensions UX (pinned icon, manager, the popover hanging from its icon and its active tab, send to side), browser import from a fixture Chrome profile, command bar over a page (captures)."
      // `.foreground` only where the result needs the app in front: real keys into a page or field, or a key window
      // (a mini-window's). Background mode runs the others, where Dew is never active: keys Dew's own monitor takes
      // (⌘T, ⌘K, Space and Esc over the command bar) and ⌘ keys (AppKit offers them to every window, key or not) still
      // arrive there, but no window is key, so a typed key never reaches a field, and the page's view doesn't have the
      // focus Chromium gives it (no focus events, no IME, no re-dispatch), even with the window made to say it's key.
      // When a foreground run can't bring the app to the front (a system alert owns it), clicks / keys fall back to the
      // same actions called directly — logged as such — and everything else still runs through the engine.
      let web: Set<E2ERequirement> = [.shellDriver, .commandDriver, .fixtures, .realEngine]

      s.test("passwords: submit → Save modal → saved → focus → suggestion → fill", timeout: 90, requires: web.union([.foreground])) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let passwords = try ctx.unwrap(system.passwords, "PasswordsSystem wired")
        try ctx.require(PasswordsSystem.usesTestStore, "E2E uses the in-memory password store (never the Keychain)")
        // The test is about the built-in manager; a real profile may have an extension as its default password manager.
        // It is Dew Keychain for the test only: the state restore (`commandTrackShell`) puts the profile's default
        // back and checks Chrome's extension enable state afterwards.
        if let extensions = system.extensions, extensions.currentPasswordManager != ExtensionDefaults.builtIn {
          ctx.log("the profile's default password manager is an extension: Dew Keychain for this test")
          extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
        }
        try await ctx.waitUntil("Dew is the default password manager", timeout: 3) { passwords.controller.isActive }

        // Record what the content script sends (types only) for diagnostics.
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let forward = app.runtime.onScriptMessage
        var received: [String] = []
        app.runtime.onScriptMessage = { name, body, origin, isMainFrame, id in
          if name == PasswordsPageScript.messageName {
            let object = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any]
            let type = object?["type"] as? String ?? "?"
            let token = (object?["token"] as? String).map { String($0.prefix(4)) } ?? "-"
            received.append(String(format: "%.0f:", ctx.elapsedMs) + type + "/" + token + (isMainFrame ? "" : "(sub)"))
          }
          forward?(name, body, origin, isMainFrame, id)
          if name == PasswordsPageScript.messageName,
             let object = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any],
             object["type"] as? String == "focus" {
            ctx.log("focus delivered: empty=\(String(describing: object["empty"])), typedLength=\((object["typed"] as? String)?.count ?? -1), active=\(passwords.controller.isActive), visible=\(passwords.controller.suggestions[id]?.visible == true), credentials=\(passwords.controller.suggestions[id]?.credentials.count ?? -1), mainFrame=\(isMainFrame)")
          }
        }
        ctx.onCleanup { app.runtime.onScriptMessage = forward }
        let url = try ctx.fixture("/passwords/login.html")
        let tabID = await d.e2eCreateTab(url: url, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
        let tab = try ctx.unwrap(UUID(uuidString: tabID), "tab id")
        let onLoad = app.runtime.onDocumentLoadStarted
        let onGone = app.runtime.onBrowserGone
        var mainDocumentStarts = 0
        app.runtime.onDocumentLoadStarted = { id, url in
          if id == tab { mainDocumentStarts += 1; ctx.log("password fixture main document started loading") }
          onLoad?(id, url)
        }
        app.runtime.onBrowserGone = { id in
          if id == tab { ctx.log("password fixture browser closed") }
          onGone?(id)
        }
        ctx.onCleanup { app.runtime.onDocumentLoadStarted = onLoad; app.runtime.onBrowserGone = onGone }
        try await ctx.waitUntil("login page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
        let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "page browser")
        try await ctx.waitForJS(browser, "window.__ready === true && !!document.getElementById('p')", timeout: 15)

        try await ctx.step("content script reports the login form") {
          try await ctx.waitUntil("fields message", timeout: 10) { passwords.controller.tabsWithLoginFields.contains(tab) }
          ctx.expect(passwords.showsKeyButton(tabID: tab), "title-bar key button shown")
        }

        try await ctx.step("submit → Save password modal") {
          _ = try await ctx.js(browser, """
            (function () { var u = document.getElementById('u'), p = document.getElementById('p');
              u.value = 'e2e-user'; p.value = 'e2e-pass-1'; document.getElementById('login').requestSubmit(); return true; })()
            """)
          try await ctx.waitUntil("Save password modal", timeout: 10) { E2EDrivers.commands?.e2ePresentedModalID == "savePassword" }
          try await UISuites().windowAtRest(ctx, "Save password modal settled", in: w)
          ctx.capture(w, "passwords-save-modal")
          if ctx.canUseRealInput(w) {
            await E2EInput.press(.returnKey, in: w)
          } else if case let .savePassword(host, username, password, _)? = system.env.modals.modal {
            passwords.confirmSave(host: host, originalUsername: username, username: username, password: password)
            system.env.modals.dismiss()
          }
          try await ctx.waitUntil("modal closed", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == nil }
          try await ctx.waitUntil("⏎ saved the login under the page's host", timeout: 5) {
            (try? passwords.controller.store.password(host: url.host ?? "", username: "e2e-user")) == "e2e-pass-1"
          }
        }

        try await ctx.step("reload → focus the password field → suggestions") {
          _ = try await ctx.js(browser, "(window.__beforeReload = true)")
          browser.reload(ignoringCache: false)
          try await ctx.waitForJS(browser, "!window.__beforeReload && window.__ready === true && document.getElementById('p').value === ''", timeout: 15)
          try await ctx.waitUntil("fields after reload", timeout: 10) { passwords.controller.tabsWithLoginFields.contains(tab) }
          if ctx.canUseRealInput(w) {
            var focused = false
            for attempt in 1...2 where !focused {
              let point = try await ctx.pagePoint("#p", in: browser)
              let hit = w.contentView?.superview?.hitTest(point).map { NSStringFromClass(type(of: $0)) } ?? "nil"
              await E2EInput.click(at: point, in: w)
              focused = await ctx.poll(timeout: 2) { (try? await ctx.js(browser, "document.activeElement && document.activeElement.id").string) == "p" }
              ctx.log("click \(attempt) on #p (hit \(hit.prefix(40))): focused=\(focused)")
            }
            ctx.expect(focused, "a real click focuses the password field")
          } else {
            _ = try await ctx.js(browser, "(function(){ var p = document.getElementById('p'); p.focus(); p.dispatchEvent(new PointerEvent('pointerdown', {bubbles: true})); return true; })()")
          }
          let visible = await ctx.poll(timeout: 5) { passwords.controller.suggestions[tab]?.visible == true }
          if !visible {
            let state = (try? await ctx.js(browser, "({active: document.activeElement && document.activeElement.id, hasFocus: document.hasFocus(), api: !!window.__dewPasswords})").brief()) ?? "?"
            ctx.log("suggestion state: \(String(describing: passwords.controller.suggestions[tab])) page: \(state) url: \(String(describing: passwords.controller.mainFrameURL(tab))) messages: \(received)")
          }
          try await ctx.waitUntil("suggestions visible", timeout: 5) { passwords.controller.suggestions[tab]?.visible == true }
          let suggestion = try ctx.unwrap(passwords.controller.suggestions[tab], "suggestion")
          ctx.expectEqual(suggestion.credentials.map(\.username), ["e2e-user"], "the site's saved login is offered")
          try await ctx.waitUntil("suggestions drawn", timeout: 3) { E2EViewFrames.frame(SuggestionsOverlay.passwordsProbeID, in: w) != nil }
          try await UISuites().windowAtRest(ctx, "password suggestions settled", in: w)
          ctx.capture(w, "passwords-suggestions")
        }

        try await ctx.step("loading a subframe preserves password suggestions") {
          let starts = mainDocumentStarts
          _ = try await ctx.js(browser, """
            (() => { window.__passwordFrameLoaded = false;
              const frame = document.createElement('iframe'); frame.hidden = true;
              frame.onload = () => { window.__passwordFrameLoaded = true; };
              frame.src = '/passwords/login.html?subframe=1'; document.body.appendChild(frame); return true; })()
            """)
          try await ctx.waitForJS(browser, "window.__passwordFrameLoaded === true", timeout: 10)
          ctx.expectEqual(mainDocumentStarts, starts, "subframe loading does not replace the main document")
          ctx.expect(passwords.controller.suggestions[tab]?.visible == true, "saved-login suggestions survive subframe loading")
        }

        try await ctx.step("click the suggestion → fields filled") {
          let suggestion = try ctx.unwrap(passwords.controller.suggestions[tab], "suggestion")
          let rect = try ctx.unwrap(suggestion.pageRect, "field rect")
          let view = browser.view
          let scale = CGFloat(suggestion.devicePixelRatio) / max(view.window?.backingScaleFactor ?? 2, 1)
          // First row of the list: 2 pt below the field, 8 pt padding, ~23 pt to the middle of the row.
          let rowInView = NSPoint(x: rect.minX * scale + 60, y: rect.maxY * scale + 2 + 8 + 23)
          let point = view.convert(NSPoint(x: rowInView.x, y: view.isFlipped ? rowInView.y : view.bounds.height - rowInView.y), to: nil)
          if ctx.canUseRealInput(w) {
            let original = passwords.controller.onRowAction
            var actions: [String] = []
            passwords.controller.onRowAction = { id, action in
              actions.append("\(action)")
              ctx.log("password row action number \(actions.count)")
              original(id, action)
            }
            ctx.onCleanup { passwords.controller.onRowAction = original }
            let hit = w.contentView?.superview?.hitTest(point).map { NSStringFromClass(type(of: $0)) } ?? "nil"
            await E2EInput.click(at: point, in: w)
            _ = await ctx.poll(timeout: 2) { !actions.isEmpty }
            ctx.log("row click at \(point) (hit \(hit.prefix(40))): row actions \(actions)")
          } else {
            passwords.controller.selectRow(tabID: tab, index: 0)
          }
          let filled: JSONValue
          do {
            filled = try await ctx.waitForJS(browser,
              "document.getElementById('u').value === 'e2e-user' && document.getElementById('p').value === 'e2e-pass-1' && window.__result['input.p']",
              timeout: 10)
          } catch {
            let pageState = (try? await ctx.js(browser, "({api: !!window.__dewPasswords, u: document.getElementById('u').value, p: document.getElementById('p').value.length})").brief()) ?? "?"
            ctx.log("after choosing: page \(pageState), script messages \(received.suffix(8))")
            throw error
          }
          ctx.expect(filled.truthy, "username + password filled; the page saw input events")
          try await ctx.waitUntil("list hidden after the fill", timeout: 5) { passwords.controller.suggestions[tab]?.visible != true }
          try await UISuites().windowAtRest(ctx, "passwords filled settled", in: w)
          ctx.capture(w, "passwords-filled")
        }

        if ctx.canUseRealInput(w) { try await ctx.step("keyboard: ⏎ in the emptied field fills again") {
          _ = try await ctx.js(browser, "(function(){ var u = document.getElementById('u'), p = document.getElementById('p'); u.value = ''; p.value = ''; p.blur(); return true; })()")
          let point = try await ctx.pagePoint("#p", in: browser)
          let hit = w.contentView?.superview?.hitTest(point).map { NSStringFromClass(type(of: $0)) } ?? "nil"
          await E2EInput.click(at: point, in: w)
          let refocused = await ctx.poll(timeout: 10) { passwords.controller.suggestions[tab]?.visible == true }
          if !refocused {
            let focus = (try? await ctx.js(browser, "({active: document.activeElement && document.activeElement.id, hasFocus: document.hasFocus(), empty: document.getElementById('p').value === ''})").brief()) ?? "?"
            ctx.log("refocus at \(point), hit \(hit): \(focus); active manager \(passwords.controller.isActive); suggestion exists \(passwords.controller.suggestions[tab] != nil); visible \(passwords.controller.suggestions[tab]?.visible == true); responder \(w.firstResponder.map { NSStringFromClass(type(of: $0)) } ?? "nil"); messages \(received.suffix(8))")
          }
          try await ctx.waitUntil("suggestions visible again", timeout: 2) { passwords.controller.suggestions[tab]?.visible == true }
          await E2EInput.press(.returnKey, in: w)
          try await ctx.waitForJS(browser, "document.getElementById('p').value === 'e2e-pass-1'", timeout: 10)
        }
        // The person's ↓ ↑ ⏎ reach the page's login script, which moves the highlight and picks (old main lost them before
        // the page: the page saw no key at all).
        try await ctx.step("keyboard: real ↓ ↑ ⏎ pick the saved login") {
          _ = try await ctx.js(browser, "(function(){ var u = document.getElementById('u'), p = document.getElementById('p'); u.value = ''; p.value = ''; p.blur(); u.blur(); return true; })()")
          await E2EInput.click(at: try await ctx.pagePoint("#u", in: browser), in: w)
          try await ctx.waitUntil("suggestions visible on the username", timeout: 10) { passwords.controller.suggestions[tab]?.visible == true }
          let rows = passwords.controller.suggestions[tab]?.rowCount ?? 0
          try ctx.require(rows >= 2, "a second row to move to (\(rows) rows)")
          ctx.expectEqual(passwords.controller.suggestions[tab]?.selectedIndex, 0, "the first row highlighted at first")
          _ = try await ctx.js(browser, "(window.__keys = [], window.addEventListener('keydown', function (e) { window.__keys.push(e.key); }, true), true)")
          await E2EInput.press(.downArrow, in: w)
          let down = await ctx.poll(timeout: 3) { passwords.controller.suggestions[tab]?.selectedIndex == 1 }
          await E2EInput.press(.upArrow, in: w)
          let up = await ctx.poll(timeout: 3) { passwords.controller.suggestions[tab]?.selectedIndex == 0 }
          await E2EInput.press(.returnKey, in: w)
          let filled = (try? await ctx.waitForJS(browser,
            "document.getElementById('u').value === 'e2e-user' && document.getElementById('p').value === 'e2e-pass-1'", timeout: 5))?.truthy == true
          if !(down && up && filled) {
            let keys = (try? await ctx.js(browser, "window.__keys.join(',')"))?.string ?? "?"
            ctx.log("the page saw [\(keys)]; key downs \(system.monitor.observedKeyDowns), held \(system.monitor.heldForCommandBar), dropped \(system.monitor.droppedForCommandBar); responder \(w.firstResponder.map { NSStringFromClass(type(of: $0)) } ?? "nil")")
          }
          ctx.expect(down, "↓ moved the highlight to the second row")
          ctx.expect(up, "↑ moved it back")
          ctx.expect(filled, "⏎ filled the saved login")
        } } else { try ctx.envBlocked("Password keyboard refocus/fill was not exercised: the app lost foreground focus") }
        await d.e2eCloseTab(id: tabID)
      }

      s.test("passwords: a sign-in drawn late on a busy page lights the key button, also in a background page once shown",
             timeout: 60, requires: web) { ctx in
        // The login and address scripts share one field watch (page speed): a page that keeps
        // changing must still have its late sign-in found, in the engine.
        let (d, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let passwords = try ctx.unwrap(system.passwords, "PasswordsSystem wired")
        try ctx.require(PasswordsSystem.usesTestStore, "E2E uses the in-memory password store (never the Keychain)")
        if let extensions = system.extensions, extensions.currentPasswordManager != ExtensionDefaults.builtIn {
          ctx.log("the profile's default password manager is an extension: Dew Keychain for this test")
          extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
        }
        try await ctx.waitUntil("Dew is the default password manager", timeout: 3) { passwords.controller.isActive }

        let url = try ctx.fixture("/passwords/late-login.html")
        let tabID = await d.e2eCreateTab(url: url, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
        let tab = try ctx.unwrap(UUID(uuidString: tabID), "tab id")
        ctx.onCleanup { await d.e2eCloseTab(id: tabID) }
        try await ctx.waitUntil("busy page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
        let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "page browser")
        try await ctx.waitForJS(browser, "window.__ready === true && !!window.__draw", timeout: 15)
        let earlySignIn = await ctx.poll(timeout: 0.5) { passwords.controller.tabsWithLoginFields.contains(tab) }
        ctx.expect(!earlySignIn, "no sign-in yet: no key button")
        _ = try await ctx.js(browser, "(window.__draw(), true)")
        try await ctx.waitUntil("the late sign-in lights the key button", timeout: 5) { passwords.controller.tabsWithLoginFields.contains(tab) }
        ctx.expect(passwords.showsKeyButton(tabID: tab), "title-bar key button shown")

        // A page opened behind. Dew loads it once it's shown; the page then draws its sign-in by itself, 1.5 s after load,
        // with no interaction.
        let backURL = try ctx.fixture("/passwords/late-login.html", ["auto": "1500"])
        let backID = await d.e2eCreateTab(url: backURL, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: false)
        let back = try ctx.unwrap(UUID(uuidString: backID), "background tab id")
        ctx.onCleanup { await d.e2eCloseTab(id: backID) }
        await d.e2eSelectTab(id: backID)
        try await ctx.waitUntil("the sign-in the page draws by itself lights the key button", timeout: 10) {
          passwords.controller.tabsWithLoginFields.contains(back)
        }
        ctx.expect(passwords.showsKeyButton(tabID: back), "title-bar key button shown for the page brought forward")
      }

      Self.basicAuthTests(s, web: web)

      // Patch 0026, the native form signal (docs/engine-cef-patches/pending/0026-COVERAGE.md). Each
      // test first asserts the native path is on in the page (`nativeFormSignalPage`); on an engine without 0026, or
      // with DEW_ENGINE_NO_NATIVE_FORM_SIGNAL=1, they're ENV-blocked, never passed.
      s.test("passwords (0026 native signal): a sign-in drawn after load on a busy page, no interaction, with no page-wide observer",
             timeout: 60, requires: web) { ctx in
        let page = try await ctx.nativeFormSignalPage(["case": "late"])
        let idle = try await ctx.js(page.browser, "window.__dewFields.stats()")
        ctx.expect(idle["built"].bool == false, "no page-wide observer on a page without a password box", idle.brief())
        let earlyFields = await ctx.poll(timeout: 0.5) { page.saw("fields") }
        ctx.expect(!earlyFields, "no sign-in yet: no fields message")
        _ = try await ctx.js(page.browser, "(window.__draw(), true)")
        try await ctx.waitUntil("the late sign-in lights the key button", timeout: 5) { page.passwords.controller.tabsWithLoginFields.contains(page.tab) }
        ctx.expect(page.passwords.showsKeyButton(tabID: page.tab), "title-bar key button shown")
        ctx.expect(!page.saw("focus"), "found with no interaction")
      }

      s.test("passwords (0026 native signal): a password box added into an existing form after load", timeout: 60, requires: web) { ctx in
        let page = try await ctx.nativeFormSignalPage(["case": "add"])
        let earlyFields = await ctx.poll(timeout: 0.5) { page.saw("fields") }
        ctx.expect(!earlyFields, "a username alone lights nothing")
        _ = try await ctx.js(page.browser, "(window.__addPassword(), true)")
        try await ctx.waitUntil("the added password box lights the key button", timeout: 5) { page.passwords.controller.tabsWithLoginFields.contains(page.tab) }
      }

      s.test("passwords (0026 native signal): a box made a password box, and a sign-in shown later after unrelated churn",
             timeout: 90, requires: web) { ctx in
        // The flip on a quiet page: no other change follows, so only the narrow `type` observer (K1) can find it.
        let flip = try await ctx.nativeFormSignalPage(["case": "flip", "quiet": "1"])
        let earlyFlip = await ctx.poll(timeout: 0.5) { flip.saw("fields") }
        ctx.expect(!earlyFlip, "a text box isn't a sign-in")
        _ = try await ctx.js(flip.browser, "(window.__flip(), true)")
        try await ctx.waitUntil("the flipped box lights the key button", timeout: 5) { flip.passwords.controller.tabsWithLoginFields.contains(flip.tab) }

        // Shown by style, then only the feed changes: the hidden password box keeps the page-wide observer (K2).
        // The field scripts load once the page is shown and loaded, not at the wake (the renderer's fields keeper): a
        // page Dew has displayed can still be hidden to the engine for a moment, longer in background mode.
        let shown = try await ctx.nativeFormSignalPage(["case": "shown"])
        let loaded = await ctx.poll(timeout: 5) {
          (try? await ctx.js(shown.browser, "!document.hidden && window.__dewFields.stats().built === true"))?.truthy == true
        }
        let state = (try? await ctx.js(shown.browser, "({hidden: document.hidden, stats: window.__dewFields.stats()})").brief()) ?? "?"
        try ctx.require(loaded, "the field scripts are in once the page is shown", state)
        ctx.expect(!shown.saw("fields"), "a hidden sign-in isn't one yet")
        let hidden = try await ctx.js(shown.browser, "window.__dewFields.stats()")
        ctx.expect(hidden["observing"].bool == true, "a password box not watched keeps the page-wide observer", hidden.brief())
        _ = try await ctx.js(shown.browser, "(window.__show(), true)")
        try await ctx.waitUntil("the sign-in shown later lights the key button", timeout: 5) { shown.passwords.controller.tabsWithLoginFields.contains(shown.tab) }
      }

      s.test("passwords (0026 native signal): a sign-in taken away after typing asks to save at once", timeout: 60, requires: web) { ctx in
        let page = try await ctx.nativeFormSignalPage(["case": "away"])
        try await ctx.waitUntil("the sign-in is found", timeout: 5) { page.passwords.controller.tabsWithLoginFields.contains(page.tab) }
        let watching = try await ctx.js(page.browser, "window.__dewFields.stats()")
        ctx.expect(watching["observing"].bool == true, "eager while a field is watched", watching.brief())
        _ = try await ctx.js(page.browser, """
          (function () { var u = document.getElementById('u'), p = document.getElementById('p'); p.focus();
            u.value = 'e2e-native-user'; p.value = 'e2e-native-pass'; window.__takeAway(); return true; })()
          """)
        try await ctx.waitUntil("the page's script reports the sent sign-in", timeout: 5) { page.saw("submit") }
        try await ctx.waitUntil("Save password modal", timeout: 10) { E2EDrivers.commands?.e2ePresentedModalID == "savePassword" }
        if case let .savePassword(_, username, password, _)? = page.system.env.modals.modal {
          ctx.expectEqual(username, "e2e-native-user", "the typed username")
          ctx.expectEqual(password, "e2e-native-pass", "the typed password")
        } else {
          ctx.expect(false, "the modal asks to save a password")
        }
        page.system.env.modals.dismiss()
        try await ctx.waitUntil("modal closed", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == nil }
      }

      s.test("passwords (0026 native signal): a sign-in drawn late in a sub-frame, and one drawn by the page's DOMContentLoaded handler",
             timeout: 90, requires: web) { ctx in
        let diag = DewEngineBootstrap.diagnostics(ctx.engine)
        let env = ProcessInfo.processInfo.environment
        let nativeSubframeBootstrap = (diag["nativeSubframeBootstrap"] as? Bool) == true
          && (diag["nativeFormSignalV4"] as? Bool) == true
          && (diag["nativePasskeyGate"] as? Bool) == true
          && (diag["passkeyDialog"] as? Bool) == true
          && env["DEW_PASSKEY_JS_GATE"] == nil
          && env["DEW_ENGINE_NO_NATIVE_FORM_SIGNAL"] == nil
          && env["DEW_ENGINE_NO_NATIVE_BOOTSTRAP"] == nil
          && env["DEW_ENGINE_NO_NATIVE_BROKEN_LINK"] == nil
          && env["DEW_ENGINE_NO_NATIVE_EDIT"] == nil
          && env["DEW_ENGINE_NO_NATIVE_PRINT_HOLD"] == nil
          && env["DEW_ENGINE_NO_NATIVE_MEDIA_WAKE"] == nil
          && env["DEW_ENGINE_NO_EDIT_OBSERVER"] == nil
          && env["DEW_ENGINE_NO_MEDIA_OBSERVER"] == nil
          && env["DEW_MEDIA_EAGER"] == nil
          && env["DEW_FIELDS_INJECT"] != "start"
        let narrow = E2EContext.formSignalV2(diag)
        let zeroJSSubframeAtLoad = nativeSubframeBootstrap && narrow
        let frame = try await ctx.nativeFormSignalPage(["case": "frame"])
        if zeroJSSubframeAtLoad {
          try await ctx.waitForJS(frame.browser, """
            (function () { var w = document.getElementById('fr').contentWindow;
              return !!(w && w.__ready === true && typeof w.dew === 'undefined' && typeof w.__dewFields === 'undefined'); })()
            """, timeout: 10)
        } else if nativeSubframeBootstrap {
          // Under DEW_ENGINE_FORM_SIGNAL=v1 on an engine with patch 0056, v1's broad DOMContentLoaded wake
          // arms the subframe on load.
          try await ctx.waitForJS(frame.browser, """
            (function () { var w = document.getElementById('fr').contentWindow;
              return !!(w && w.__ready === true && w.__dewFields && w.__dewFields.stats().native && w.__dewFields.stats().engineWakes > 0); })()
            """, timeout: 10)
        } else {
          // Fallback path (stock engine or native bootstrap disabled): JS bootstrap runs at document start.
          try await ctx.waitForJS(frame.browser, """
            (function () { var w = document.getElementById('fr').contentWindow;
              return !!(w && w.__ready === true && typeof w.dew === 'object' && w.__dewFields && w.__dewFields.stats().native); })()
            """, timeout: 10)
        }
        let earlyFrame = await ctx.poll(timeout: 0.5) { frame.saw("fields") }
        ctx.expect(!earlyFrame, "no sign-in yet")
        _ = try await ctx.js(frame.browser, "(window.__drawInFrame(), true)")
        try await ctx.waitUntil("the sub-frame's sign-in is reported from the sub-frame", timeout: 5) { frame.saw("fields", mainFrame: false) }
        try await ctx.waitUntil("and lights the key button", timeout: 5) { frame.passwords.controller.tabsWithLoginFields.contains(frame.tab) }
        if zeroJSSubframeAtLoad {
          try await ctx.waitForJS(frame.browser, """
            (function () { var w = document.getElementById('fr').contentWindow;
              return !!(w && w.__dewFields && w.__dewFields.stats().native && w.__dewFields.stats().engineWakes > 0); })()
            """, timeout: 5)
        }

        let dcl = try await ctx.nativeFormSignalPage(["case": "dcl", "quiet": "1"])
        try await ctx.waitUntil("the sign-in the page drew at DOMContentLoaded lights the key button", timeout: 5) {
          dcl.passwords.controller.tabsWithLoginFields.contains(dcl.tab)
        }
      }

      // Patch 0058: native Document::open() reset callback rebinds Dew's listeners synchronously without manual JS
      // rebind(), so an armed login page rewritten via document.open()/write()/close() still reports focus and submits.
      // The focus assertion needs the page's window to be active.
      s.test("passwords (0058 document.open reset): rewriting an armed login document rebinds natively without manual rebind",
             timeout: 60, requires: web.union([.foreground])) { ctx in
        let diag = DewEngineBootstrap.diagnostics(ctx.engine)
        guard (diag["nativeFormReset"] as? Bool) == true else {
          try ctx.envBlocked("needs an engine with patch 0058 (dew_set_form_reset_callback_v1)")
        }
        let page = try await ctx.nativeFormSignalPage(["case": "away"])
        try await ctx.waitUntil("initial sign-in lights the key button", timeout: 5) {
          page.passwords.controller.tabsWithLoginFields.contains(page.tab) && page.lastToken("fields", mainFrame: true) != nil
        }
        let oldToken = try ctx.unwrap(page.lastToken("fields", mainFrame: true), "initial main-frame token")
        _ = try await ctx.js(page.browser, """
          (function () {
            document.open();
            document.write('<!doctype html><html><body><form id="rf" onsubmit="return false">' +
              '<input id="ru" name="username" type="text" style="width:200px;height:20px">' +
              '<input id="rp" type="password" style="width:200px;height:20px">' +
              '<button id="rgo" type="submit">Sign in</button></form></body></html>');
            document.close();
            return true;
          })()
          """)
        try await ctx.waitUntil("native reset retires old token and reports fresh fields token", timeout: 5) {
          page.saw("reset", mainFrame: true, token: oldToken)
            && page.messages.contains { $0.type == "fields" && $0.mainFrame && !$0.token.isEmpty && $0.token != oldToken }
        }
        let newToken = try ctx.unwrap(
          page.messages.last { $0.type == "fields" && $0.mainFrame && !$0.token.isEmpty && $0.token != oldToken }?.token,
          "post-reset main-frame token")
        _ = try await ctx.js(page.browser, "(document.getElementById('rp').focus(), true)")
        try await ctx.waitUntil("focus listener fires on new token after native reset", timeout: 5) {
          page.saw("focus", mainFrame: true, token: newToken)
        }
        _ = try await ctx.js(page.browser, """
          (function () {
            var u = document.getElementById('ru'), p = document.getElementById('rp');
            u.value = 'e2e-open-user'; p.value = 'e2e-open-pass';
            document.getElementById('rf').requestSubmit(document.getElementById('rgo'));
            return true;
          })()
          """)
        try await ctx.waitUntil("rewritten login form submits on new token without manual rebind", timeout: 5) {
          page.saw("submit", mainFrame: true, token: newToken)
        }
      }

      // 0026 v2 (narrow, on an engine exporting dew_native_form_signal_v2 without DEW_ENGINE_FORM_SIGNAL=v1): a frame
      // that never shows a candidate field gets no wake (a to-do list; a search-only form; a form of a hidden box and a
      // checkbox; and on 0051 v4 a single-field non-candidate TodoMVC form and growing search-only form); a sign-in
      // latches it, and from then on it wakes as v1 (a stray checkbox too). ENV-blocked without v2.
      s.test("passwords (0026 v2 narrow): a to-do list and field-less forms post no wake; a sign-in then wakes and latches the frame",
             timeout: 60, requires: web) { ctx in
        let diag = DewEngineBootstrap.diagnostics(ctx.engine)
        guard E2EContext.formSignalV2(diag) else {
          try ctx.envBlocked("not 0026 v2's narrow mode: needs an engine exporting dew_native_form_signal_v2, without DEW_ENGINE_FORM_SIGNAL=v1")
        }
        let page = try await ctx.nativeFormSignalPage(["case": "todo", "quiet": "1"])
        let atLoad = try await page.engineWakes(ctx)
        ctx.expect(atLoad == 0, "no wake at DOMContentLoaded: no field on the page", "\(atLoad) wakes")
        var quietSteps = ["(window.__todo(100), true)", "(window.__clearTodo(), true)", "(window.__todo(100), true)",
                          "(window.__searchForm(), true)", "(window.__hiddenForm(), true)"]
        if (diag["formSignal"] as? String) == "v4" {
          quietSteps.append("(window.__todoForm(), true)")
          quietSteps.append("(window.__growingSearchForm(50), true)")
        }
        for step in quietSteps {
          _ = try await ctx.js(page.browser, step)
          _ = await ctx.poll(timeout: 0.3) { ((try? await page.engineWakes(ctx)) ?? 0) != 0 }
          let after = try await page.engineWakes(ctx)
          ctx.expect(after == 0, "no wake after \(step)", "\(after) wakes")
        }
        _ = try await ctx.js(page.browser, "(window.__draw(), true)")
        try await ctx.waitUntil("the sign-in wakes the frame", timeout: 5) { ((try? await page.engineWakes(ctx)) ?? 0) > 0 }
        try await ctx.waitUntil("and lights the key button", timeout: 5) { page.passwords.controller.tabsWithLoginFields.contains(page.tab) }
        let latched = try await page.engineWakes(ctx)
        _ = try await ctx.js(page.browser, "(function () { var b = document.createElement('input'); b.type = 'checkbox'; document.body.appendChild(b); return true; })()")
        try await ctx.waitUntil("the latched frame wakes for a stray checkbox, as v1", timeout: 5) { ((try? await page.engineWakes(ctx)) ?? 0) > latched }

        // Post-insertion attribute mutation in the same JS turn (form.append(i); i.name = 'email') must still latch and wake.
        let postInsert = try await ctx.nativeFormSignalPage(["case": "todo", "quiet": "1"])
        let beforePost = try await postInsert.engineWakes(ctx)
        ctx.expect(beforePost == 0, "no wake before post-insertion hinted form", "\(beforePost) wakes")
        _ = try await ctx.js(postInsert.browser, "(window.__postInsertHintForm(), true)")
        try await ctx.waitUntil("post-insertion attribute mutation wakes the frame", timeout: 5) {
          ((try? await postInsert.engineWakes(ctx)) ?? 0) > 0
        }
      }

      // 0056 nested zero-JS subframes: same-origin grandparent chains (main -> outer -> mid -> leaf), cross-origin
      // intermediate frames (main -> altOrigin mid -> leaf, requiring dew.armAncestors -> dew.armSubframe -> ack ->
      // dew.ancestorsArmed offset replay), and an autofocused text input inside a zero-JS subframe (clicked directly
      // inside its UA shadow root).
      s.test("passwords (0056 nested subframes): nested same-origin and cross-origin zero-JS subframes report accurate first-focus offsets and arm autofocused inputs on click",
             timeout: 90, requires: web) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        let (_, passwords) = try await builtInPasswords(ctx)
        let autofill = try ctx.unwrap(passwords.autofill, "AutofillSystem wired")
        try ctx.require(autofill.controller.store is InMemoryAutofillStore, "E2E uses the in-memory autofill store")
        try await ctx.waitUntil("autofill is on", timeout: 3) { autofill.controller.isActive }
        let url = try ctx.fixture("/passwords/nested-frames.html")
        let host = url.host() ?? "127.0.0.1"
        try passwords.controller.store.save(host: host, username: "nested-user@example.com", password: "nested-password-1", label: "")
        // The controller caches the store's logins: an earlier test that read them (a save prompt) would leave this
        // one out of the list.
        passwords.controller.storeDidChange()
        ctx.onCleanup {
          try? passwords.controller.store.delete(host: host, username: "nested-user@example.com")
          passwords.controller.storeDidChange()
        }
        for card in autofill.controller.allCards() { autofill.delete(card) }
        try ctx.require(autofill.save(SavedCard(number: "4242424242424242", expMonth: 4, expYear: 2028),
                                      secret: CardSecret(number: "4242424242424242", nameOnCard: "Jane Appleseed")) == nil, "a saved card")
        ctx.onCleanup { for card in autofill.controller.allCards() { autofill.delete(card) } }

        let tabID = await d.e2eCreateTab(url: url, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
        let tab = try ctx.unwrap(UUID(uuidString: tabID), "tab id")
        ctx.onCleanup { await d.e2eCloseTab(id: tabID) }
        try await ctx.waitUntil("nested-frames page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
        let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "page browser")
        try await ctx.waitForJS(browser, "window.__ready === true", timeout: 15)

        let diag = DewEngineBootstrap.diagnostics(ctx.engine)
        let env = ProcessInfo.processInfo.environment
        let zeroJS = (diag["nativeSubframeBootstrap"] as? Bool) == true
          && (diag["nativeFormSignalV4"] as? Bool) == true
          && (diag["nativePasskeyGate"] as? Bool) == true
          && (diag["passkeyDialog"] as? Bool) == true
          && E2EContext.formSignalV2(diag)
          && env["DEW_PASSKEY_JS_GATE"] == nil
          && env["DEW_ENGINE_NO_NATIVE_FORM_SIGNAL"] == nil
          && env["DEW_ENGINE_NO_NATIVE_BOOTSTRAP"] == nil
          && env["DEW_ENGINE_NO_NATIVE_BROKEN_LINK"] == nil
          && env["DEW_ENGINE_NO_NATIVE_EDIT"] == nil
          && env["DEW_ENGINE_NO_NATIVE_PRINT_HOLD"] == nil
          && env["DEW_ENGINE_NO_NATIVE_MEDIA_WAKE"] == nil
          && env["DEW_ENGINE_NO_EDIT_OBSERVER"] == nil
          && env["DEW_ENGINE_NO_MEDIA_OBSERVER"] == nil
          && env["DEW_MEDIA_EAGER"] == nil
          && env["DEW_FIELDS_INJECT"] != "start"
        let remoteAcks = { (DewEngineBootstrap.diagnostics(browser)["remoteAncestorArmAcks"] as? Int) ?? 0 }

        // Sub-case 1: autofocused plain text input in a zero-JS subframe — already focused on load (no focus change
        // on click), so clicking inside its UA shadow root must arm the subframe via event_dispatcher.cc's
        // IsShadowIncludingInclusiveAncestorOf pointerdown hook.
        try await ctx.step("autofocused text input in zero-JS subframe arms on click") {
          _ = try await ctx.js(browser, "window.__askRect('autofocus-sf', 'autofocus-sf')")
          try await ctx.waitForJS(browser, "!!window.__points['autofocus-sf']", timeout: 5)
          let activeBefore = try await ctx.js(browser, "(function(){ var w = document.getElementById('autofocus-sf').contentWindow; return !!(w && w.document.activeElement && w.document.activeElement.id === 'af'); })()")
          ctx.expect(activeBefore.bool == true, "autofocus input is already document.activeElement before click")
          if zeroJS {
            let unarmedBefore = try await ctx.js(browser, "(function(){ var w = document.getElementById('autofocus-sf').contentWindow; return !!(w && typeof w.__dewFields === 'undefined'); })()")
            ctx.expect(unarmedBefore.bool == true, "autofocus subframe starts zero-JS before click")
          }
          let expectNative = E2EContext.formSignalV2(diag) && env["DEW_ENGINE_NO_NATIVE_FORM_SIGNAL"] == nil
          try await clickInPage(ctx, browser, w, point: "window.__points['autofocus-sf']")
          try await ctx.waitForJS(browser, expectNative
            ? "(function(){ var w = document.getElementById('autofocus-sf').contentWindow; return !!(w && w.__dewFields && w.__dewFields.stats().native); })()"
            : "(function(){ var w = document.getElementById('autofocus-sf').contentWindow; return !!(w && w.__dewFields && (w.__dewPasswords || w.__dewAutofill)); })()", timeout: 8)
        }

        // Sub-case 2: keyboard-only user tabs into a non-candidate zero-JS subframe field and types — no pointer
        // input ever occurred in the subframe, so trusted kKeydown must arm it via event_dispatcher.cc.
        try await ctx.step("keyboard-only typing in focused zero-JS subframe arms on keydown") {
          let focusedKd = try await ctx.js(browser, "(function(){ var w = document.getElementById('keydown-sf').contentWindow; var el = w && w.document.getElementById('kd'); if (el) el.focus(); return !!(w && w.document.activeElement === el); })()")
          ctx.expect(focusedKd.bool == true, "keydown subframe input focused without pointer input")
          if let view = ctx.pageView(in: browser.view), w.firstResponder !== view {
            w.makeFirstResponder(view)
            try await ctx.waitUntil("page view is first responder", timeout: 2) { w.firstResponder === view }
          }
          if zeroJS {
            var jsError: Error?
            let armedBeforeKey = await ctx.poll(timeout: 0.15) {
              do {
                return try await ctx.js(browser, "(function(){ var w = document.getElementById('keydown-sf').contentWindow; return !!(w && (typeof w.__dewFields !== 'undefined' || typeof w.__dewPasswords !== 'undefined' || typeof w.__dewAutofill !== 'undefined')); })()").bool == true
              } catch {
                jsError = error
                return true
              }
            }
            if let jsError { throw jsError }
            ctx.expect(!armedBeforeKey, "keydown subframe stays zero-JS after focus without pointer input")
          }
          await ctx.typeKeys("a", in: w)
          if zeroJS {
            try await ctx.waitForJS(browser, "(function(){ var w = document.getElementById('keydown-sf').contentWindow; var el = w && w.document.getElementById('kd'); return !!(w && el && el.value === 'a' && (w.__dewPasswords || w.__dewAutofill) && w.__dewFields && w.__dewFields.stats().native); })()", timeout: 8)
          } else {
            try await ctx.waitForJS(browser, "(function(){ var w = document.getElementById('keydown-sf').contentWindow; var el = w && w.document.getElementById('kd'); return !!(w && el && el.value === 'a'); })()", timeout: 8)
          }
        }

        // Sub-case 3: same-origin 3-deep chain (main -> outer -> mid -> leaf-pw) — grandparent must be armed so
        // __dewPwOffset relays through both mid and outer to main.
        try await ctx.step("same-origin 3-deep nested subframe relays password popup offset through grandparent") {
          _ = try await ctx.js(browser, "window.__askRect('local-outer', 'local-leaf-pw')")
          try await ctx.waitForJS(browser, "!!window.__points['local-leaf-pw']", timeout: 5)
          try await clickInPage(ctx, browser, w, point: "window.__points['local-leaf-pw']")
          try await ctx.waitUntil("same-origin nested password suggestion opens", timeout: 8) {
            passwords.controller.suggestions[tab]?.visible == true
          }
          let expected = try await ctx.js(browser, "window.__points['local-leaf-pw']")
          let ex = expected["offsetX"].double ?? 0, ey = expected["offsetY"].double ?? 0
          try await ctx.waitUntil("same-origin 3-deep password offset matches (\(ex), \(ey))", timeout: 5) {
            guard let offset = passwords.controller.suggestions[tab]?.frameOffset else { return false }
            return abs(offset.x - ex) <= 6 && abs(offset.y - ey) <= 6
          }
        }

        // Sub-case 4: cross-site OOPIF nested chain (main 127.0.0.1 -> localhost mid -> 127.0.0.1 leaf-pw) — browser
        // arms remote mid and replies dew.ancestorsArmed so leaf-pw re-posts __dewPwOffset to accurate cumulative coords.
        try await ctx.step("cross-site OOPIF nested subframe relays password popup offset after remote ancestor ack") {
          _ = try await ctx.js(browser, "window.__askRect('cross-mid-pw', 'cross-leaf-pw')")
          try await ctx.waitForJS(browser, "!!window.__points['cross-leaf-pw']", timeout: 5)
          try await clickInPage(ctx, browser, w, point: "window.__points['cross-leaf-pw']")
          try await ctx.waitUntil("cross-site nested password suggestion opens", timeout: 8) {
            passwords.controller.suggestions[tab]?.visible == true
          }
          if zeroJS {
            try await ctx.waitUntil("remote OOPIF ancestor ack completed for cross-site passwords", timeout: 5) {
              remoteAcks() >= 1
            }
          }
          let expected = try await ctx.js(browser, "window.__points['cross-leaf-pw']")
          let ex = expected["offsetX"].double ?? 0, ey = expected["offsetY"].double ?? 0
          try await ctx.waitUntil("cross-site nested password offset matches (\(ex), \(ey))", timeout: 5) {
            guard let offset = passwords.controller.suggestions[tab]?.frameOffset else { return false }
            return abs(offset.x - ex) <= 6 && abs(offset.y - ey) <= 6
          }
        }

        // Sub-case 5: cross-site OOPIF nested chain (main 127.0.0.1 -> localhost mid -> 127.0.0.1 leaf-af) for Autofill:
        // leaf-af is form-less with no autocomplete so it starts 100% zero-JS until clicked, proving live OOPIF ack IPC.
        try await ctx.step("cross-site OOPIF nested subframe relays autofill popup offset after remote ancestor ack") {
          passwords.controller.hide(tabID: tab)
          let acksBeforeAf = remoteAcks()
          _ = try await ctx.js(browser, "window.__askRect('cross-mid-af', 'cross-leaf-af')")
          try await ctx.waitForJS(browser, "!!window.__points['cross-leaf-af']", timeout: 5)
          try await clickInPage(ctx, browser, w, point: "window.__points['cross-leaf-af']")
          try await ctx.waitUntil("cross-site nested autofill suggestion opens", timeout: 8) {
            autofill.controller.suggestions[tab]?.visible == true
          }
          if zeroJS {
            try await ctx.waitUntil("remote OOPIF ancestor ack incremented on autofill click", timeout: 5) {
              remoteAcks() > acksBeforeAf
            }
          }
          let expected = try await ctx.js(browser, "window.__points['cross-leaf-af']")
          let ex = expected["offsetX"].double ?? 0, ey = expected["offsetY"].double ?? 0
          try await ctx.waitUntil("cross-site nested autofill offset matches (\(ex), \(ey))", timeout: 5) {
            guard let offset = autofill.controller.suggestions[tab]?.frameOffset else { return false }
            return abs(offset.x - ex) <= 6 && abs(offset.y - ey) <= 6
          }
        }
      }

      // 0026 v2's two losses, accepted (docs/engine-cef-patches/pending/0026-COVERAGE.md, "0026 v2"), in a
      // frame that never showed a candidate field. Both run on every 0026 engine: under v2's narrow mode they expect the
      // loss (no wake, nothing found until a click or focus), under v1 (an engine without v2, or DEW_ENGINE_FORM_SIGNAL=v1)
      // that v1 finds the field at once. A change in either is a change in what the engine's gate lets through.
      s.test("passwords (0026 v2 loss): a box with no form and no autocomplete hint, added after load and made a password box, is found only once focused under v2 (at once under v1)",
             timeout: 60, requires: web) { ctx in
        let narrow = E2EContext.formSignalV2(DewEngineBootstrap.diagnostics(ctx.engine))
        let page = try await ctx.nativeFormSignalPage(["case": "loose", "quiet": "1"])
        try await page.settled(ctx)
        ctx.log(narrow ? "0026 v2 narrow: expecting the loss" : "0026 v1: expecting the box found with no interaction")
        let wakesBefore = try await page.engineWakes(ctx)
        _ = try await ctx.js(page.browser, "(window.__addLooseBox(), true)")
        _ = await ctx.poll(timeout: 0.5) { ((try? await page.engineWakes(ctx)) ?? 0) > wakesBefore }
        _ = try await ctx.js(page.browser, "(window.__flipLoose(), true)")
        let found = { page.passwords.controller.tabsWithLoginFields.contains(page.tab) }
        if narrow {
          _ = await ctx.poll(timeout: 1.5) {
            if found() || page.saw("fields") { return true }
            return ((try? await page.engineWakes(ctx)) ?? 0) != 0
          }
          let wakes = try await page.engineWakes(ctx)
          ctx.expect(wakes == 0, "v2: no wake for a form-less box with no hint, so K1 never watched it", "\(wakes) wakes")
          ctx.expect(!found() && !page.saw("fields"), "v2's loss: the password box isn't found while nobody clicks it")
          _ = try await ctx.js(page.browser, "(document.getElementById('lp').dispatchEvent(new FocusEvent('focusin', {bubbles: true})), true)")
          try await ctx.waitUntil("v2: found once it's focused", timeout: 5) { found() }
        } else {
          try await ctx.waitUntil("v1: the box made a password box lights the key button", timeout: 5) { found() }
          ctx.expect(!page.saw("focus"), "v1: found with no interaction")
        }
      }

      s.test("passwords (0026 v2 loss): card boxes with no form and no autocomplete hint, drawn late, are never announced under v2, only offered once clicked (announced at once under v1)",
             timeout: 60, requires: web) { ctx in
        let narrow = E2EContext.formSignalV2(DewEngineBootstrap.diagnostics(ctx.engine))
        let page = try await ctx.nativeFormSignalPage(["case": "loose", "quiet": "1"])
        let autofill = try ctx.unwrap(page.passwords.autofill, "AutofillSystem wired")
        try ctx.require(autofill.controller.store is InMemoryAutofillStore, "E2E uses the in-memory store (never the Keychain)")
        try await ctx.waitUntil("autofill is on", timeout: 3) { autofill.controller.isActive }
        for card in autofill.controller.allCards() { autofill.delete(card) }
        try ctx.require(autofill.save(SavedCard(number: "4242424242424242", expMonth: 4, expYear: 2028),
                                      secret: CardSecret(number: "4242424242424242", nameOnCard: "Jane Appleseed")) == nil, "a saved card")
        ctx.onCleanup { for card in autofill.controller.allCards() { autofill.delete(card) } }
        try await page.settled(ctx)
        ctx.log(narrow ? "0026 v2 narrow: expecting the loss" : "0026 v1: expecting the card boxes announced with no interaction")
        _ = try await ctx.js(page.browser, "(window.__drawLooseCard(), true)")
        let announced = { (autofill.controller.cardFrames[page.tab] ?? [:]).values.contains { $0.types.contains("cc-number") } }
        if narrow {
          _ = await ctx.poll(timeout: 1.5) { // well past the 400 ms scan a wake would start
            if announced() { return true }
            return ((try? await page.engineWakes(ctx)) ?? 0) != 0
          }
          let wakes = try await page.engineWakes(ctx)
          ctx.expect(wakes == 0, "v2: no wake for card boxes with no form and no hint", "\(wakes) wakes")
          ctx.expect(!announced(), "v2's loss: the card boxes aren't announced")
          // A person's click (posted to the window: Chrome's rule, a field the page focuses opens nothing) still offers the card.
          try await clickInPage(ctx, page.browser, page.window, "document.getElementById('cn')")
          try await ctx.waitUntil("v2: the clicked card number offers the saved card", timeout: 5) { autofill.controller.suggestions[page.tab]?.visible == true }
          let announcedAfterClick = await ctx.poll(timeout: 0.6) { announced() } // past the 400 ms scan, had the click started one
          ctx.expect(!announcedAfterClick, "v2: and the frame is still not announced (only a scan announces, and none runs in this document)")
        } else {
          try await ctx.waitUntil("v1: the card boxes are announced with no interaction", timeout: 5) { announced() }
        }
      }

      s.test("passwords: a login in a mini-window asks \"Save password?\" there, not in the main window", timeout: 60,
             requires: web.union([.foreground])) { ctx in
        let (d, _, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let passwords = try ctx.unwrap(system.passwords, "PasswordsSystem wired")
        try ctx.require(PasswordsSystem.usesTestStore, "E2E uses the in-memory password store (never the Keychain)")
        if let extensions = system.extensions, extensions.currentPasswordManager != ExtensionDefaults.builtIn {
          ctx.log("the profile's default password manager is an extension: Dew Keychain for this test")
          extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
        }
        try await ctx.waitUntil("Dew is the default password manager", timeout: 3) { passwords.controller.isActive }

        let (_, tab, mini) = try await ctx.externalMiniWindow(d, "/passwords/login.html")
        let browser = try ctx.unwrap(d.e2eBrowser(tabID: tab.id.uuidString), "page browser")
        try await ctx.waitForJS(browser, "window.__ready === true && !!document.getElementById('p')", timeout: 15)
        try await ctx.waitUntil("the content script reports the login form", timeout: 10) { passwords.controller.tabsWithLoginFields.contains(tab.id) }
        let host = tab.url?.host() ?? ""
        _ = try await ctx.js(browser, """
          (function () { var u = document.getElementById('u'), p = document.getElementById('p');
            u.value = 'e2e-mini-user'; p.value = 'e2e-mini-pass'; document.getElementById('login').requestSubmit(); return true; })()
          """)
        try await ctx.waitUntil("Save password modal", timeout: 10) { E2EDrivers.commands?.e2ePresentedModalID == "savePassword" }
        ctx.expectEqual(system.env.modals.showingInMiniWindowTabID, tab.id, "shown in the mini-window")
        ctx.expect(!CommandModalLayer.showsContent(system.env.modals), "not in the main window")
        try await UISuites().windowAtRest(ctx, "mini-window Save password modal settled", in: mini)
        ctx.capture(mini, "mini-window-save-password")
        await E2EInput.press(.returnKey, in: mini)
        try await ctx.waitUntil("modal closed", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == nil }
        try await ctx.waitUntil("⏎ saved the login", timeout: 5) {
          (try? passwords.controller.store.password(host: host, username: "e2e-mini-user")) == "e2e-mini-pass"
        }
      }

      // A password manager picked in Settings before it's installed opens its store page and becomes the default once
      // installed; until then Dew Keychain stays on, so a declined install or a closed page never leaves no password
      // manager at all.
      s.test("passwords: a password manager picked before it's installed leaves Dew Keychain on until it is", timeout: 60,
             requires: web) { ctx in
        let (d, _, _) = try await ctx.commandTrackShell()
        let (system, passwords) = try await builtInPasswords(ctx)
        let extensions = try ctx.unwrap(system.extensions, "extensions system")
        let bitwarden = ExtensionDefaults.passwordManagers[4].id
        if extensions.model.info(bitwarden) != nil { try ctx.skip("this profile has Bitwarden installed") }
        ctx.onCleanup {
          extensions.model.cancelExpectedInstall(bitwarden)
          extensions.pendingDefaultIDs.remove(bitwarden)
          if let store = system.env.context.webStoreTabID(for: bitwarden) { await d.e2eCloseTab(id: store.uuidString) }
        }
        // Under automation nothing installs (`installsDefaultExtensions`): the pick waits, as it does while its install runs.
        extensions.setDefaultPasswordManager(bitwarden)
        try await ctx.waitUntil("waiting for its install", timeout: 3) { extensions.model.pendingDefaults[.passwordManager] == bitwarden }
        _ = await ctx.poll(timeout: 1) {
          system.env.context.webStoreTabID(for: bitwarden) != nil
            || extensions.currentPasswordManager != ExtensionDefaults.builtIn
            || !passwords.controller.isActive
        }
        ctx.expect(system.env.context.webStoreTabID(for: bitwarden) == nil, "no store page: Dew installs it in the background")
        ctx.expectEqual(extensions.currentPasswordManager, ExtensionDefaults.builtIn, "still Dew Keychain while it isn't installed")
        ctx.expect(passwords.controller.isActive, "Dew Keychain still fills and saves")
        ctx.expectEqual(extensions.model.pendingDefaults[.passwordManager], bitwarden, "waiting for its install")
      }

      // A link from another app opens in a mini-window, where people sign in too: the saved logins list under the field
      // there, as over a pane's page (before, the list was up in the page's state but nothing drew it).
      s.test("passwords: a login field in a mini-window lists the saved logins under it", timeout: 60, requires: web.union([.foreground])) { ctx in
        let (d, _, _) = try await ctx.commandTrackShell()
        let (_, passwords) = try await builtInPasswords(ctx)
        let (_, tab, mini) = try await ctx.externalMiniWindow(d, "/passwords/login.html")
        let browser = try ctx.unwrap(d.e2eBrowser(tabID: tab.id.uuidString), "page browser")
        try await ctx.waitForJS(browser, "window.__ready === true && !!document.getElementById('p')", timeout: 15)
        try await ctx.waitUntil("the content script reports the login form", timeout: 10) { passwords.controller.tabsWithLoginFields.contains(tab.id) }
        let host = try ctx.unwrap(tab.url?.host(), "fixture host")
        try passwords.controller.store.save(host: host, username: "e2e-mini-list", password: "e2e-mini-list-pass", label: "")
        passwords.controller.storeDidChange()
        ctx.onCleanup {
          try? passwords.controller.store.delete(host: host, username: "e2e-mini-list")
          passwords.controller.storeDidChange()
        }
        _ = try await ctx.js(browser, "(function(){ var p = document.getElementById('p'); p.focus(); p.dispatchEvent(new PointerEvent('pointerdown', {bubbles: true})); return true; })()")
        try await ctx.waitUntil("suggestions up for the mini-window's page", timeout: 5) { passwords.controller.suggestions[tab.id]?.visible == true }
        ctx.expectEqual(passwords.controller.suggestions[tab.id]?.credentials.map(\.username), ["e2e-mini-list"], "the site's saved login")
        try await ctx.waitUntil("mini-window suggestions drawn", timeout: 3) { E2EViewFrames.frame(SuggestionsOverlay.passwordsProbeID, in: mini) != nil }
        try await UISuites().windowAtRest(ctx, "mini-window suggestions settled", in: mini)
        ctx.capture(mini, "mini-window-login-list")
        passwords.controller.selectRow(tabID: tab.id, index: 0)
        let filled = try await ctx.waitForJS(browser,
          "document.getElementById('u').value === 'e2e-mini-list' && document.getElementById('p').value === 'e2e-mini-list-pass'", timeout: 10)
        ctx.expect(filled.truthy, "the pick fills the mini-window's form")
      }

      // A page that moves its login field after it's focused, with nothing scrolled or resized (slack.com/signin focuses
      // its email field before its stylesheet applies): the list follows the field and hangs 2 pt under it, at its left.
      s.test("passwords: the list hangs under a login field the page moves after it's focused", timeout: 60, requires: web) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        let (_, passwords) = try await builtInPasswords(ctx)
        let url = try ctx.fixture("/passwords/late-style-login.html")
        let tabID = await d.e2eCreateTab(url: url, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
        let tab = try ctx.unwrap(UUID(uuidString: tabID), "tab id")
        try await ctx.waitUntil("the page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
        let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "page browser")
        // An email field alone, no password box: the login script reports it once it's focused.
        try await ctx.waitForJS(browser, "window.__ready === true && !!window.__dewFields", timeout: 15)
        let host = try ctx.unwrap(url.host(), "fixture host")
        try passwords.controller.store.save(host: host, username: "e2e-late-style", password: "e2e-late-style-pass", label: "")
        passwords.controller.storeDidChange()
        ctx.onCleanup {
          try? passwords.controller.store.delete(host: host, username: "e2e-late-style")
          passwords.controller.storeDidChange()
        }
        _ = try await ctx.js(browser, "(function(){ var u = document.getElementById('u'); u.focus(); u.dispatchEvent(new PointerEvent('pointerdown', {bubbles: true})); return true; })()")
        try await ctx.waitUntil("the list up under the unstyled field", timeout: 5) { passwords.controller.suggestions[tab]?.visible == true }
        try await ctx.waitUntil("the list drawn", timeout: 3) { E2EViewFrames.frame(SuggestionsOverlay.passwordsProbeID, in: w) != nil }
        _ = try await ctx.js(browser, "(window.__style(), true)")
        try await ctx.waitForJS(browser, "window.__result.styled === true", timeout: 5)
        // The field in the window (bottom-left origin, as the list's frame).
        let r = try await ctx.js(browser, "(function(){ var b = document.getElementById('u').getBoundingClientRect(); return {x: b.left, y: b.top, w: b.width, h: b.height}; })()")
        let zoom = pow(1.2, browser.state.zoomLevel), v = browser.view
        let (fx, fy, fw, fh) = (try ctx.unwrap(r["x"].double, "x") * zoom, try ctx.unwrap(r["y"].double, "y") * zoom,
                                try ctx.unwrap(r["w"].double, "w") * zoom, try ctx.unwrap(r["h"].double, "h") * zoom)
        let field = v.convert(NSRect(x: fx, y: v.isFlipped ? fy : v.bounds.height - fy - fh, width: fw, height: fh), to: nil)
        let hangs = await ctx.poll(timeout: 3) {
          guard let list = E2EViewFrames.frame(SuggestionsOverlay.passwordsProbeID, in: w) else { return false }
          return abs(list.minX - field.minX) < 1 && abs(list.maxY - (field.minY - 2)) < 1
        }
        let list = E2EViewFrames.frame(SuggestionsOverlay.passwordsProbeID, in: w)
        ctx.log("field \(field), list \(String(describing: list))")
        try await UISuites().windowAtRest(ctx, "late-style login list settled", in: w)
        ctx.capture(w, "late-style-login-list")
        ctx.expect(hangs, "the list hangs 2 pt under the field it moved with, at its left", "field \(field), list \(String(describing: list))")
      }

      // A site's sign-in pop-up (`window.open` straight at the site's own login page): its page gets Dew's scripts (the
      // helper sets up the document Blink puts in the pop-up's first window), it's a page of its own for saved logins
      // (`PasswordsSystem+Popups`), and its login's "Save password?" asks over the page that opened it once it closes.
      s.test("passwords: a site's sign-in pop-up lists the saved logins under its field, a pick fills it, and its sign-in asks to save over the page",
             timeout: 90, requires: web) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        let (system, passwords) = try await builtInPasswords(ctx)
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let url = try ctx.fixture("/passwords/popup-site.html")
        let tabID = await d.e2eCreateTab(url: url, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
        let tab = try ctx.unwrap(UUID(uuidString: tabID).flatMap { app.library.tab(withID: $0) }, "the site's page")
        try await ctx.waitUntil("the site displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
        let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "page browser")
        try await ctx.waitForJS(browser, "window.__ready === true", timeout: 15)
        let host = try ctx.unwrap(url.host(), "fixture host")
        try passwords.controller.store.save(host: host, username: "e2e-popup", password: "e2e-popup-pass", label: "")
        passwords.controller.storeDidChange()
        ctx.onCleanup {
          try? passwords.controller.store.delete(host: host, username: "e2e-popup")
          passwords.controller.storeDidChange()
        }

        _ = try await ctx.js(browser, "(document.getElementById('signin').click(), 1)", userGesture: true)
        try await ctx.waitUntil("the sign-in pop-up", timeout: 10) { app.runtime.popupHandle(for: tab) != nil }
        let popup = try ctx.unwrap(app.runtime.popupHandle(for: tab), "pop-up")
        try await ctx.waitForJS(popup, "window.__ready === true && !!document.getElementById('p')", timeout: 15)
        let page = try ctx.unwrap(passwords.popupPageID(of: popup), "the pop-up's page id")

        try await ctx.step("the pop-up's page has Dew's password script, and its login form reaches Dew") {
          ctx.expectEqual(try await ctx.js(popup, "typeof window.__dewPasswords").string, "object", "the password script runs in the pop-up")
          try await ctx.waitUntil("the pop-up's login form reported", timeout: 10) { passwords.controller.tabsWithLoginFields.contains(page) }
          ctx.expect(!passwords.controller.tabsWithLoginFields.contains(tab.id), "as the pop-up's, not the page's that opened it")
        }

        try await ctx.step("a click in its password field lists the saved login under it, over the pop-up") {
          // Drawn in its card first, for the capture.
          _ = await ctx.poll(timeout: 5) { !popup.state.awaitsFirstDraw && !popup.state.isLoading }
          try await UISuites().windowAtRest(ctx, "sign-in pop-up settled", in: w)
          _ = try await ctx.js(popup, "(function(){ var p = document.getElementById('p'); p.focus(); p.dispatchEvent(new PointerEvent('pointerdown', {bubbles: true})); return true; })()")
          try await ctx.waitUntil("suggestions up in the pop-up", timeout: 5) { passwords.controller.suggestions[page]?.visible == true }
          ctx.expectEqual(passwords.controller.suggestions[page]?.credentials.map(\.username), ["e2e-popup"], "the site's saved login")
          try await ctx.waitUntil("pop-up suggestions drawn", timeout: 3) { E2EViewFrames.frame(SuggestionsOverlay.passwordsProbeID, in: w) != nil }
          try await UISuites().windowAtRest(ctx, "pop-up suggestions settled", in: w)
          ctx.capture(w, "popup-login-list")
        }

        try await ctx.step("a pick fills the pop-up's form") {
          passwords.controller.selectRow(tabID: page, index: 0)
          let filled = try await ctx.waitForJS(popup,
            "document.getElementById('u').value === 'e2e-popup' && document.getElementById('p').value === 'e2e-popup-pass'", timeout: 10)
          ctx.expect(filled.truthy, "the pick fills the pop-up's username and password")
          try await ctx.waitUntil("pop-up list hidden", timeout: 3) { passwords.controller.suggestions[page]?.visible != true }
          try await UISuites().windowAtRest(ctx, "pop-up filled settled", in: w)
          ctx.capture(w, "popup-login-filled")
        }

        try await ctx.step("a sign-in with a new password: the pop-up closes, and \"Save password?\" asks over the page") {
          _ = try await ctx.js(popup, """
            (function () { document.getElementById('p').value = 'e2e-popup-new'; document.getElementById('login').requestSubmit(); return true; })()
            """)
          try await ctx.waitUntil("the pop-up closed itself", timeout: 10) { app.runtime.popupHandle(for: tab) == nil }
          ctx.expectEqual(try await ctx.js(browser, "window.__result.signedInAs || ''").string, "e2e-popup", "the site got the sign-in")
          try await ctx.waitUntil("\"Save password?\" asks", timeout: 10) {
            if case .savePassword(host, "e2e-popup", "e2e-popup-new", true)? = system.env.modals.modal { return true } else { return false }
          }
          ctx.expect(passwords.popupPageID(of: popup) == nil, "the pop-up's page is gone")
          ctx.expect(passwords.pendingSave(tabID: tab.id) != nil, "the save is the opener's to answer")
          try await UISuites().windowAtRest(ctx, "pop-up Save password modal settled", in: w)
          ctx.capture(w, "popup-save-prompt")
          system.env.modals.dismiss()
          passwords.dismissSave(host: host, username: "e2e-popup")  // Not now
        }

        // A pop-up that stays ("You're signed in") and is closed by the person with Done (`TabRuntime.closePopup`, which
        // tells no host): its save is asked over the page all the same, and nothing of it is left.
        try await ctx.step("a pop-up that stays after its sign-in, closed with Done: \"Save password?\" asks over the page") {
          _ = try await ctx.js(browser, "(document.getElementById('signin-stay').click(), 1)", userGesture: true)
          try await ctx.waitUntil("the second pop-up", timeout: 10) { app.runtime.popupHandle(for: tab) != nil }
          let stay = try ctx.unwrap(app.runtime.popupHandle(for: tab), "pop-up")
          try await ctx.waitForJS(stay, "window.__ready === true && !!document.getElementById('p')", timeout: 15)
          let stayPage = try ctx.unwrap(passwords.popupPageID(of: stay), "its page id")
          try await ctx.waitUntil("its login form reported", timeout: 10) { passwords.controller.tabsWithLoginFields.contains(stayPage) }
          _ = try await ctx.js(stay, """
            (function () { document.getElementById('u').value = 'e2e-popup-2'; document.getElementById('p').value = 'e2e-popup-2-pass';
              document.getElementById('login').requestSubmit(); return true; })()
            """)
          try await ctx.waitForJS(stay, "document.querySelector('h1').textContent === \"You're signed in\"", timeout: 5)
          try await ctx.waitUntil("its save pending", timeout: 5) { passwords.controller.pendingSaves[stayPage] != nil }
          ctx.expect(app.runtime.popupHandle(for: tab) != nil, "the pop-up stays open")
          // Done, as the card's button does.
          app.runtime.closePopup(stay)
          app.modals.dismissPopup(browserID: stay.id)
          try await ctx.waitUntil("\"Save password?\" asks", timeout: 10) {
            if case .savePassword(host, "e2e-popup-2", "e2e-popup-2-pass", false)? = system.env.modals.modal { return true } else { return false }
          }
          ctx.expect(passwords.popupPageID(of: stay) == nil, "the pop-up's page is gone")
          ctx.expect(passwords.controller.pendingSaves[stayPage] == nil && passwords.controller.suggestions[stayPage] == nil
                       && !passwords.controller.tabsWithLoginFields.contains(stayPage), "nothing left under its page id")
          system.env.modals.dismiss()
          passwords.dismissSave(host: host, username: "e2e-popup-2")
        }
      }

      // A login page in Peek (a pinned page's target=_blank link): its page is a page of its own for saved logins, as a
      // pop-up's is, and the list under its field shows over the Peek. (It went to Dew while drawn nowhere: the page held
      // ↑ ↓ ⏎ for a list nobody saw.)
      s.test("passwords: a login page in Peek lists the saved logins under its field, over the Peek, and ↓ moves through them",
             timeout: 60, requires: web) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        let (_, passwords) = try await builtInPasswords(ctx)
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let url = try ctx.fixture("/passwords/popup-site.html")
        let tabID = await d.e2eCreateTab(url: url, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
        let tab = try ctx.unwrap(UUID(uuidString: tabID).flatMap { app.library.tab(withID: $0) }, "the site's page")
        try await ctx.waitUntil("the site displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
        let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "page browser")
        try await ctx.waitForJS(browser, "window.__ready === true", timeout: 15)
        let host = try ctx.unwrap(url.host(), "fixture host")
        try passwords.controller.store.save(host: host, username: "e2e-peek", password: "e2e-peek-pass", label: "")
        passwords.controller.storeDidChange()
        let pinnedOn = app.preferences.peekPinnedPageLinks
        app.preferences.peekPinnedPageLinks = true
        tab.pinned = true
        tab.pinnedURL = tab.url
        @MainActor func peek() -> (any BrowserHandle)? {
          guard case .popup(let handle, _)? = app.modals.current, app.runtime.isPeek(handle) else { return nil }
          return handle
        }
        ctx.onCleanup {
          if let p = peek() { app.runtime.closePeek(p); app.modals.dismissPopup(browserID: p.id) }
          tab.pinned = false
          app.preferences.peekPinnedPageLinks = pinnedOn
          try? passwords.controller.store.delete(host: host, username: "e2e-peek")
          passwords.controller.storeDidChange()
        }

        _ = try await ctx.js(browser, "(document.getElementById('peek-login').click(), 1)", userGesture: true)
        try await ctx.waitUntil("Peek shows", timeout: 10) { peek() != nil }
        let p = try ctx.unwrap(peek(), "peek")
        try await ctx.waitForJS(p, "window.__ready === true && !!document.getElementById('p')", timeout: 15)
        let page = try ctx.unwrap(passwords.popupPageID(of: p), "the Peek's page id")
        _ = await ctx.poll(timeout: 5) { !p.state.awaitsFirstDraw && !p.state.isLoading }
        // Shown to the engine: the Peek's page is hidden while it slides in, and a click then goes nowhere.
        try await ctx.waitForJS(p, "document.visibilityState === 'visible'", timeout: 5)
        try await UISuites().windowAtRest(ctx, "Peek settled", in: w)
        // The person's click in the password field (trusted mouse events, as DevTools sends them): what puts the focus
        // there, and what the page's field watcher waits for before it loads the password script.
        let at = try await ctx.js(p, "(function(){ var r = document.getElementById('p').getBoundingClientRect(); return {x: r.left + r.width / 2, y: r.top + r.height / 2}; })()")
        let x = try ctx.unwrap(at["x"].double, "the field's place"), y = try ctx.unwrap(at["y"].double, "the field's place")
        for type in ["mousePressed", "mouseReleased"] {
          _ = try await p.devToolsMethod("Input.dispatchMouseEvent", params: ["type": type, "x": x, "y": y, "button": "left", "clickCount": 1])
        }
        try await ctx.waitUntil("suggestions up in the Peek", timeout: 5) { passwords.controller.suggestions[page]?.visible == true }
        ctx.expectEqual(passwords.controller.suggestions[page]?.credentials.map(\.username), ["e2e-peek"], "the site's saved login")
        try await ctx.waitUntil("the list drawn over the Peek", timeout: 3) { E2EViewFrames.frame("passwords.suggestions", in: w) != nil }

        // The person's ↓ (a trusted key, as DevTools sends it): the highlight moves, on the list they see.
        for type in ["rawKeyDown", "keyUp"] {
          _ = try await p.devToolsMethod("Input.dispatchKeyEvent", params: ["type": type, "modifiers": 0, "key": "ArrowDown", "code": "ArrowDown",
                                                                            "windowsVirtualKeyCode": 40, "nativeVirtualKeyCode": 40])
        }
        try await ctx.waitUntil("↓ moved the highlight", timeout: 5) { passwords.controller.suggestions[page]?.selectedIndex == 1 }
        ctx.expect(E2EViewFrames.frame("passwords.suggestions", in: w) != nil, "the list is still on screen")
        try await UISuites().windowAtRest(ctx, "Peek login list settled", in: w)
        ctx.capture(w, "peek-login-list")
      }

      /// Dew Keychain as the default password manager for a save-prompt test (the state restore puts the profile's back).
      @MainActor func builtInPasswords(_ ctx: E2EContext) async throws -> (CommandSystem, PasswordsSystem) {
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let passwords = try ctx.unwrap(system.passwords, "PasswordsSystem wired")
        try ctx.require(PasswordsSystem.usesTestStore, "E2E uses the in-memory password store (never the Keychain)")
        if let extensions = system.extensions, extensions.currentPasswordManager != ExtensionDefaults.builtIn {
          ctx.log("the profile's default password manager is an extension: Dew Keychain for this test")
          extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
        }
        try await ctx.waitUntil("Dew is the default password manager", timeout: 3) { passwords.controller.isActive }
        let modals = system.env.modals
        ctx.onCleanup { if case .savePassword? = modals.modal { modals.dismiss() } }
        return (system, passwords)
      }
      /// Signs in on the page's login form, and waits for "Save password?".
      @MainActor func signIn(_ ctx: E2EContext, _ d: any E2EShellDriving, _ system: CommandSystem, _ passwords: PasswordsSystem,
                             _ tab: UUID, as username: String) async throws {
        try await ctx.waitUntil("the page has its browser", timeout: 10) { d.e2eBrowser(tabID: tab.uuidString) != nil }
        let browser = try ctx.unwrap(d.e2eBrowser(tabID: tab.uuidString), "page browser")
        try await ctx.waitForJS(browser, "window.__ready === true && !!document.getElementById('p')", timeout: 15)
        try await ctx.waitUntil("the content script reports the login form", timeout: 10) { passwords.controller.tabsWithLoginFields.contains(tab) }
        _ = try await ctx.js(browser, """
          (function () { var u = document.getElementById('u'), p = document.getElementById('p');
            u.value = '\(username)'; p.value = 'e2e-gone-pass'; document.getElementById('login').requestSubmit(); return true; })()
          """)
        try await ctx.waitUntil("\"Save password?\" asks", timeout: 10) {
          if case .savePassword(_, username, _, _)? = system.env.modals.modal { return true } else { return false }
        }
      }
      @MainActor func expectPromptGone(_ ctx: E2EContext, _ system: CommandSystem, _ passwords: PasswordsSystem, _ tab: UUID, _ how: String) async throws {
        try await ctx.waitUntil("the prompt went when its page was \(how)", timeout: 3) { system.env.modals.modal == nil }
        ctx.expect(passwords.pendingSave(tabID: tab) == nil, "nothing left pending for the page \(how)")
      }

      s.test("passwords: Cancel and Show on a sign-in ask nothing; the key button offers the login and a real sign-in asks", timeout: 90, requires: web) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        let (system, passwords) = try await builtInPasswords(ctx)
        let tabID = await d.e2eCreateTab(url: try ctx.fixture("/passwords/cancel-login.html"), workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
        let tab = try ctx.unwrap(UUID(uuidString: tabID), "tab id")
        ctx.onCleanup { await d.e2eCloseTab(id: tabID) }
        try await ctx.waitUntil("the page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
        let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "page browser")
        // Each message is counted once the app has handled it, and any prompt it raised is noted.
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let forward = app.runtime.onScriptMessage
        var handled = 0, asked = 0
        app.runtime.onScriptMessage = { name, body, origin, isMainFrame, id in
          forward?(name, body, origin, isMainFrame, id)
          guard name == PasswordsPageScript.messageName, id == tab, body.contains("\"submit\"") else { return }
          handled += 1
          if case .savePassword? = system.env.modals.modal { asked += 1 }
        }
        ctx.onCleanup { app.runtime.onScriptMessage = forward }
        @MainActor func open() async throws {
          _ = try await ctx.js(browser, "(window.__old = true)")
          browser.reload(ignoringCache: false)
          try await ctx.waitForJS(browser, "!window.__old && window.__ready === true && !!document.getElementById('p')", timeout: 15)
          try await ctx.waitUntil("the login form is found", timeout: 10) { passwords.controller.tabsWithLoginFields.contains(tab) }
        }
        @MainActor func press(_ button: String, as username: String) async throws {
          let before = handled
          _ = try await ctx.js(browser, """
            (function () { var u = document.getElementById('u'), p = document.getElementById('p'); p.focus();
              u.value = '\(username)'; p.value = 'e2e-cancel-pass'; document.getElementById('\(button)').click(); return true; })()
            """)
          try await ctx.waitUntil("the app heard of \(button)", timeout: 5) { handled > before }
        }
        @MainActor func expectOffered(_ username: String) async throws {
          ctx.expect(passwords.showsKeyButton(tabID: tab) && passwords.offersSave(tabID: tab), "the key button offers the login")
          passwords.keyButtonAction(tabID: tab)
          try await ctx.waitUntil("the key button asks to save", timeout: 5) {
            if case .savePassword(_, let name, "e2e-cancel-pass", _)? = system.env.modals.modal { return name == username } else { return false }
          }
        }
        try await ctx.waitForJS(browser, "window.__ready === true", timeout: 15)

        try await ctx.step("Show") {
          try await open()
          try await press("show", as: "e2e-show")
          ctx.expectEqual(asked, 0, "Show asks nothing")
          try await expectOffered("e2e-show")
          system.env.modals.dismiss()
          passwords.controller.dismissSave(tabID: tab)
        }

        try await ctx.step("Cancel, which takes the form away") {
          try await open()
          try await press("cancel", as: "e2e-cancel")
          await ctx.sleep(0.5)
          ctx.expect(system.env.modals.modal == nil && asked == 0, "Cancel asks nothing")
          try await UISuites().windowAtRest(ctx, "canceled", in: w)
          ctx.capture(w, "sign-in-canceled")
          try await expectOffered("e2e-cancel")
          try await UISuites().windowAtRest(ctx, "Save password modal settled", in: w)
          ctx.capture(w, "sign-in-canceled-key-button")
          system.env.modals.dismiss()
          passwords.controller.dismissSave(tabID: tab)
        }

        try await ctx.step("signed in after Show") {
          try await open()
          try await press("show", as: "e2e-signs-in")
          ctx.expectEqual(asked, 0, "Show asks nothing")
          try await press("go", as: "e2e-signs-in")
          try await ctx.waitUntil("\"Save password?\" asks", timeout: 5) {
            if case .savePassword(_, "e2e-signs-in", _, _)? = system.env.modals.modal { return true } else { return false }
          }
          ctx.expect(!passwords.controller.hasUnsureLogin(tabID: tab), "nothing kept beside it")
          system.env.modals.dismiss()
          passwords.controller.dismissSave(tabID: tab)
        }
      }

      s.test("passwords: \"Save password?\" goes with its page when it's marked done or its workspace is deleted", timeout: 90,
             requires: web) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        let (system, passwords) = try await builtInPasswords(ctx)

        try await ctx.step("marked done") {
          let ws = await d.e2eCreateWorkspace(title: "Save prompt done")
          ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
          await d.e2eSelectWorkspace(id: ws)
          // The page shown next, under where the prompt was.
          _ = await d.e2eCreateTab(url: try ctx.fixture("/passwords/login.html", ["page": "next"]), workspaceID: ws, parentID: nil, select: true)
          let tabID = await d.e2eCreateTab(url: try ctx.fixture("/passwords/login.html"), workspaceID: ws, parentID: nil, select: true)
          let tab = try ctx.unwrap(UUID(uuidString: tabID), "tab id")
          try await signIn(ctx, d, system, passwords, tab, as: "e2e-gone-done")
          try await UISuites().windowAtRest(ctx, "Save password modal settled", in: w)
          ctx.capture(w, "save-prompt-asks")
          await d.e2eCloseTab(id: tabID)
          try await expectPromptGone(ctx, system, passwords, tab, "marked done")
          try await UISuites().windowAtRest(ctx, "Save password gone settled", in: w)
          ctx.capture(w, "save-prompt-gone-after-done")
        }

        try await ctx.step("its workspace deleted") {
          let ws = await d.e2eCreateWorkspace(title: "Save prompt deleted")
          await d.e2eSelectWorkspace(id: ws)
          let tabID = await d.e2eCreateTab(url: try ctx.fixture("/passwords/login.html"), workspaceID: ws, parentID: nil, select: true)
          let tab = try ctx.unwrap(UUID(uuidString: tabID), "tab id")
          try await signIn(ctx, d, system, passwords, tab, as: "e2e-gone-workspace")
          await d.e2eDeleteWorkspace(id: ws)
          try await expectPromptGone(ctx, system, passwords, tab, "deleted with its workspace")
        }
      }

      // `.foreground`: the prompt asks only in the key mini-window, and a mini-window doesn't become key in background mode.
      s.test("passwords: \"Save password?\" in a mini-window goes when its page closes", timeout: 60,
             requires: web.union([.foreground])) { ctx in
        let (d, _, _) = try await ctx.commandTrackShell()
        let (system, passwords) = try await builtInPasswords(ctx)
        let (app, tab, _) = try await ctx.externalMiniWindow(d, "/passwords/login.html")
        try await signIn(ctx, d, system, passwords, tab.id, as: "e2e-gone-mini")
        ctx.expectEqual(system.env.modals.showingInMiniWindowTabID, tab.id, "it asked in the mini-window")
        app.actions.removeTab(tab, canUndo: false)
        try await expectPromptGone(ctx, system, passwords, tab.id, "closed in its mini-window")
      }

      s.test("extensions: side panel options asked about a private page first, a click there opens it (the default panel open elsewhere too), then set after it's gone", timeout: 120,
             requires: web) { ctx in
        // Patch 0014's options observer is made by the first page asked about. Asked about a private page first, it once
        // kept that page's profile, freed with its last page: the next setOptions({tabId}) would look tabs up in it.
        let (d, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let extensions = try ctx.unwrap(system.extensions, "ExtensionsSystem wired")
        let panels = extensions.sidePanels
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        guard extensions.controller.supportsSidePanels else { try ctx.envBlocked("engine without Chromium patch 0014 (extension side panels)") }
        let ext = try await ctx.sidePanelExtension()
        let workspace = try ctx.unwrap(extensions.currentWorkspaceID, "current workspace")
        try await ctx.waitUntil("side panel extension in the extensions model", timeout: 10) { extensions.model.info(ext.id) != nil }
        // On in every profile, the private workspace's included.
        _ = workspace
        extensions.model.setOn(ext.id, true, inProfiles: extensions.model.profileIDs)
        await extensions.model.syncChromeEnabledState()
        let from = try ctx.unwrap(app.currentWorkspace, "current workspace")
        if app.rightPanel.isShowingOrOpening { app.rightPanel.showing = false }

        let released = { (DewEngineBootstrap.diagnostics(ctx.engine)["incognitoContextsReleased"] as? Int) ?? 0 }
        let releasedBefore = released()
        var privateWorkspace: Workspace?
        var privatePage: (any BrowserHandle)?
        var privateTab: BrowserTab?
        try await ctx.step("a private page asked about first: a panel there, the extension not allowed yet") {
          privateWorkspace = app.actions.createPrivateWorkspace()
          let ws = try ctx.unwrap(privateWorkspace, "private workspace")
          let tab = try ctx.unwrap(app.actions.createTab(in: ws, url: try ctx.fixture("/nav/a.html"), switchToTab: false), "private page")
          privateTab = tab
          app.runtime.ensureBrowser(for: tab)
          privatePage = try ctx.unwrap(app.runtime.browser(for: tab), "private page browser")
          let handle = try ctx.unwrap(privatePage, "private page")
          try await ctx.waitUntil("Chromium knows the private page", timeout: 15) {
            extensions.controller.sidePanelLookup(ext.id, for: handle) != .unknown
          }
          let before = extensions.controller.sidePanel(ext.id, for: handle)
          ctx.expect(before.map { !$0.isAllowedHere } ?? false, "a panel there, not allowed yet (not in incognito)", String(describing: before))
          try await ctx.waitUntil("its click opens it there (openPanelOnActionClick)", timeout: 15) {
            extensions.controller.sidePanelOpensOnAction(ext.id, for: handle)
          }
        }

        try await ctx.step("the default panel open on a normal page doesn't follow onto that private page; a click there opens it") {
          let ws = try ctx.unwrap(privateWorkspace, "private workspace")
          let handle = try ctx.unwrap(privatePage, "private page")
          app.actions.goToWorkspace(from)
          let normal = try ctx.unwrap(app.actions.createTab(in: from, url: try ctx.fixture("/extension/page.html", ["p": "normal"]),
                                                            switchToTab: true), "normal page")
          app.runtime.ensureBrowser(for: normal)
          let normalHandle = try ctx.unwrap(app.runtime.browser(for: normal), "normal page browser")
          try await ctx.waitUntil("the normal page in front", timeout: 10) { extensions.activeBrowser() === normalHandle }
          try await ctx.waitUntil("Chromium knows the normal page", timeout: 15) {
            extensions.controller.sidePanelLookup(ext.id, for: normalHandle) != .unknown
          }
          extensions.togglePopup(ext.id)
          try await ctx.waitUntil("the default panel on the normal page", timeout: 15) {
            panels.shown?.extensionID == ext.id && panels.shown?.isPageSpecific == false
          }
          let first = try ctx.unwrap(panels.shown, "default panel")

          app.actions.goToWorkspace(ws)
          // Made without being selected, the page isn't shown by the switch (a workspace with nothing selected keeps
          // nothing): select it, as a click on its row would.
          app.actions.goToTab(try ctx.unwrap(privateTab, "private page"))
          try await ctx.waitUntil("the private page in front", timeout: 10) { extensions.activeBrowser() === handle }
          try await ctx.waitUntil("the default panel doesn't follow onto it (not allowed there)", timeout: 10) { panels.shown == nil }
          // Making the new panel allows the extension there first: the old one once showed on the private page meanwhile.
          let seen = ShownSidePanels(panels)
          // A second click while it's being made turns the side panel off: neither the new panel nor the old one shows.
          extensions.togglePopup(ext.id)
          extensions.togglePopup(ext.id)
          try await ctx.waitUntil("the first click's panel made", timeout: 20) { !panels.isMakingPanels }
          ctx.expect(panels.shown == nil && !app.rightPanel.isShowingOrOpening, "a second click meanwhile: no panel shows",
                     String(describing: panels.shown?.url))
          try await ctx.waitUntil("its click opens it there again (the extension reloaded)", timeout: 15) {
            extensions.controller.sidePanelOpensOnAction(ext.id, for: handle)
          }
          extensions.togglePopup(ext.id)
          try await ctx.waitUntil("its panel on the next click there", timeout: 20) {
            panels.shown?.extensionID == ext.id && panels.shown !== first && app.rightPanel.showing
          }
          seen.stop()
          ctx.expect(extensions.popup == nil, "no popup instead")
          ctx.expect(!seen.included(first), "a new default panel, the one from the normal page never shown there meanwhile",
                     "\(seen.count) shown")
          ctx.expect(extensions.controller.sidePanel(ext.id, for: handle)?.isAllowedHere == true, "the extension may run there now")
          panels.closeShown()
          try await ctx.waitUntil("closed", timeout: 10) { panels.shown == nil && !app.rightPanel.isShowingOrOpening }

          app.actions.goToWorkspace(from)
          app.deleteWorkspace(ws.id, undoable: false)
          privatePage = nil
          await d.e2eCloseTab(id: normal.id.uuidString)
          try await ctx.waitUntil("the private page's profile released", timeout: 20) { released() > releasedBefore }
        }

        try await ctx.step("setOptions({tabId}) on a page afterwards: heard, nothing breaks") {
          if app.rightPanel.isShowingOrOpening { app.rightPanel.showing = false }
          let id = await d.e2eCreateTab(url: try ctx.fixture("/extension/page.html", ["p": "after-private"]),
                                        workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
          try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, id) }
          let page = try ctx.unwrap(d.e2eBrowser(tabID: id), "page browser")
          let r = try await ctx.waitForJS(page, "window.__result && window.__result.csResponse && window.__result", timeout: 15)
          let tabID = try ctx.unwrap(r["csResponse"]["tabId"].int, "extension tab id")
          try await ctx.waitUntil("openPanelOnActionClick set", timeout: 15) { extensions.controller.sidePanelOpensOnAction(ext.id, for: page) }
          // Closing the side panel while its panel is being made: it doesn't show afterwards.
          extensions.togglePopup(ext.id)
          panels.closeShown()
          try await ctx.waitUntil("the closed panel made", timeout: 15) { !panels.isMakingPanels }
          ctx.expect(panels.shown == nil && !app.rightPanel.isShowingOrOpening, "closed while being made: it doesn't show",
                     String(describing: panels.shown?.url))
          extensions.togglePopup(ext.id)
          try await ctx.waitUntil("the default panel", timeout: 10) { panels.shown?.extensionID == ext.id }
          let panel = try ctx.unwrap(panels.shown, "default panel")
          _ = try await ctx.waitForJS(panel.handle, "typeof window.__openFor === 'function'", timeout: 15)
          _ = try await ctx.js(panel.handle, "(chrome.sidePanel.setOptions({tabId: \(tabID), path: 'panel.html?own=after', enabled: true}), true)")
          try await ctx.waitUntil("the page's own panel takes over", timeout: 10) { panels.shown?.isPageSpecific == true }
          let alive = try await ctx.js(try ctx.unwrap(panels.shown?.handle, "own panel"), "1 + 1")
          ctx.expectEqual(alive.int, 2, "the app and its pages are still there")
          panels.closeShown()
          try await ctx.waitUntil("closed", timeout: 10) { panels.shown == nil && !app.rightPanel.isShowingOrOpening }
          await d.e2eCloseTab(id: id)
        }
      }

      s.test("extensions: side panels in the right panel, the default one across pages, a page's own only with it", timeout: 150,
             requires: web) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let extensions = try ctx.unwrap(system.extensions, "ExtensionsSystem wired")
        let panels = extensions.sidePanels
        let model = extensions.model
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        guard extensions.controller.supportsSidePanels else { try ctx.envBlocked("engine without Chromium patch 0014 (extension side panels)") }
        let ext = try await ctx.sidePanelExtension()
        try await ctx.waitUntil("side panel extension in the extensions model", timeout: 10) { model.info(ext.id) != nil }
        let workspace = try ctx.unwrap(extensions.currentWorkspaceID, "current workspace")
        model.setOn(ext.id, true, inProfiles: [model.profile(of: workspace)])
        await model.syncChromeEnabledState()
        try await ctx.waitUntil("side panel extension enabled in Chrome", timeout: 10) {
          await extensions.controller.refresh()
          return extensions.controller.installed.first { $0.id == ext.id }?.isEnabled == true
        }
        if app.rightPanel.isShowingOrOpening { app.rightPanel.showing = false }

        /// A page and its extension tab id (the probe's content script on extension/page.html reports it).
        @MainActor func page(_ query: String) async throws -> (id: String, browser: any BrowserHandle, tabID: Int) {
          let id = await d.e2eCreateTab(url: try ctx.fixture("/extension/page.html", ["p": query]), workspaceID: d.e2eCurrentWorkspaceID(),
                                        parentID: nil, select: true)
          try await ctx.waitUntil("page \(query) displayed", timeout: 10) { ctx.isDisplayed(d, w, id) }
          let browser = try ctx.unwrap(d.e2eBrowser(tabID: id), "page \(query) browser")
          let r = try await ctx.waitForJS(browser, "window.__result && window.__result.csResponse && window.__result", timeout: 15)
          return (id, browser, try ctx.unwrap(r["csResponse"]["tabId"].int, "page \(query) extension tab id"))
        }
        /// An async call in a panel page: its value.
        @MainActor func call(_ handle: any BrowserHandle, _ expression: String, gesture: Bool = false) async throws -> JSONValue {
          let key = "__dewE2E\(Int.random(in: 0..<1_000_000))"
          _ = try await ctx.js(handle, "(window.\(key) = undefined, Promise.resolve(\(expression)).then(v => window.\(key) = {v: v === undefined ? null : v}, e => window.\(key) = {e: String(e)}), true)",
                               userGesture: gesture)
          let r = try await ctx.waitForJS(handle, "window.\(key)", timeout: 15)
          if let e = r["e"].string { try ctx.fail("\(expression): \(e)") }
          return r["v"]
        }
        @MainActor func shownPanel(_ what: String) async throws -> ExtensionSidePanels.Session {
          try await ctx.waitUntil("\(what) in the right panel", timeout: 10) {
            panels.shown?.extensionID == ext.id && app.rightPanel.extensionSidePanelID == ext.id && app.rightPanel.showing
          }
          let panel = try ctx.unwrap(panels.shown, what)
          _ = try await ctx.waitForJS(panel.handle, "typeof window.__current === 'function'", timeout: 15)
          return panel
        }

        let a = try await page("a")
        var defaultPanel: ExtensionSidePanels.Session?
        try await ctx.step("a click on its action opens its default panel in the right panel (openPanelOnActionClick)") {
          // Its service worker sets the behavior when it starts.
          try await ctx.waitUntil("openPanelOnActionClick set", timeout: 15) { extensions.controller.sidePanelOpensOnAction(ext.id, for: a.browser) }
          extensions.togglePopup(ext.id)
          let panel = try await shownPanel("the default panel")
          defaultPanel = panel
          ctx.expect(!panel.isPageSpecific, "the extension's default panel")
          ctx.expect(panel.url.path().hasSuffix("/panel.html"), "its manifest's side_panel.default_path", panel.url.absoluteString)
          ctx.expect(extensions.popup == nil, "no popup")
          try await ctx.waitUntil("its page laid out in the right panel", timeout: 5) { E2EViewFrames.frame("extension.sidePanel.page", in: w) != nil }
          let current = try await call(panel.handle, "window.__current()")
          ctx.expectEqual(current["id"].int, a.tabID, "its current tab is the page in front")
          ctx.expect(current["self"] == .null, "tabs.getCurrent() is undefined, as in Chrome's side panel", current.brief())
          ctx.expect(current["currentWindow"].int == current["windowId"].int, "windows.getCurrent() is the page's window", current.brief())
          // Patch 0064 calls Dew's pages normal windows; the panel's own window isn't a page and stays a popup.
          let own = try await call(panel.handle, "chrome.windows.getAll({populate: true}).then(ws => ws.filter(w => (w.tabs || []).some(t => t.url === location.href)).map(w => w.type))")
          ctx.expect(own.array?.map(\.string) == ["popup"], "the panel's own window is a popup to extensions", own.brief())
          try await UISuites().windowAtRest(ctx, "extension side panel settled", in: w)
          ctx.capture(w, "extension-side-panel")
        }

        let b = try await page("b")
        try await ctx.step("the default panel stays as the page in front changes, and follows it") {
          let panel = try await shownPanel("the default panel on another page")
          ctx.expect(panel === defaultPanel, "the same panel (not reopened)")
          let current = try await call(panel.handle, "window.__current()")
          ctx.expectEqual(current["id"].int, b.tabID, "its current tab is the new page in front")
        }

        var ownPanel: ExtensionSidePanels.Session?
        try await ctx.step("a page's own panel (setOptions({tabId}) + open() on a click) shows only while its page is in front") {
          await d.e2eSelectTab(id: a.id)
          _ = try await shownPanel("the default panel on page a")
          let handle = try ctx.unwrap(defaultPanel?.handle, "default panel")
          let refused = try await call(handle, "chrome.sidePanel.open({tabId: \(a.tabID)}).then(() => 'ok', e => String(e && e.message))")
          ctx.expect(refused.string?.contains("user gesture") ?? false, "open() without a user gesture is refused, as Chrome does", refused.brief())
          ctx.expect(panels.shown === defaultPanel, "nothing else changed")
          let opened = try await call(handle, "window.__openFor(\(a.tabID), 'panel.html?own=a')", gesture: true)
          ctx.expectEqual(opened.string, "ok", "setOptions({tabId}) + open({tabId}) on a click")
          try await ctx.waitUntil("page a's own panel shows", timeout: 10) { panels.shown?.isPageSpecific == true }
          let own = try await shownPanel("page a's own panel")
          ownPanel = own
          ctx.expect(own.url.query()?.contains("own=a") ?? false, "its path for the page", own.url.absoluteString)
          let current = try await call(own.handle, "window.__current()")
          ctx.expectEqual(current["id"].int, a.tabID, "its current tab is its page")
          try await UISuites().windowAtRest(ctx, "page-specific side panel settled", in: w)
          ctx.capture(w, "extension-side-panel-page")

          await d.e2eSelectTab(id: b.id)
          try await ctx.waitUntil("page b shows the default panel again", timeout: 10) { panels.shown === defaultPanel }
          await d.e2eSelectTab(id: a.id)
          try await ctx.waitUntil("page a's own panel comes back", timeout: 10) { panels.shown === ownPanel }
          let kept = try await call(own.handle, "location.search")
          ctx.expectEqual(kept.string, "?own=a", "kept alive behind its page, not reloaded elsewhere")
        }

        /// Page a's own panel showing (opened again from the default panel on page b, with a click).
        @MainActor func showOwnPanelOfA(_ what: String) async throws -> ExtensionSidePanels.Session {
          await d.e2eSelectTab(id: b.id)
          if panels.shown == nil { extensions.togglePopup(ext.id) }
          let panel = try await shownPanel("the default panel on page b (\(what))")
          await d.e2eSelectTab(id: a.id)
          if panels.shown?.isPageSpecific != true {
            _ = try await call(panel.handle, "window.__openFor(\(a.tabID), 'panel.html?own=a')", gesture: true)
          }
          try await ctx.waitUntil("page a's own panel (\(what))", timeout: 10) { panels.shown?.isPageSpecific == true }
          return try await shownPanel("page a's own panel (\(what))")
        }
        @MainActor func closedEvents(_ panel: ExtensionSidePanels.Session) async throws -> Int {
          try await call(panel.handle, "window.__events()").array?.filter { $0["type"].string == "closed" && $0["tabId"].int == a.tabID }.count ?? 0
        }

        try await ctx.step("closing the right panel over a page's own panel closes it, and the extension hears it") {
          let own = try await showOwnPanelOfA("before closing the right panel")
          let before = try await closedEvents(own)
          app.rightPanel.showing = false
          try await ctx.waitUntil("no panel, the right panel stays closed", timeout: 10) {
            panels.shown == nil && !app.rightPanel.isShowingOrOpening && app.rightPanel.extensionSidePanelID == nil
          }
          await d.e2eSelectTab(id: b.id)
          await d.e2eSelectTab(id: a.id)
          let cameBack = await ctx.poll(timeout: 0.5) { panels.shown != nil || app.rightPanel.isShowingOrOpening }
          ctx.expect(!cameBack, "it doesn't come back with its page")
          let reopened = try await showOwnPanelOfA("after closing the right panel")
          ctx.expect(reopened !== own, "a new panel (the old one closed)")
          ctx.expect(try await closedEvents(reopened) > before, "onClosed for page a's own panel")
        }

        try await ctx.step("another side view over a page's own panel replaces it") {
          let own = try ctx.unwrap(panels.shown, "page a's own panel")
          let before = try await closedEvents(own)
          app.rightPanel.toggleSideView(.downloadManager)
          try await ctx.waitUntil("downloads in the right panel, no panel", timeout: 10) {
            panels.shown == nil && app.rightPanel.showing && app.rightPanel.sideViewType == .downloadManager
          }
          await d.e2eSelectTab(id: b.id)
          await d.e2eSelectTab(id: a.id)
          let replaced = await ctx.poll(timeout: 0.5) { panels.shown != nil || app.rightPanel.sideViewType != .downloadManager }
          ctx.expect(!replaced, "downloads stay")
          app.rightPanel.showing = false
          let reopened = try await showOwnPanelOfA("after downloads")
          ctx.expect(try await closedEvents(reopened) > before, "onClosed for page a's own panel")
        }

        try await ctx.step("onOpened for both panels; close({tabId}) closes the side panel, as Chrome's") {
          let own = try ctx.unwrap(panels.shown?.isPageSpecific == true ? panels.shown : nil, "page a's own panel")
          let events = try await call(own.handle, "window.__events()")
          let opened = events.array?.filter { $0["type"].string == "opened" } ?? []
          ctx.expect(opened.contains { $0["tabId"] == .null && $0["path"].string == "/panel.html" }, "onOpened for the default panel", events.brief())
          ctx.expect(opened.contains { $0["tabId"].int == a.tabID }, "onOpened for page a's own panel, with its tab", events.brief())
          // The panel goes as it answers: its answer is kept for the record.
          _ = try await ctx.js(own.handle, "(window.__closeFor(\(a.tabID)).then(r => chrome.storage.local.set({closeResult: r})), true)")
          do {
            try await ctx.waitUntil("no panel, the right panel closed", timeout: 10) {
              panels.shown == nil && !app.rightPanel.isShowingOrOpening && app.rightPanel.extensionSidePanelID == nil
            }
          } catch {
            let answer = try? await call(own.handle, "chrome.storage.local.get('closeResult')")
            ctx.log("close({tabId}) answered \(answer?.brief() ?? "-"); shown \(panels.shown.map { "\($0.url)" } ?? "none"), right panel \(app.rightPanel.sideViewType.rawValue) showing \(app.rightPanel.showing)")
            throw error
          }
          await d.e2eSelectTab(id: b.id)
          let defaultCameBack = await ctx.poll(timeout: 0.5) { panels.shown != nil }
          ctx.expect(!defaultCameBack, "the default panel went with it")
        }

        try await ctx.step("its icon and name on the side card's band; the side page button closes it, the right panel back as it was (closed)") {
          extensions.togglePopup(ext.id)
          let panel = try await shownPanel("the default panel on page b")
          let events = try await call(panel.handle, "window.__events()")
          ctx.expect(events.array?.contains { $0["type"].string == "closed" && $0["tabId"].int == a.tabID } ?? false,
                     "onClosed for page a's own panel", events.brief())
          try await ctx.waitUntil("its icon and name on the band, left of the band's buttons", timeout: 5) {
            guard let title = E2EViewFrames.frame("extension.sidePanel.title", in: w),
                  let button = E2EViewFrames.frame("topbar.splitScreen", in: w) else { return false }
            return title.maxX <= button.minX && abs(title.midY - button.midY) <= 4
          }
          try await UISuites().windowAtRest(ctx, "extension side panel band settled", in: w)
          ctx.capture(w, "extension-side-panel-band")
          if ctx.canUseRealInput(w), let frame = E2EViewFrames.frame("topbar.splitScreen", in: w) {
            await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.midY), in: w)
          } else {
            app.toggleSplitScreen()
          }
          try await ctx.waitUntil("no panel, the right panel closed", timeout: 10) {
            panels.shown == nil && !app.rightPanel.isShowingOrOpening && app.rightPanel.extensionSidePanelID == nil
          }
        }

        try await ctx.step("over a side view: the panel takes the right panel, window.close() gives it back") {
          app.rightPanel.toggleSideView(.downloadManager)
          try await ctx.waitUntil("downloads in the right panel", timeout: 5) { app.rightPanel.showing && app.rightPanel.sideViewType == .downloadManager }
          extensions.togglePopup(ext.id)
          let panel = try await shownPanel("the default panel over downloads")
          _ = try await ctx.js(panel.handle, "(window.close(), true)")
          try await ctx.waitUntil("downloads back", timeout: 10) {
            panels.shown == nil && app.rightPanel.showing && app.rightPanel.sideViewType == .downloadManager
          }
          app.rightPanel.showing = false
        }

        for id in [a.id, b.id] { await d.e2eCloseTab(id: id) }
      }

      // The shared field detector: runs in the background (the field is
      // focused by script and the row chosen through the controller, the code a click reaches).
      s.test("passwords: a two-step login's first step lists saved logins; sign-up offers none and saves the new password", timeout: 90,
             requires: web) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let passwords = try ctx.unwrap(system.passwords, "PasswordsSystem wired")
        try ctx.require(PasswordsSystem.usesTestStore, "E2E uses the in-memory password store (never the Keychain)")
        if let extensions = system.extensions, extensions.currentPasswordManager != ExtensionDefaults.builtIn {
          ctx.log("the profile's default password manager is an extension: Dew Keychain for this test")
          extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
        }
        try await ctx.waitUntil("Dew is the default password manager", timeout: 3) { passwords.controller.isActive }

        let stepURL = try ctx.fixture("/autofill/login-step1.html")
        let host = try ctx.unwrap(stepURL.host(), "fixture host")
        let username = "e2e-two-step@example.com"
        try passwords.controller.store.save(host: host, username: username, password: "e2e-pass-2", label: "")
        passwords.controller.storeDidChange()
        ctx.onCleanup {
          try? passwords.controller.store.delete(host: host, username: username)
          try? passwords.controller.store.delete(host: host, username: "e2e-signup@example.com")
          passwords.controller.storeDidChange()
        }
        let tabID = await d.e2eCreateTab(url: stepURL, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
        let tab = try ctx.unwrap(UUID(uuidString: tabID), "tab id")
        ctx.onCleanup { await d.e2eCloseTab(id: tabID) }
        try await ctx.waitUntil("first step displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
        let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "page browser")
        try await ctx.waitForJS(browser, "!!window.__dewFields && !!document.getElementById('identifierId')", timeout: 15)

        try await ctx.step("the email box alone (Next, no password) gets the saved logins") {
          _ = try await ctx.js(browser, "(function(){ var e = document.getElementById('identifierId'); e.focus(); e.dispatchEvent(new PointerEvent('pointerdown', {bubbles: true})); return true; })()")
          try await ctx.waitUntil("suggestions visible", timeout: 10) { passwords.controller.suggestions[tab]?.visible == true }
          let suggestion = try ctx.unwrap(passwords.controller.suggestions[tab], "suggestion")
          ctx.expectEqual(suggestion.field, .username, "offered on the username")
          ctx.expectEqual(suggestion.credentials.map(\.username), [username], "the site's saved login is offered")
          try await ctx.waitUntil("suggestions drawn", timeout: 3) { E2EViewFrames.frame(SuggestionsOverlay.passwordsProbeID, in: w) != nil }
          try await UISuites().windowAtRest(ctx, "two-step suggestions settled", in: w)
          ctx.capture(w, "passwords-two-step-first-step")
          passwords.controller.selectRow(tabID: tab, index: 0)
          try await ctx.waitForJS(browser, "document.getElementById('identifierId').value === '\(username)'", timeout: 10)
          try await ctx.waitUntil("list hidden after the fill", timeout: 5) { passwords.controller.suggestions[tab]?.visible != true }
        }

        try await ctx.step("sign-up: no list on the name, the email or the new passwords; sending it asks to save the new password") {
          let signup = try ctx.fixture("/autofill/signup.html").absoluteString
          _ = try await ctx.js(browser, "(function(){ location.href = '\(signup)'; return true; })()")
          try await ctx.waitForJS(browser, "location.pathname.indexOf('signup') >= 0", timeout: 10)
          try await ctx.waitForJS(browser, "!!window.__dewFields && !!document.querySelector('[name=password2]')", timeout: 15)
          for name in ["fullname", "email", "password", "password2"] {
            _ = try await ctx.js(browser, "(function(){ var e = document.querySelector('[name=\(name)]'); e.focus(); e.dispatchEvent(new PointerEvent('pointerdown', {bubbles: true})); return true; })()")
            let offered = await ctx.poll(timeout: 0.3) { passwords.controller.suggestions[tab]?.visible == true }
            ctx.expect(!offered, "no saved logins offered on \(name)")
          }
          _ = try await ctx.js(browser, """
            (function () { var f = document.forms[0];
              f.fullname.value = 'Ada Lovelace'; f.email.value = 'e2e-signup@example.com'; f.password.value = 'N3w!e2e-pass'; f.password2.value = 'N3w!e2e-pass';
              f.requestSubmit(); return true; })()
            """)
          try await ctx.waitUntil("Save password modal", timeout: 10) { E2EDrivers.commands?.e2ePresentedModalID == "savePassword" }
          let pending = try ctx.unwrap(passwords.controller.pendingSaves[tab], "pending save")
          ctx.expectEqual(pending.username, "e2e-signup@example.com", "the email is the username, not the name")
          ctx.expectEqual(pending.password, "N3w!e2e-pass", "the new password")
          try await UISuites().windowAtRest(ctx, "signup Save password modal settled", in: w)
          ctx.capture(w, "passwords-signup-save")
          passwords.controller.dismissSave(tabID: tab)
        }
      }

      // A form drawn from its own state (a framework's controlled fields) answers the email at once: it enables the
      // password box only then, or draws a new one. A pick on the email after the ask fills both, and the page's state
      // has both. So does a form that enables the box a moment later, or whose box is read-only until it has focus,
      // or one with a second password box off the page, which gets nothing. Nor does a username box off the page.
      // Background: the field is focused by script and the row chosen through the controller.
      s.test("passwords: a pick on the email of a form that redraws its password box as the email changes fills both", timeout: 90,
             requires: web) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let passwords = try ctx.unwrap(system.passwords, "PasswordsSystem wired")
        try ctx.require(PasswordsSystem.usesTestStore, "E2E uses the in-memory password store (never the Keychain)")
        if let extensions = system.extensions, extensions.currentPasswordManager != ExtensionDefaults.builtIn {
          ctx.log("the profile's default password manager is an extension: Dew Keychain for this test")
          extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
        }
        try await ctx.waitUntil("Dew is the default password manager", timeout: 3) { passwords.controller.isActive }
        let username = "e2e-redraw@example.com", password = "e2e-redraw-pass"
        let host = try ctx.unwrap(try ctx.fixture("/passwords/redraw-login.html").host(), "fixture host")
        try passwords.controller.store.save(host: host, username: username, password: password, label: "")
        passwords.controller.storeDidChange()
        ctx.onCleanup {
          try? passwords.controller.store.delete(host: host, username: username)
          passwords.controller.storeDidChange()
        }
        let tabID = await d.e2eCreateTab(url: try ctx.fixture("/passwords/redraw-login.html?mode=enable"),
                                         workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
        let tab = try ctx.unwrap(UUID(uuidString: tabID), "tab id")
        ctx.onCleanup { await d.e2eCloseTab(id: tabID) }
        try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
        let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "page browser")
        for mode in ["enable", "redraw", "enable-late", "readonly", "decoy"] {
          try await ctx.step("?mode=\(mode)") {
            if mode != "enable" {
              let next = try ctx.fixture("/passwords/redraw-login.html?mode=\(mode)").absoluteString
              _ = try await ctx.js(browser, "(function(){ location.href = '\(next)'; return true; })()")
              try await ctx.waitForJS(browser, "location.search.indexOf('mode=\(mode)') >= 0", timeout: 10)
            }
            try await ctx.waitForJS(browser, "window.__ready === true && !!window.__dewFields && !!document.getElementById('p')", timeout: 15)
            // Dew unlocks a read-only box by focusing it: a Chromium page in the background gets focus events only with
            // focus emulation.
            if mode == "readonly", browser.pageEngine == .chromium {
              _ = try await browser.devToolsMethod("Emulation.setFocusEmulationEnabled", params: ["enabled": true])
            }
            _ = try await ctx.js(browser, "(function(){ var e = document.getElementById('u'); e.focus(); e.dispatchEvent(new PointerEvent('pointerdown', {bubbles: true})); return true; })()")
            if !(await ctx.poll(timeout: 10) { passwords.controller.suggestions[tab]?.visible == true }) {
              let page = (try? await ctx.js(browser, "({active: document.activeElement && document.activeElement.id, hasFocus: document.hasFocus()})").brief()) ?? "?"
              ctx.log("no list: page \(page), suggestion \(String(describing: passwords.controller.suggestions[tab]))")
            }
            if mode == "decoy" {
              _ = await ctx.poll(timeout: 3) { E2EViewFrames.frame(SuggestionsOverlay.passwordsProbeID, in: w) != nil }
              try await UISuites().windowAtRest(ctx, "decoy list settled", in: w)
              ctx.capture(w, "passwords-redraw-decoy-list")
            }
            try await ctx.waitUntil("suggestions visible", timeout: 2) { passwords.controller.suggestions[tab]?.visible == true }
            let suggestion = try ctx.unwrap(passwords.controller.suggestions[tab], "suggestion")
            ctx.expectEqual(suggestion.field, .username, "offered on the email")
            ctx.expectEqual(suggestion.credentials.map(\.username), [username], "the site's saved login is offered")
            passwords.controller.selectRow(tabID: tab, index: 0)
            let filled = try? await ctx.waitForJS(browser, """
              document.getElementById('u').value === '\(username)' && document.getElementById('p').value === '\(password)' &&
                window.__state.email === '\(username)' && window.__state.password === '\(password)'
              """, timeout: 10)
            if filled?.truthy != true {
              let page = (try? await ctx.js(browser, "({u: document.getElementById('u').value.length, p: document.getElementById('p').value.length, state: {email: window.__state.email.length, password: window.__state.password.length}, disabled: document.getElementById('p').disabled})").brief()) ?? "?"
              ctx.log("after the pick: \(page)")
            }
            ctx.expect(filled?.truthy == true, "both boxes filled, and the page's state has both")
            if mode == "decoy" {
              let trap = try await ctx.js(browser, "document.getElementById('trap').value === ''")
              ctx.expect(trap.truthy == true, "the box off the page gets nothing")
            }
            try await UISuites().windowAtRest(ctx, "redraw \(mode) filled settled", in: w)
            ctx.capture(w, "passwords-redraw-\(mode)-filled")
          }
        }
        try await ctx.step("a box tagged as the username, off the page, gets nothing") {
          let next = try ctx.fixture("/passwords/redraw-login.html?mode=decoy-username").absoluteString
          _ = try await ctx.js(browser, "(function(){ location.href = '\(next)'; return true; })()")
          try await ctx.waitForJS(browser, "location.search.indexOf('mode=decoy-username') >= 0 && window.__ready === true && !!window.__dewFields && !!document.getElementById('p')", timeout: 15)
          _ = try await ctx.js(browser, "(function(){ var e = document.getElementById('p'); e.focus(); e.dispatchEvent(new PointerEvent('pointerdown', {bubbles: true})); return true; })()")
          try await ctx.waitUntil("suggestions visible", timeout: 10) { passwords.controller.suggestions[tab]?.visible == true }
          ctx.expectEqual(passwords.controller.suggestions[tab]?.field, .password, "offered on the password")
          passwords.controller.selectRow(tabID: tab, index: 0)
          try await ctx.waitForJS(browser, "document.getElementById('p').value === '\(password)'", timeout: 10)
          let names = try await ctx.js(browser, "document.getElementById('trap').value === '' && document.getElementById('u').value === ''")
          ctx.expect(names.truthy == true, "no username goes in: the tagged box can't be seen")
          try await UISuites().windowAtRest(ctx, "decoy username filled settled", in: w)
          ctx.capture(w, "passwords-redraw-decoy-username-filled")
        }
      }

      // "Use a strong password": a pick fills both new-password boxes and the form, sent by script, saves the login with
      // no prompt; a page that turns the password down gets one without symbols; one from a form with no username is had
      // back on the site's login. Background: the field is focused by script (taken as the person's here) and the row
      // chosen through the controller.
      s.test("passwords: a strong password is suggested on a sign-up form and saved once it's sent and can be had back on the login form",
             timeout: 300, requires: web) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        // At 2x on the host's Retina screen when the run asks for it (`DEW_E2E_PIXEL_2X=1`, design rule P1): the captures.
        try await PixelScreen.moveToTwoX(w, ctx)
        if PixelScreen.wantsTwoX { w.makeKeyAndOrderFront(nil) }
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let passwords = try ctx.unwrap(system.passwords, "PasswordsSystem wired")
        try ctx.require(PasswordsSystem.usesTestStore, "E2E uses the in-memory password store (never the Keychain)")
        if let extensions = system.extensions, extensions.currentPasswordManager != ExtensionDefaults.builtIn {
          extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
        }
        try await ctx.waitUntil("Dew is the default password manager", timeout: 3) { passwords.controller.isActive }
        let controller = passwords.controller
        let kept = try ctx.unwrap(passwords.merged.keychain as? any KeptPasswordStore, "the store keeps suggested passwords")
        let url = try ctx.fixture("/passwords/strong-signup.html")
        let host = try ctx.unwrap(url.host(), "fixture host")
        let username = "e2e-strong@example.com"
        @MainActor func clear() {
          for item in (try? kept.keptPasswords()) ?? [] { try? kept.forgetKept(item.id) }
          try? controller.store.delete(host: host, username: username)
          controller.storeDidChange()
        }
        clear()
        let personFocus = controller.lastPersonFocusInput, look = NSApp.appearance, choice = app.preferences.strongPasswordChoice
        app.preferences.strongPasswordChoice = .standard
        controller.lastPersonFocusInput = { _ in Date() }
        ctx.onCleanup {
          controller.lastPersonFocusInput = personFocus
          NSApp.appearance = look
          app.preferences.strongPasswordChoice = choice
          clear()
        }
        @MainActor func newPage(_ url: URL) async throws -> StrongPasswordPage {
          let tabID = await d.e2eCreateTab(url: url, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
          ctx.onCleanup { await d.e2eCloseTab(id: tabID) }
          try await ctx.waitUntil("sign-up displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
          return StrongPasswordPage(tab: try ctx.unwrap(UUID(uuidString: tabID), "tab id"), browser: try ctx.unwrap(d.e2eBrowser(tabID: tabID), "page browser"))
        }
        let first = try await newPage(url)
        @MainActor func open(_ path: String, _ marker: String, in page: StrongPasswordPage) async throws {
          _ = try await ctx.js(page.browser, "(function(){ location.href = '\(try ctx.fixture(path).absoluteString)'; return true; })()")
          try await ctx.waitForJS(page.browser, "location.href.indexOf('\(marker)') >= 0", timeout: 10)
        }
        @MainActor func focus(_ id: String, in page: StrongPasswordPage) async throws {
          try await ctx.waitForJS(page.browser, "window.__ready === true && !!window.__dewFields && !!document.getElementById('\(id)')", timeout: 15)
          // A person picks on a page they can see. A new tab's page counts as hidden for its first moment, and until it's
          // drawn its animations stand still.
          let before = try await ctx.js(page.browser, "[document.hidden, window.__drawn === true].join()").brief()
          try await ctx.waitForJS(page.browser, "!document.hidden && (window.__drawn === true || (requestAnimationFrame(function () { window.__drawn = true; }), false))", timeout: 10)
          ctx.log("\(id): hidden, drawn before the click: \(before)")
          // The engine installs the login script at a person's click, not at a script's: a look at the page's fields
          // installs it too. (WebKit has it from the start, in a world the page can't see.)
          _ = try await ctx.js(page.browser, "(function(){ if (window.__dewFields) window.__dewFields.classify(document); var e = document.getElementById('\(id)'); e.blur(); e.focus(); e.dispatchEvent(new PointerEvent('pointerdown', {bubbles: true})); return true; })()")
          try await ctx.waitUntil("the list under \(id)", timeout: 10) { controller.suggestions[page.tab]?.visible == true }
        }
        @MainActor func shot(_ name: String, dark: Bool = true, in window: NSWindow? = nil) async throws {
          let w = window ?? w
          for isDark in dark ? [false, true] : [false] {
            NSApp.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
            try await UISuites().waitAppearance(ctx, in: w, dark: isDark)
            try await UISuites().windowAtRest(ctx, "\(name) settled", in: w)
            ctx.capture(w, "passwords-strong-\(name)-\(isDark ? "dark" : "light")")
          }
          NSApp.appearance = NSAppearance(named: .aqua)
          try await UISuites().waitAppearance(ctx, in: w, dark: false)
        }
        let commands = DewCommands(appDelegate: try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate"))
        /// The agent's input is over: the app's last event isn't its click, or a key WebKit handed back, so what the test does
        /// to a control next is the person's.
        @MainActor func personsTurn() async throws {
          if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: w.windowNumber, context: nil, subtype: 0, data1: 0, data2: 0) {
            NSApp.postEvent(event, atStart: false)
          }
          try await ctx.waitUntil("the agent's input is over", timeout: 3) { AutofillSystem.isPersonEvent(NSApp.currentEvent) }
        }
        /// A key as an agent sends it (`dew key`): the page takes it for the person's.
        @MainActor func agentKey(_ key: String, _ code: Int, in page: StrongPasswordPage) async throws {
          _ = try await commands.asAgentInput {
            for type in ["rawKeyDown", "keyUp"] {
              _ = try await page.browser.devToolsMethod("Input.dispatchKeyEvent", params: [
                "type": type, "modifiers": 0, "key": key, "code": key, "windowsVirtualKeyCode": code, "nativeVirtualKeyCode": code])
            }
            return DewCommands.Output("")
          }
          try await personsTurn()
        }
        /// The person's key while the list shows, where the app's key monitor hands it on.
        /// `taken` false: it goes on to the page.
        @MainActor func press(_ name: String, _ code: UInt16, in page: StrongPasswordPage, taken: Bool = true) throws {
          let w = page.browser.view.window ?? w
          let view = page.browser.view
          let hit = try ctx.unwrap(view.hitTest(view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: view.superview)), "the page's view")
          w.makeFirstResponder(hit)
          let event = try ctx.unwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
            context: nil, characters: name == "⏎" ? "\r" : "", charactersIgnoringModifiers: name == "⏎" ? "\r" : "", isARepeat: false, keyCode: code), "a \(name)")
          ctx.expect((system.monitor.handleWindowKeyEvent(event) == nil) == taken, "the person's \(name) is \(taken ? "the list's" : "the page's")")
        }
        /// The person's slider and switch.
        @MainActor func slide(to length: Int, in list: SuggestionList) throws {
          let slider = try ctx.unwrap(list.controls, "the controls").slider
          slider.doubleValue = Double(length)
          slider.sendAction(slider.action, to: slider.target)
        }
        @MainActor func turnSymbols(_ on: Bool, in list: SuggestionList) throws {
          let toggle = try ctx.unwrap(list.controls, "the controls").toggle
          toggle.state = on ? .on : .off
          toggle.sendAction(toggle.action, to: toggle.target)
        }
        @MainActor func shownList(in window: NSWindow) -> SuggestionList? {
          @MainActor func find(_ view: NSView) -> SuggestionList? { view as? SuggestionList ?? view.subviews.lazy.compactMap { find($0) }.first }
          return window.contentView.flatMap { find($0) }
        }
        /// The list once it's laid out and still: it's in the window a turn before it has its place.
        @MainActor func placedList(in window: NSWindow) async throws -> SuggestionList {
          try await ctx.waitUntil("the list laid out", timeout: 3) {
            window.contentView?.layoutSubtreeIfNeeded()
            guard let list = shownList(in: window), let button = list.controlsButton, !button.bounds.isEmpty,
                  let content = window.contentView else { return false }
            return content.bounds.contains(content.convert(button.bounds, from: button)) && !(SuggestionList.passwordFrames(in: window) ?? []).isEmpty
          }
          try await UISuites().windowAtRest(ctx, "the list settled", in: window)
          return try ctx.unwrap(shownList(in: window), "the list's view")
        }
        @MainActor func pick(_ row: Int, in page: StrongPasswordPage, byReturn: Bool = false) async throws -> String {
          let password = try ctx.unwrap(controller.suggestions[page.tab].flatMap { $0.strongPasswords.indices.contains(row) ? $0.strongPasswords[row] : nil }, "row \(row)")
          if byReturn { try press("⏎", 36, in: page) } else { controller.selectRow(tabID: page.tab, index: row) }
          try await ctx.waitForJS(page.browser, "document.getElementById('p').value === '\(password)' && document.getElementById('c').value === '\(password)'", timeout: 10)
          return password
        }
        @MainActor func send(as name: String? = nil, in page: StrongPasswordPage) async throws {
          _ = try await ctx.js(page.browser, "(function(){ \(name.map { "document.getElementById('u').value = '\($0)';" } ?? "") document.getElementById('go').click(); return true; })()")
          try await ctx.waitForJS(page.browser, "!!(window.__result && window.__result.submitted && window.__result.submitted.same)", timeout: 5)
        }

        /// A `dew screenshot` of the window with the list open: the password is covered, the row around it shows.
        @MainActor func expectCovered(_ name: String, in page: StrongPasswordPage) async throws {
          let password = try ctx.unwrap(controller.suggestions[page.tab]?.strongPasswords.first, "the password in the row")
          // Any six characters in a row: one misread (a slashed 0 as @) doesn't hide the rest, and none may show under the cover.
          let characters = Array(password)
          let groups = (0...(characters.count - 6)).map { String(characters[$0..<($0 + 6)]) }
          let list = try ctx.unwrap(E2EViewFrames.frame(SuggestionsOverlay.passwordsProbeID, in: w), "the list on screen").insetBy(dx: -12, dy: -12)
          /// The text of the whole list in a picture of the window, enlarged: macOS 15 can't read a password at the row's size.
          @MainActor func listText(_ image: CGImage, _ what: String) throws -> [String] {
            let part = try ctx.unwrap(image.cropping(to: E2EMotionFrames.pixels(of: list, in: image, w)), "the list in the picture")
            let large = try ctx.unwrap(RealWorldSuites.scaled(part, width: part.width * 3), "the list, enlarged")
            if let png = E2ECapture.pngData(large) { _ = ctx.attach(png, name: "passwords-strong-\(name)-\(what)-enlarged.png") }
            return E2ESecretCaptures.text(in: large)
          }
          let plain = try listText(try ctx.unwrap(E2ECapture.windowImage(w), "a plain capture"), "plain")
          ctx.expect(groups.contains { E2ESecretCaptures.contains(plain, $0) }, "\(name): a plain capture has the password (the check can see it)",
                     "\(plain)")
          let file = FileManager.default.temporaryDirectory.appendingPathComponent("strong-\(UUID().uuidString).png")
          defer { try? FileManager.default.removeItem(at: file) }
          var args = DewArguments()
          args.options["output"] = file.path
          _ = try await commands.screenshot(args)
          let png = try Data(contentsOf: file)
          _ = ctx.attach(png, name: "passwords-strong-\(name).png")
          let source = try ctx.unwrap(CGImageSourceCreateWithData(png as CFData, nil), "the picture")
          let picture = try ctx.unwrap(CGImageSourceCreateImageAtIndex(source, 0, nil), "the picture")
          let words = try listText(picture, "covered"), all = E2ESecretCaptures.text(in: picture)
          ctx.expect(!groups.contains { E2ESecretCaptures.contains(words + all, $0) }, "\(name): the password isn't in the picture")
          ctx.expect(E2ESecretCaptures.contains(words, HiddenFromAgents.placeholder), "\(name): it's covered", "\(words)")
          // Not the whole title: text recognition has misread its last letter on macOS 26.
          ctx.expect(E2ESecretCaptures.contains(words, "Use a strong"), "\(name): the row around it shows", "\(words)")
        }
        /// No picture when `change` happens as it's taken.
        @MainActor func expectDropped(_ what: String, _ change: @escaping @MainActor () async -> Void) async {
          DewCommands.e2eBeforeWindowCapture = change
          defer { DewCommands.e2eBeforeWindowCapture = nil }
          do {
            _ = try await commands.windowImage(w)
            ctx.expect(false, "\(what): the picture is dropped")
          } catch {
            let why = (error as? DewCommands.Failure)?.message ?? "\(error)"
            ctx.expect(why.contains("a password Dew suggests was"), "\(what): the picture is dropped", why)
          }
        }
        ctx.onCleanup { DewCommands.e2eBeforeWindowCapture = nil }

        try await ctx.step("the new-password box offers a strong password, and a pick fills both boxes") {
          let page = first
          try await focus("p", in: page)
          ctx.expectEqual(controller.suggestions[page.tab]?.rowCount, 1, "one row")
          try await ctx.waitUntil("the row drawn", timeout: 3) { E2EViewFrames.frame(SuggestionsOverlay.passwordsProbeID, in: w) != nil }
          try await shot("signup-row")

          // An agent's ⏎, then its ↑: once the ↑ has moved the highlight, the ⏎ before it has been and gone.
          try await agentKey("Enter", 13, in: page)
          try await agentKey("ArrowUp", 38, in: page)
          try await ctx.waitUntil("the agent's ↑ moved the highlight", timeout: 5) { controller.suggestions[page.tab]?.selectedIndex == -1 }
          ctx.expectEqual(controller.suggestions[page.tab]?.visible, true, "an agent's ⏎ picks nothing: the list is still open")
          ctx.expectEqual(try await ctx.js(page.browser, "document.getElementById('p').value").string, "", "and nothing is filled")
          ctx.expectEqual(try kept.keptPasswords().count, 0, "or kept")
          try await expectCovered("screenshot", in: page)
          let shown = try await placedList(in: w)
          await expectDropped("moved and back") {
            let home = shown.frame
            for frame in [home.offsetBy(dx: 0, dy: 60), home] {
              shown.frame = frame
              await DewCommands.drawNow(w)
            }
          }
          await expectDropped("closed") {
            controller.hide(tabID: page.tab)
            _ = await ctx.poll(timeout: 3) { !SuggestionList.showsPassword(in: w) }
          }
          await expectDropped("opened") { try? await focus("p", in: page) }
          try await ctx.waitUntil("the list is open again", timeout: 5) { controller.suggestions[page.tab]?.visible == true }
          try await agentKey("ArrowUp", 38, in: page)
          try await ctx.waitUntil("the highlight moved off", timeout: 5) { controller.suggestions[page.tab]?.selectedIndex == -1 }
          try await agentKey("ArrowDown", 40, in: page)
          try await ctx.waitUntil("the row highlighted again", timeout: 5) { controller.suggestions[page.tab]?.selectedIndex == 0 }

          let password = try await pick(0, in: page, byReturn: true)
          try await ctx.waitUntil("the list gone from the window", timeout: 3) { !SuggestionList.showsPassword(in: w) }
          _ = try await commands.windowImage(w)
          ctx.expectEqual(try kept.keptPasswords().count, 1, "kept from the pick on")
          try await shot("signup-picked", dark: false)
          try await send(as: username, in: page)
          try await ctx.waitUntil("the login saved", timeout: 5) { (try? controller.store.password(host: host, username: username)) == password }
          ctx.expect(controller.pendingSaves[page.tab] == nil, "no prompt")
          ctx.expectEqual(try kept.keptPasswords().count, 0, "the login has it: no copy left")
          try await ctx.waitUntil("the toast", timeout: 3) { app.toasts.visibleToasts.contains { $0.title == "Password saved" } }
          let toast = try ctx.unwrap(app.toasts.visibleToasts.first { $0.title == "Password saved" }, "the toast")
          try await ctx.waitUntil("the toast on screen", timeout: 3) { E2EViewFrames.frame("toast.\(toast.id)", in: w) != nil }
          try await ctx.waitUntilStill("the toast at rest") { UISuites.toastStack(in: w) ?? w.contentView }
          try await shot("saved")
        }

        try await ctx.step("a page that turns it down: one without symbols, and the login follows") {
          let page = first
          clear()
          try await open("/passwords/strong-signup.html?refuse=1", "refuse=1", in: page)
          try await focus("p", in: page)
          _ = try await pick(0, in: page)
          try await send(as: username, in: page)
          try await ctx.waitForJS(page.browser, "document.getElementById('error').textContent !== '' && document.getElementById('p').value === ''", timeout: 5)
          try await focus("p", in: page)
          ctx.expectEqual(controller.suggestions[page.tab]?.rowCount, 2, "and one without symbols")
          try await shot("refused")
          let plain = try await pick(1, in: page)
          ctx.expect(plain.allSatisfy { $0.isLetter || $0.isNumber }, "letters and digits")
          try await send(in: page)
          try await ctx.waitUntil("the login has the second one", timeout: 5) { (try? controller.store.password(host: host, username: username)) == plain }
          ctx.expect(controller.pendingSaves[page.tab] == nil, "no prompt")
        }

        try await ctx.step("Length and Symbols: the button, the slider and the switch change it, no arrow key or agent does, and a pick is remembered") {
          clear()
          let page = try await newPage(ctx.fixture("/passwords/strong-signup.html?controls=1"))
          try await focus("p", in: page)
          @MainActor func shown() -> PasswordsController.StrongControls? { controller.suggestions[page.tab]?.controls }
          @MainActor func password() -> String { controller.suggestions[page.tab]?.strongPasswords.first ?? "" }
          let first = password()
          try await ctx.waitUntil("the list drawn", timeout: 3) { SuggestionList.showsPassword(in: w) }
          let list = try await placedList(in: w), closed = list.frame
          let button = try ctx.unwrap(list.controlsButton, "the row's button")
          @MainActor func agentClick(_ view: NSView) async throws {
            let at = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
            let target = "\(Int(at.x)),\(Int(w.frame.height - at.y))"
            _ = try await commands.asAgentInput { try await commands.uiClick(target) }
            try await personsTurn()
          }
          try await agentClick(button)
          try await agentKey("ArrowUp", 38, in: page)
          try await ctx.waitUntil("the agent's keys have been", timeout: 5) { controller.suggestions[page.tab]?.selectedIndex == -1 }
          ctx.expect(shown() == nil, "an agent's click opens nothing")
          try await agentKey("ArrowDown", 40, in: page)
          try await ctx.waitUntil("the row highlighted again", timeout: 5) { controller.suggestions[page.tab]?.selectedIndex == 0 }
          try press("→", 124, in: page, taken: false)
          ctx.expect(shown() == nil, "nor does →")
          let responder = w.firstResponder

          button.action?()
          try await ctx.waitUntil("the controls drawn", timeout: 3) { list.controls != nil && list.frame.height > closed.height }
          ctx.expectEqual(password(), first, "opening keeps the password")
          ctx.expect(abs(list.frame.minY - closed.minY) < 0.5, "the row stays where it was", "\(closed) \(list.frame)")
          let controls = try ctx.unwrap(list.controls, "the controls")
          ctx.expectEqual(button.accessibilityLabel(), "Length and symbols", "the button's name to VoiceOver")
          ctx.expect(button.isAccessibilityExpanded(), "and it says it's open")
          ctx.expectEqual(controls.slider.accessibilityLabel(), "Length", "the slider's name")
          ctx.expectEqual(controls.slider.accessibilityValue() as? String, "20", "and its value")
          ctx.expectEqual(controls.toggle.accessibilityLabel(), "Symbols", "the switch's name")
          try await shot("open")
          try await agentClick(controls.toggle)
          for (name, code) in [("←", UInt16(123)), ("→", 124), ("↑", 126), ("↓", 125)] { try press(name, code, in: page, taken: false) }
          try await agentKey("ArrowUp", 38, in: page)
          _ = try await ctx.js(page.browser, "document.title")
          ctx.expectEqual(shown()?.symbols, true, "an agent's click doesn't turn symbols off")
          ctx.expectEqual(controls.toggle.state, .on, "or leave the switch looking off")
          ctx.expectEqual(password(), first, "nor any arrow key")
          ctx.expectEqual(controller.suggestions[page.tab]?.selectedIndex, 0, "↑ stays on the password, for ⏎")

          try slide(to: 28, in: list)
          ctx.expectEqual(password().count, 28, "the slider's length")
          try await ctx.waitUntil("the longest drawn", timeout: 3) { list.controls?.shown?.length == 28 }
          try await shot("longest")
          ctx.expectEqual(try await ctx.js(page.browser, "[document.activeElement.id, document.getElementById('p').value].join()").string, "p,", "the box keeps the keyboard, empty")
          ctx.expect(w.firstResponder === responder, "and the page its window's")
          try press("⎋", 53, in: page)
          ctx.expectEqual(password(), first, "Esc puts the first one back")
          ctx.expect(shown() == nil && controller.suggestions[page.tab]?.visible == true, "and folds the controls, the list still open")

          // As VoiceOver works them.
          _ = button.accessibilityPerformPress()
          let spoken = try ctx.unwrap(list.controls, "VoiceOver's press opens the controls")
          _ = spoken.slider.accessibilityPerformIncrement()
          ctx.expect((shown()?.length ?? 0) > 20, "its adjustment makes it longer", "\(shown()?.length ?? 0)")
          _ = spoken.toggle.accessibilityPerformPress()
          ctx.expectEqual(shown()?.symbols, false, "its press turns symbols off")
          try slide(to: 26, in: list)
          try await ctx.waitUntil("drawn", timeout: 3) { list.controls?.shown?.length == 26 && list.controls?.shown?.symbols == false }
          try await shot("longer-no-symbols")
          try await expectCovered("open-screenshot", in: page)
          ctx.expectEqual(app.preferences.strongPasswordChoice, .standard, "nothing is remembered before a pick")
          ctx.expectEqual(try kept.keptPasswords().count, 0, "or kept")
          let picked = try await pick(0, in: page, byReturn: true)
          ctx.expectEqual(picked.count, 26, "⏎ uses the password")
          ctx.expectEqual(app.preferences.strongPasswordChoice, StrongPasswordChoice(length: 26, symbols: false), "the pick is remembered")
        }

        try await ctx.step("a site's limits win, and aren't remembered") {
          clear()
          let page = try await newPage(ctx.fixture("/passwords/strong-signup.html?max=16&rules=required:%20lower;%20required:%20upper;%20required:%20digit"))
          try await focus("p", in: page)
          ctx.expectEqual(controller.suggestions[page.tab]?.strongPasswords.first?.count, 16, "the remembered 26, as near as the site lets it")
          let list = try await placedList(in: w)
          list.controlsButton?.action?()
          let shown = try ctx.unwrap(controller.suggestions[page.tab]?.controls, "the controls")
          ctx.expectEqual(shown.lengths, 12...16, "the slider ends at the site's")
          ctx.expectEqual(shown.symbolsRule, .refused, "no symbols there")
          try await ctx.waitUntil("the controls drawn", timeout: 3) { shownList(in: w)?.controls != nil }
          ctx.expectEqual(try await placedList(in: w).controls?.toggle.isEnabled, false, "the switch is off for good")
          ctx.expectEqual(try await placedList(in: w).controls?.toggle.accessibilityHelp(), "Not allowed by this site", "and VoiceOver says why")
          try await shot("site-limits")
          try slide(to: 14, in: list)
          let picked = try await pick(0, in: page)
          ctx.expectEqual(picked.count, 14, "shorter still")
          ctx.expectEqual(app.preferences.strongPasswordChoice, StrongPasswordChoice(length: 26, symbols: false), "this site's 16 isn't every site's")
        }

        try await ctx.step("near the bottom of the window it opens above the box, and unfolding keeps its side") {
          clear()
          app.preferences.strongPasswordChoice = .standard
          let page = try await newPage(ctx.fixture("/passwords/strong-signup.html?bottom=1&refuse=1"))
          try await focus("p", in: page)
          try await ctx.waitUntil("the list drawn", timeout: 3) { SuggestionList.showsPassword(in: w) }
          try await UISuites().windowAtRest(ctx, "above settled", in: w)
          let list = try await placedList(in: w), closed = list.frame
          try await shot("above-closed", dark: false)
          let button = try ctx.unwrap(list.controlsButton, "the row's button")
          @MainActor func places() -> [CGRect] { [button, list.passwordRow].compactMap { $0 }.map { $0.convert($0.bounds, to: nil) } }
          let before = places()
          ctx.expectEqual(before.count, 2, "the row and its button")
          @MainActor func expectStill(_ what: String) {
            let now = places()
            ctx.expect(now.count == 2 && zip(now, before).allSatisfy { abs($0.minX - $1.minX) < 0.5 && abs($0.minY - $1.minY) < 0.5 },
                       "\(what): the row and its button stay where they were", "\(before) \(now)")
          }
          let box = try await ctx.js(page.browser, "document.getElementById('p').getBoundingClientRect().top").double ?? 0
          ctx.expect(abs(closed.maxY - (CGFloat(box) - 2)) < 1.5, "2 pt over the box", "\(closed) \(box)")
          button.action?()
          try await ctx.waitUntil("the controls drawn", timeout: 3) { list.controls != nil && list.frame.height > closed.height }
          try await UISuites().windowAtRest(ctx, "above open settled", in: w)
          expectStill("unfolded")
          ctx.expect((list.controls?.frame.maxY ?? .infinity) <= (list.passwordRow?.frame.minY ?? 0) + 0.5, "the controls are over the row")
          button.action?()
          try await ctx.waitUntil("folded", timeout: 3) { list.controls == nil && abs(list.frame.height - closed.height) < 0.5 }
          expectStill("folded")
          button.action?()
          try await ctx.waitUntil("open again", timeout: 3) { list.controls != nil && list.frame.height > closed.height }
          try await shot("above")

          // Turned down there: "Use one without symbols" under the row stays while they're open, so nothing moves.
          _ = try await pick(0, in: page)
          try await send(in: page)
          try await focus("p", in: page)
          let again = try await placedList(in: w), two = again.frame
          let offered = controller.suggestions[page.tab]?.strongPasswords ?? []
          ctx.expectEqual(offered.count, 2, "one without symbols too")
          try await shot("above-refused-closed", dark: false)
          let toggle = try ctx.unwrap(again.controlsButton, "the row's button")
          @MainActor func spots() -> [CGRect] { [toggle, again.passwordRow].compactMap { $0 }.map { $0.convert($0.bounds, to: nil) } }
          var start = spots()
          @MainActor func expectNoGap(_ what: String) async throws {
            try await UISuites().windowAtRest(ctx, "\(what) settled", in: w)
            let now = spots()
            ctx.expect(now.count == 2 && start.count == 2 && zip(now, start).allSatisfy { abs($0.minX - $1.minX) < 0.5 && abs($0.minY - $1.minY) < 0.5 },
                       "\(what): the row and its button stay where they were", "\(start) \(now)")
            ctx.expect(abs(again.frame.maxY - two.maxY) < 0.5, "\(what): the list still ends at its box", "\(two) \(again.frame)")
          }
          ctx.expect(abs(two.maxY - closed.maxY) < 1.5, "2 pt over the box, with two rows", "\(closed) \(two)")
          toggle.action?()
          try await ctx.waitUntil("the controls drawn", timeout: 3) { again.controls != nil && again.frame.height > two.height }
          try await expectNoGap("unfolded over two rows")
          try slide(to: 16, in: again)
          ctx.expectEqual(controller.suggestions[page.tab]?.strongPasswords.map(\.count), [16, 16], "both as long as Length says")
          try await ctx.waitUntil("drawn", timeout: 3) { again.controls?.shown?.length == 16 }
          try await expectNoGap("shorter")
          try await shot("above-refused-open")
          try turnSymbols(false, in: again)
          ctx.expectEqual(controller.suggestions[page.tab]?.controls?.symbols, false, "symbols off")
          try await expectNoGap("without symbols")
          for (name, code, row) in [("ArrowDown", 40, 1), ("ArrowUp", 38, 0), ("ArrowDown", 40, 1)] {
            try await agentKey(name, code, in: page)
            try await ctx.waitUntil("\(name) goes to password \(row)", timeout: 5) { controller.suggestions[page.tab]?.selectedIndex == row }
          }
          try press("⎋", 53, in: page)
          try await ctx.waitUntil("folded", timeout: 3) { again.controls == nil }
          try await expectNoGap("folded")
          ctx.expectEqual(controller.suggestions[page.tab]?.strongPasswords, offered, "Esc puts both back")

          // Folded with symbols off, the list is one row, and still is as they open again.
          toggle.action?()
          try turnSymbols(false, in: again)
          toggle.action?()
          try await ctx.waitUntil("folded to one row", timeout: 3) { again.controls == nil && again.frame.height < two.height }
          try await UISuites().windowAtRest(ctx, "one row settled", in: w)
          ctx.expectEqual(controller.suggestions[page.tab]?.rowCount, 1, "none without symbols under one without them")
          start = spots()
          let one = again.frame.height
          toggle.action?()
          try await ctx.waitUntil("open over one row", timeout: 3) { again.controls != nil && again.frame.height > one }
          ctx.expectEqual(controller.suggestions[page.tab]?.rowCount, 1, "nor as they open again")
          try await expectNoGap("open again with symbols off")
          try turnSymbols(true, in: again)
          ctx.expectEqual(controller.suggestions[page.tab]?.controls?.symbols, true, "symbols on again")
          try await expectNoGap("symbols on again")
        }

        try await ctx.step("from a form with no username: had back on the login form") {
          clear()
          // A tab of its own: the other one remembers the username it sent.
          let page = try await newPage(ctx.fixture("/passwords/strong-signup.html?nouser=1"))
          try await focus("p", in: page)
          let password = try await pick(0, in: page)
          try await send(in: page)
          try await open("/passwords/login.html", "login.html", in: page)
          try await focus("p", in: page)
          ctx.expectEqual(controller.suggestions[page.tab]?.kept.count, 1, "the suggested password")
          ctx.expectEqual(controller.suggestions[page.tab]?.credentials.count, 0, "no login was made of it")
          try await shot("had-back")
          controller.selectRow(tabID: page.tab, index: 0)
          try await ctx.waitForJS(page.browser, "document.getElementById('p').value === '\(password)'", timeout: 10)
        }

        try await ctx.step("in a Peek, over it, and out of captures of the window") {
          clear()
          let opener = try await newPage(ctx.fixture("/passwords/popup-site.html"))
          let tab = try ctx.unwrap(app.library.tab(withID: opener.tab), "the site's page")
          try await ctx.waitForJS(opener.browser, "window.__ready === true", timeout: 15)
          let peeks = app.preferences.peekPinnedPageLinks
          app.preferences.peekPinnedPageLinks = true
          tab.pinned = true
          tab.pinnedURL = tab.url
          WindowCaptureHiding.inAutomatedRuns = true
          @MainActor func peek() -> (any BrowserHandle)? {
            guard case .popup(let handle, _)? = app.modals.current, app.runtime.isPeek(handle) else { return nil }
            return handle
          }
          @MainActor func close() {
            if let p = peek() { app.runtime.closePeek(p); app.modals.dismissPopup(browserID: p.id) }
            tab.pinned = false
            app.preferences.peekPinnedPageLinks = peeks
            WindowCaptureHiding.inAutomatedRuns = false
          }
          ctx.onCleanup { close() }
          _ = try await ctx.js(opener.browser, """
            (function () { var a = document.getElementById('peek-login'); a.href = '/passwords/strong-signup.html'; a.click(); return true; })()
            """, userGesture: true)
          try await ctx.waitUntil("Peek shows", timeout: 10) { peek() != nil }
          let handle = try ctx.unwrap(peek(), "the Peek")
          try await ctx.waitForJS(handle, "window.__ready === true && document.visibilityState === 'visible'", timeout: 15)
          let page = StrongPasswordPage(tab: try ctx.unwrap(passwords.popupPageID(of: handle), "the Peek's page id"), browser: handle)
          try await UISuites().windowAtRest(ctx, "Peek settled", in: w)
          try await focus("p", in: page)
          try await ctx.waitUntil("the row drawn over the Peek", timeout: 3) { E2EViewFrames.frame(SuggestionsOverlay.passwordsProbeID, in: w) != nil }
          try await UISuites().windowAtRest(ctx, "Peek list settled", in: w)
          let password = try ctx.unwrap(controller.suggestions[page.tab]?.strongPasswords.first, "the password in the row")
          if WindowCaptureHiding.masksLayers {
            let secret = [password] + password.split(separator: "-").map(String.init)
            let row = try await E2ESecretCaptures.expectLeftOut(ctx, w, SuggestionsOverlay.passwordsProbeID, "the suggested password",
                                                                secret: secret, kept: "Use a strong password")
            ctx.capture(w, "passwords-strong-peek-left-out")
            try await E2ESecretCaptures.expectReadableUnmasked(ctx, w, row, "the suggested password", secret: secret)
            WindowCaptureHiding.hide(row, false)
            try await UISuites().windowAtRest(ctx, "Peek list shown settled", in: w)
          } else {
            ctx.log("this macOS can't leave one view out of captures: only an agent's picture is checked")
          }
          ctx.capture(w, "passwords-strong-peek")
          try await expectCovered("peek-screenshot", in: page)
          _ = try await pick(0, in: page)
          ctx.expectEqual(try kept.keptPasswords().count, 1, "kept, as on any page")
          close()
        }

        try await ctx.step("in a link's mini-window") {
          clear()
          // Its first-link tip would cover the box.
          let tips = app.preferences.enableNudges
          app.preferences.enableNudges = false
          ctx.onCleanup { app.preferences.enableNudges = tips }
          let (_, tab, mini) = try await ctx.externalMiniWindow(d, "/passwords/strong-signup.html", makeKey: PixelScreen.wantsTwoX)
          for toast in app.toasts.toasts { app.toasts.dismiss(id: toast.id) }
          try await PixelScreen.moveToTwoX(mini, ctx)
          mini.setContentSize(Metrics.miniWindowMin)
          let page = StrongPasswordPage(tab: tab.id, browser: try ctx.unwrap(d.e2eBrowser(tabID: tab.id.uuidString), "its browser"))
          try await focus("p", in: page)
          // At its smallest: the list is whole, open too.
          try await ctx.waitUntil("the list drawn in it", timeout: 3) { SuggestionList.showsPassword(in: mini) }
          let list = try await placedList(in: mini)
          for name in ["mini-window-closed", "mini-window-open"] {
            if name == "mini-window-open" {
              list.controlsButton?.action?()
              try await ctx.waitUntil("the controls drawn", timeout: 3) { list.controls != nil }
            }
            try await UISuites().windowAtRest(ctx, "\(name) settled", in: mini)
            ctx.expect(list.superview?.bounds.contains(list.frame) == true, "\(name): inside the page", "\(list.frame) in \(list.superview?.bounds ?? .zero)")
            try await shot(name, in: mini)
          }
          _ = try await pick(0, in: page)
        }
      }

      // Like Chrome, Safari and Arc: the list under a login field opens on its own only for a site Dew has logins for.
      // With none, the field shows nothing; the title-bar key button still opens Settings › Passwords (every login, to
      // copy, and Import). Background: the field is focused by script, the key button's action called.
      s.test("passwords: a login field on a site with no saved logins opens no list; the key button opens Settings › Passwords",
             timeout: 90, requires: web) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let passwords = try ctx.unwrap(system.passwords, "PasswordsSystem wired")
        try ctx.require(PasswordsSystem.usesTestStore, "E2E uses the in-memory password store (never the Keychain)")
        if let extensions = system.extensions, extensions.currentPasswordManager != ExtensionDefaults.builtIn {
          extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
        }
        try await ctx.waitUntil("Dew is the default password manager", timeout: 3) { passwords.controller.isActive }
        let url = try ctx.fixture("/passwords/login.html")
        let host = try ctx.unwrap(url.host(), "fixture host")
        // Never imported (the import row's case), and a login saved for another site only.
        let imported = passwords.importedPasswords
        passwords.importedPasswords = false
        for c in passwords.controller.credentials(forPageHost: host) { try? passwords.controller.store.delete(host: c.host, username: c.username) }
        try passwords.controller.store.save(host: "other-site.example", username: "e2e-elsewhere", password: "e2e-pass-9", label: "")
        passwords.controller.storeDidChange()
        ctx.onCleanup {
          passwords.importedPasswords = imported
          try? passwords.controller.store.delete(host: "other-site.example", username: "e2e-elsewhere")
          try? passwords.controller.store.delete(host: host, username: "e2e-here")
          passwords.controller.storeDidChange()
        }
        let tabID = await d.e2eCreateTab(url: url, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
        let tab = try ctx.unwrap(UUID(uuidString: tabID), "tab id")
        ctx.onCleanup { await d.e2eCloseTab(id: tabID) }
        try await ctx.waitUntil("login page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
        let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "page browser")
        try await ctx.waitForJS(browser, "window.__ready === true && !!document.getElementById('u')", timeout: 15)
        try await ctx.waitUntil("fields message", timeout: 10) { passwords.controller.tabsWithLoginFields.contains(tab) }
        let focusUsername = "(function(){ var u = document.getElementById('u'); u.focus(); u.dispatchEvent(new PointerEvent('pointerdown', {bubbles: true})); return true; })()"
        // The page's focus messages, counted once the app has handled them: "no list" is checked only after one arrived.
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let forward = app.runtime.onScriptMessage
        var focusesHandled = 0
        app.runtime.onScriptMessage = { name, body, origin, isMainFrame, id in
          forward?(name, body, origin, isMainFrame, id)
          if name == PasswordsPageScript.messageName, id == tab,
             let object = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any], object["type"] as? String == "focus" {
            focusesHandled += 1
          }
        }
        ctx.onCleanup { app.runtime.onScriptMessage = forward }

        try await ctx.step("no logins for the site: focusing the username shows no list") {
          let before = focusesHandled
          _ = try await ctx.js(browser, focusUsername)
          try await ctx.waitUntil("the username's focus handled", timeout: 5) { focusesHandled > before }
          ctx.capture(w, "passwords-no-logins-field")
          ctx.expect(passwords.controller.suggestions[tab]?.visible != true, "no list on a site with no saved logins",
                     "\(passwords.controller.suggestions[tab]?.rowCount ?? 0) rows")
        }

        try await ctx.step("the key button opens Settings › Passwords, whichever section was open last") {
          ctx.expect(passwords.showsKeyButton(tabID: tab), "title-bar key button shown")
          system.env.autofillSection = .addresses
          passwords.keyButtonAction(tabID: tab)
          try await ctx.waitUntil("Settings", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "accountPreferences" }
          try await UISuites().windowAtRest(ctx, "Settings › Passwords settled", in: w)
          ctx.capture(w, "passwords-no-logins-key-button")
          ctx.expectEqual(system.env.autofillSection, .passwords, "on Passwords")
          system.env.modals.dismiss()
          try await ctx.waitUntil("Settings closed", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == nil }
        }

        try await ctx.step("a login for the site: the list opens with it, More Passwords and the import row") {
          try passwords.controller.store.save(host: host, username: "e2e-here", password: "e2e-pass-8", label: "")
          passwords.controller.storeDidChange()
          _ = try await ctx.js(browser, "(document.activeElement && document.activeElement.blur(), true)")
          _ = try await ctx.js(browser, focusUsername)
          try await ctx.waitUntil("suggestions visible", timeout: 10) { passwords.controller.suggestions[tab]?.visible == true }
          let suggestion = try ctx.unwrap(passwords.controller.suggestions[tab], "suggestion")
          ctx.expectEqual(suggestion.credentials.map(\.username), ["e2e-here"], "the site's login")
          ctx.expect(suggestion.showsImportRow, "the import row, until the first import")
          try await ctx.waitUntil("suggestions drawn", timeout: 3) { E2EViewFrames.frame(SuggestionsOverlay.passwordsProbeID, in: w) != nil }
          try await UISuites().windowAtRest(ctx, "site logins suggestions settled", in: w)
          ctx.capture(w, "passwords-site-logins-field")
        }
      }

      // Settings › Passwords locked: Touch ID waits in the lock's own glyph (no macOS sheet); a recognized finger opens
      // the list; a failed one (Touch ID gives up) leaves Unlock, the account password in the sheet. E2E has no sensor:
      // the scripted authenticator stands in for the glyph and answers each wait (`ScriptedTouchIDAuthenticator`).
      s.test("passwords: Settings › Passwords locked waits for Touch ID in the lock, no sheet; a failed touch leaves the password",
             timeout: 90, requires: [.shellDriver, .commandDriver]) { ctx in
        let (_, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let passwords = try ctx.unwrap(system.passwords, "PasswordsSystem wired")
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        try ctx.require(PasswordsSystem.usesTestStore, "E2E uses the in-memory password store (never the Keychain)")
        if let extensions = system.extensions, extensions.currentPasswordManager != ExtensionDefaults.builtIn {
          extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
        }
        try await ctx.waitUntil("Dew is the default password manager", timeout: 3) { passwords.controller.isActive }
        let touchID = ScriptedTouchIDAuthenticator()
        let original = passwords.authenticator
        passwords.authenticator = touchID
        let scheme = app.colorScheme
        app.colorScheme = .light
        try passwords.controller.store.save(host: "example.com", username: "e2e-touch-id", password: "e2e-pass-touch", label: "")
        passwords.controller.storeDidChange()
        // The lists share one unlock for the app's run: one an earlier test opened would still be open.
        passwords.managerUnlock.lock()
        ctx.onCleanup {
          if E2EDrivers.commands?.e2ePresentedModalID == "accountPreferences" { system.env.modals.dismiss() }
          passwords.authenticator = original
          passwords.managerUnlock.lock()
          app.colorScheme = scheme
          try? passwords.controller.store.delete(host: "example.com", username: "e2e-touch-id")
          passwords.controller.storeDidChange()
        }
        @MainActor func shown(_ id: String) -> Bool { E2EViewFrames.frame(id, in: w) != nil }
        /// The sentence of the lock on screen (Passwords' or Cards').
        @MainActor func lockSentence() -> String? {
          func find(_ v: NSView) -> PasswordsLock? {
            if let lock = v as? PasswordsLock, !lock.isHiddenOrHasHiddenAncestor { return lock }
            for s in v.subviews { if let f = find(s) { return f } }
            return nil
          }
          return w.contentView.flatMap(find)?.sentence
        }

        try await ctx.step("opened locked: the Touch ID glyph waits in the lock, with Use password; no sheet") {
          system.env.autofillSection = .passwords
          system.env.modals.present(.accountPreferences(.passwordManager), keyboardShortcut: false)
          try await ctx.waitUntil("Settings open", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "accountPreferences" }
          _ = try await ctx.visibleControl("passwords.lock.touchID", in: w, "the Touch ID glyph in the lock", timeout: 5)
          try await ctx.waitUntil("a Touch ID wait", timeout: 5) { touchID.current?.isWaiting == true }
          _ = try await ctx.visibleControl("passwords.lock.usePassword", in: w, "Use password")
          ctx.expect(!shown("passwords.lock.unlock"), "no Unlock beside the glyph")
          ctx.expectEqual(lockSentence(), PasswordsLock.touchIDText("passwords"), "the line offers Touch ID")
          ctx.expect(touchID.sheetReasons.isEmpty, "no sheet", "\(touchID.sheetReasons)")
          ctx.expect(!passwords.managerUnlocked && !shown("passwords.row"), "still locked")
          try await UISuites().windowAtRest(ctx, "Touch ID lock settled", in: w)
          ctx.capture(w, "passwords-lock-touch-id")
        }

        try await ctx.step("another tab hides the lock and ends its wait; back on Passwords, a new wait") {
          let first = try ctx.unwrap(touchID.current, "the first wait")
          let addresses = try await ctx.visibleControl("autofill.section.addresses", in: w, "the Addresses tab")
          await E2EInput.click(at: NSPoint(x: addresses.midX, y: addresses.midY), in: w)
          try await ctx.waitUntil("the wait ended", timeout: 5) { !first.isWaiting && !shown("passwords.lock.touchID") }
          let passwordsTab = try await ctx.visibleControl("autofill.section.passwords", in: w, "the Passwords tab")
          await E2EInput.click(at: NSPoint(x: passwordsTab.midX, y: passwordsTab.midY), in: w)
          _ = try await ctx.visibleControl("passwords.lock.touchID", in: w, "the Touch ID glyph again", timeout: 5)
          try await ctx.waitUntil("a new Touch ID wait", timeout: 5) { touchID.started == 2 && touchID.current?.isWaiting == true }
          ctx.expect(touchID.sheetReasons.isEmpty, "no sheet", "\(touchID.sheetReasons)")
        }

        try await ctx.step("a recognized finger opens the list, still no sheet") {
          touchID.touch(recognized: true)
          _ = try await ctx.visibleControl("passwords.row", in: w, "the saved login's row", timeout: 5)
          ctx.expect(passwords.managerUnlocked, "the shared unlock is open")
          ctx.expect(!shown("passwords.lock.touchID"), "the lock is gone")
          ctx.expectEqual(touchID.started, 2, "no other wait")
          ctx.expect(touchID.sheetReasons.isEmpty, "no sheet", "\(touchID.sheetReasons)")
        }

        try await ctx.step("the lock comes back (5 idle minutes, sleep): Touch ID waits again, no sheet") {
          passwords.managerUnlock.lock()
          _ = try await ctx.visibleControl("passwords.lock.touchID", in: w, "the Touch ID glyph again", timeout: 5)
          try await ctx.waitUntil("a second Touch ID wait", timeout: 5) { touchID.started == 3 && touchID.current?.isWaiting == true }
          ctx.expect(!shown("passwords.row"), "the list is hidden")
          ctx.expect(touchID.sheetReasons.isEmpty, "no sheet", "\(touchID.sheetReasons)")
        }

        try await ctx.step("a failed touch: Touch ID gives up, Unlock (the password) is the way in, still locked") {
          touchID.touch(recognized: false)
          _ = try await ctx.visibleControl("passwords.lock.unlock", in: w, "Unlock", timeout: 5)
          ctx.expect(!shown("passwords.lock.touchID") && !shown("passwords.lock.usePassword"), "no glyph after Touch ID gave up")
          ctx.expectEqual(lockSentence(), PasswordsLock.passwordText, "the sentence offers only the Mac's password")
          ctx.expect(!passwords.managerUnlocked && !shown("passwords.row"), "still locked")
          ctx.expect(touchID.sheetReasons.isEmpty, "no sheet until Unlock", "\(touchID.sheetReasons)")
          // Dew back in front doesn't bring the glyph back while the lock shows: Touch ID gave up.
          NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
          _ = await ctx.poll(timeout: 0.3) { touchID.started != 3 }
          ctx.expectEqual(touchID.started, 3, "no new wait while Touch ID has given up")
          try await UISuites().windowAtRest(ctx, "Touch ID failed lock settled", in: w)
          ctx.capture(w, "passwords-lock-touch-id-failed")
        }

        try await ctx.step("Unlock asks with the sheet (the account password): a cancel keeps the lock, a yes opens the list") {
          touchID.passwordAnswer = false
          let unlock = try await ctx.visibleControl("passwords.lock.unlock", in: w, "Unlock")
          await E2EInput.click(at: NSPoint(x: unlock.midX, y: unlock.midY), in: w)
          try await ctx.waitUntil("the sheet asked", timeout: 5) { touchID.sheetReasons.count == 1 }
          let unlockedAfterCancel = await ctx.poll(timeout: 0.3) { passwords.managerUnlocked || shown("passwords.row") }
          ctx.expect(!unlockedAfterCancel, "a canceled sheet keeps the lock")
          touchID.passwordAnswer = true
          await E2EInput.click(at: NSPoint(x: unlock.midX, y: unlock.midY), in: w)
          _ = try await ctx.visibleControl("passwords.row", in: w, "the saved login's row", timeout: 5)
          ctx.expectEqual(touchID.sheetReasons, ["access your saved passwords", "access your saved passwords"], "the sheet asked twice")
          ctx.expect(passwords.managerUnlocked, "the shared unlock is open")
        }

        try await ctx.step("Use password while Touch ID waits: the wait ends and the sheet asks") {
          passwords.managerUnlock.lock()
          _ = try await ctx.visibleControl("passwords.lock.touchID", in: w, "the Touch ID glyph", timeout: 5)
          try await ctx.waitUntil("a Touch ID wait", timeout: 5) { touchID.started == 4 && touchID.current?.isWaiting == true }
          let waiting = try ctx.unwrap(touchID.current, "the wait")
          let use = try await ctx.visibleControl("passwords.lock.usePassword", in: w, "Use password")
          await E2EInput.click(at: NSPoint(x: use.midX, y: use.midY), in: w)
          _ = try await ctx.visibleControl("passwords.row", in: w, "the saved login's row", timeout: 5)
          ctx.expect(!waiting.isWaiting, "the Touch ID wait ended")
          ctx.expectEqual(touchID.sheetReasons.count, 3, "the sheet asked")
        }

        try await ctx.step("the Cards lock's glyph: a recognized finger opens both lists") {
          // On Cards (open) first, then the lock comes back: the wait is the Cards lock's.
          let cardsTab = try await ctx.visibleControl("autofill.section.cards", in: w, "the Cards tab")
          await E2EInput.click(at: NSPoint(x: cardsTab.midX, y: cardsTab.midY), in: w)
          try await ctx.waitUntil("the Passwords list hidden", timeout: 5) { !shown("passwords.row") }
          passwords.managerUnlock.lock()
          _ = try await ctx.visibleControl("passwords.lock.touchID", in: w, "the Cards lock's Touch ID glyph", timeout: 5)
          try await ctx.waitUntil("a Touch ID wait on Cards", timeout: 5) { touchID.started == 5 && touchID.current?.isWaiting == true }
          touchID.touch(recognized: true)
          try await ctx.waitUntil("the Cards lock gone", timeout: 5) { passwords.managerUnlocked && !shown("passwords.lock.touchID") }
          let passwordsTab = try await ctx.visibleControl("autofill.section.passwords", in: w, "the Passwords tab")
          await E2EInput.click(at: NSPoint(x: passwordsTab.midX, y: passwordsTab.midY), in: w)
          _ = try await ctx.visibleControl("passwords.row", in: w, "the saved login's row", timeout: 5)
          ctx.expectEqual(touchID.started, 5, "Passwords opened on the Cards unlock")
          ctx.expectEqual(touchID.sheetReasons.count, 3, "no sheet")
        }

        try await ctx.step("a Mac without Touch ID (or a closed lid): the sheet asks at once, as before") {
          system.env.modals.dismiss()
          try await ctx.waitUntil("Settings closed", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == nil }
          // Its list gone from the window (Settings slides away), so the row found next is the new Settings'.
          try await ctx.waitUntil("the old list gone", timeout: 5) { !shown("passwords.row") }
          touchID.available = false
          passwords.managerUnlock.lock()
          system.env.modals.present(.accountPreferences(.passwordManager), keyboardShortcut: false)
          try await ctx.waitUntil("Settings open", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "accountPreferences" }
          try await ctx.waitUntil("the sheet asked on opening", timeout: 5) { touchID.sheetReasons.count == 4 }
          _ = try await ctx.visibleControl("passwords.row", in: w, "the saved login's row", timeout: 5)
          ctx.expectEqual(touchID.started, 5, "no Touch ID wait")
        }
      }

      // A Mac where Touch ID can't answer (no sensor, a closed lid): Settings › Passwords & AutoFill offers "Ask for your
      // Mac password", and one answer in the sheet opens the saved passwords list and fills and copies for the chosen time,
      // whichever asked; a lock or Touch ID back ends it, and Every time asks at each fill while the list keeps its 5
      // minutes. The scripted authenticator stands in for the sheet.
      s.test("passwords: without Touch ID, one Mac password opens the list, fills and copies for the chosen time; a lock, Touch ID back and Every time ask again",
             timeout: 120, requires: web) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let passwords = try ctx.unwrap(system.passwords, "PasswordsSystem wired")
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        try ctx.require(PasswordsSystem.usesTestStore, "E2E uses the in-memory password store (never the Keychain)")
        if let extensions = system.extensions, extensions.currentPasswordManager != ExtensionDefaults.builtIn {
          extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
        }
        try await ctx.waitUntil("Dew is the default password manager", timeout: 3) { passwords.controller.isActive }
        let touchID = ScriptedTouchIDAuthenticator()
        touchID.available = false
        let original = passwords.authenticator
        passwords.authenticator = touchID
        let choice = app.preferences.passwordsUnlock
        app.preferences.passwordsUnlock = .fifteenMinutes
        let scheme = app.colorScheme
        app.colorScheme = .light
        passwords.managerUnlock.lock()
        let url = try ctx.fixture("/passwords/login.html")
        let host = try ctx.unwrap(url.host, "fixture host")
        let login = SavedCredential(host: host, username: "e2e-fill-window")
        try passwords.controller.store.save(host: host, username: login.username, password: "e2e-pass-window", label: "")
        passwords.controller.storeDidChange()
        ctx.onCleanup {
          if E2EDrivers.commands?.e2ePresentedModalID == "accountPreferences" { system.env.modals.dismiss() }
          passwords.authenticator = original
          app.preferences.passwordsUnlock = choice
          app.colorScheme = scheme
          passwords.managerUnlock.lock()
          try? passwords.controller.store.delete(host: host, username: login.username)
          passwords.controller.storeDidChange()
        }
        @MainActor func shown(_ id: String) -> Bool { E2EViewFrames.frame(id, in: w) != nil }
        @MainActor func openSettings() async throws {
          system.env.autofillSection = .passwords
          system.env.modals.present(.accountPreferences(.passwordManager), keyboardShortcut: false)
          try await ctx.waitUntil("Settings open", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "accountPreferences" }
          _ = try await ctx.visibleControl("preferences.passwords.manager", in: w, "the Password manager row", timeout: 5)
        }
        @MainActor func closeSettings() async throws {
          system.env.modals.dismiss()
          try await ctx.waitUntil("Settings closed", timeout: 5) {
            E2EDrivers.commands?.e2ePresentedModalID == nil && !shown("preferences.passwords.manager")
          }
        }

        let tabID = await d.e2eCreateTab(url: url, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
        let tab = try ctx.unwrap(UUID(uuidString: tabID), "tab id")
        try await ctx.waitUntil("login page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
        let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "page browser")
        try await ctx.waitForJS(browser, "window.__ready === true && !!document.getElementById('p')", timeout: 15)
        try await ctx.waitUntil("the login form reported", timeout: 10) { passwords.controller.tabsWithLoginFields.contains(tab) }

        /// A fill from the list, as a pick does: true when the page got the login, after the sheet asked or not.
        @MainActor func fill() async throws -> Bool {
          _ = try await ctx.js(browser, "(function(){ document.getElementById('u').value = ''; document.getElementById('p').value = ''; return true; })()")
          passwords.fill(login, tabID: tab)
          return await ctx.poll(timeout: 3) {
            (try? await ctx.js(browser, "document.getElementById('u').value === 'e2e-fill-window' && document.getElementById('p').value === 'e2e-pass-window'").truthy) == true
          }
        }

        try await ctx.step("Settings › Passwords & AutoFill offers it without Touch ID, 15 minutes chosen; not with Touch ID") {
          try await openSettings()
          _ = try await ctx.visibleControl("preferences.passwords.fillUnlock", in: w, "Ask for your Mac password", timeout: 5)
          let popup = try ctx.unwrap(UIPasswordAppCardSuites.popUp(in: w.contentView, id: "preferences.picker.passwords.fillUnlock"), "its picker")
          ctx.expectEqual(popup.titleOfSelectedItem, "After 15 minutes", "the default")
          _ = try await ctx.visibleControl("passwords.row", in: w, "the saved login's row (the lists' own unlock)", timeout: 5)
          try await UISuites().windowAtRest(ctx, "Settings fill unlock settled", in: w)
          ctx.capture(w, "settings-passwords-fill-unlock")
          await UIPasswordAppCardSuites.captureOpenMenu(ctx, popup, "settings-passwords-fill-unlock-menu")
          try await closeSettings()
          touchID.available = true
          try await openSettings()
          let offeredWithTouchID = await ctx.poll(timeout: 0.5) { shown("preferences.passwords.fillUnlock") }
          ctx.expect(!offeredWithTouchID, "not offered where Touch ID answers")
          try await closeSettings()
          touchID.available = false
        }

        // Each step counts the sheets it expects from here.
        var asked = touchID.sheetReasons.count

        try await ctx.step("one unlock: a yes in Settings lets a fill through, and a fill's yes opens the list") {
          passwords.managerUnlock.lock()
          asked = touchID.sheetReasons.count
          try await openSettings()
          try await ctx.waitUntil("the sheet asked on opening", timeout: 5) { touchID.sheetReasons.count == asked + 1 }
          _ = try await ctx.visibleControl("passwords.row", in: w, "the saved login's row", timeout: 5)
          try await closeSettings()
          let first = try await fill()
          ctx.expect(first, "filled")
          ctx.expectEqual(touchID.sheetReasons.count, asked + 1, "no sheet for the fill: Settings' yes covers it")
          passwords.managerUnlock.lock()
          let second = try await fill()
          ctx.expect(second, "filled")
          ctx.expectEqual(touchID.sheetReasons.count, asked + 2, "locked: the fill asked")
          ctx.expect(passwords.managerUnlocked, "the fill's yes opened the list's unlock")
          try await openSettings()
          _ = try await ctx.visibleControl("passwords.row", in: w, "the saved login's row, no sheet", timeout: 5)
          ctx.expectEqual(touchID.sheetReasons.count, asked + 2, "Settings opened with no sheet")
          try await closeSettings()
          asked = touchID.sheetReasons.count
        }

        try await ctx.step("copies share it: no sheet while it's open") {
          let one = await passwords.authenticateFillOrCopy(reason: "copy")
          let two = await passwords.authenticateFillOrCopy(reason: "copy")
          ctx.expect(one && two, "both copies allowed")
          ctx.expectEqual(touchID.sheetReasons.count, asked, "no sheet")
          ctx.expect(passwords.managerUnlock.isLive, "still open")
        }

        try await ctx.step("it ends (sleep, a locked screen): the next fill asks again") {
          passwords.managerUnlock.lock()
          let filled = try await fill()
          ctx.expect(filled, "filled")
          ctx.expectEqual(touchID.sheetReasons.count, asked + 1, "asked again")
          asked = touchID.sheetReasons.count
        }

        try await ctx.step("Touch ID back (the lid opened): it locks, and Dew Keychain is as on a Touch ID Mac") {
          // The list open under the shared unlock: its next click once Touch ID can answer locks it.
          try await openSettings()
          _ = try await ctx.visibleControl("passwords.row", in: w, "the list, open under the shared unlock", timeout: 5)
          ctx.expectEqual(touchID.sheetReasons.count, asked, "no sheet")
          touchID.available = true
          @MainActor func watch(_ v: NSView) -> ManagerActivityWatch? {
            if let watch = v as? ManagerActivityWatch, !watch.isHiddenOrHasHiddenAncestor { return watch }
            for s in v.subviews { if let found = watch(s) { return found } }
            return nil
          }
          try ctx.unwrap(w.contentView.flatMap(watch), "the list's activity watch").activity()  // what a click in it does
          try await ctx.waitUntil("the list locked", timeout: 5) { !passwords.managerUnlocked && !shown("passwords.row") }
          try await closeSettings()
          let one = try await fill()
          ctx.expect(one, "filled")
          ctx.expectEqual(touchID.sheetReasons.count, asked + 1, "the fill asked")
          ctx.expect(!passwords.managerUnlocked, "the shared unlock ended, and a fill's yes opens nothing")
          let listed = await passwords.unlockManager(reason: "access your saved passwords")
          ctx.expect(listed && passwords.managerUnlocked, "the list's own unlock")
          ctx.expectEqual(passwords.managerUnlock.limit, ManagerUnlock.idleLimit, "the list's 5 minutes")
          ctx.expect(!passwords.managerUnlock.countsMacIdle, "activity in the list, not the Mac's")
          let two = try await fill()
          ctx.expect(two, "filled")
          let copy = await passwords.authenticateFillOrCopy(reason: "copy")
          ctx.expect(copy, "copy allowed")
          ctx.expectEqual(touchID.sheetReasons.count, asked + 4, "the list asked, then the fill and the copy each asked")
          touchID.available = false
          let three = try await fill()
          ctx.expect(three, "filled")
          ctx.expectEqual(touchID.sheetReasons.count, asked + 5, "lid closed again: the shared unlock starts anew")
          asked = touchID.sheetReasons.count
        }

        try await ctx.step("a canceled sheet fills nothing and opens nothing") {
          passwords.managerUnlock.lock()
          touchID.passwordAnswer = false
          let filled = try await fill()
          ctx.expect(!filled, "nothing filled")
          ctx.expect(!passwords.managerUnlock.isUnlocked, "nothing open")
          touchID.passwordAnswer = true
          asked = touchID.sheetReasons.count
        }

        try await ctx.step("Every time: the list keeps its 5 minutes, and each fill asks") {
          app.preferences.passwordsUnlock = .everyTime
          passwords.applyUnlockChoice()
          ctx.expect(!passwords.managerUnlock.isUnlocked, "a new choice locks")
          let listed = await passwords.unlockManager(reason: "access your saved passwords")
          let again = await passwords.unlockManager(reason: "access your saved passwords")
          ctx.expect(listed && again, "the list opened")
          ctx.expectEqual(touchID.sheetReasons.count, asked + 1, "one yes for the list")
          ctx.expectEqual(passwords.managerUnlock.limit, ManagerUnlock.idleLimit, "the list's 5 minutes")
          let one = try await fill()
          let two = try await fill()
          ctx.expect(one && two, "both filled")
          ctx.expectEqual(touchID.sheetReasons.count, asked + 3, "each fill asked, the list open")
        }
      }

      s.test("extensions: manager tile, pin / unpin round trip, the popup hangs from its icon and acts on the page's tab", timeout: 150,
             requires: web) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let extensions = try ctx.unwrap(system.extensions, "ExtensionsSystem wired")
        let model = extensions.model
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let f = try ctx.unwrap(ctx.fixtures, "fixtures")
        let probe = try await ctx.probeExtension()
        try await ctx.waitUntil("probe in the extensions model", timeout: 10) { model.info(probe.id) != nil }
        let workspace = try ctx.unwrap(extensions.currentWorkspaceID, "current workspace")
        let tileID = "extension.tile.\(probe.id)", pinID = "extension.tile.pin.\(probe.id)"
        let pinnedIconID = "extension.pinned.\(workspace.uuidString).\(probe.id)"
        @MainActor func pinnedIconShown() -> Bool { E2EViewFrames.frame(pinnedIconID, in: w) != nil }

        // A leak from an earlier test would show up here (the probe disabled in Chrome) rather than as a content-script timeout.
        try ctx.require(model.isActive(probe.id, in: workspace), "probe active in this workspace at the start",
                        "state \(model.state(probe.id, inProfile: model.profile(of: workspace)))")
        try await ctx.waitUntil("probe enabled in Chrome", timeout: 10) {
          await extensions.controller.refresh()
          return extensions.controller.installed.first { $0.id == probe.id }?.isEnabled == true
        }

        let tabID = await d.e2eCreateTab(url: try ctx.fixture("/extension/page.html"), workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
        try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
        let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "page browser")
        let pageResult = try await ctx.waitForJS(browser, "window.__result && window.__result.csRan && window.__result.csResponse && window.__result", timeout: 15)
        let pageTabID = pageResult["csResponse"]["tabId"].int

        try await ctx.step("manager: the probe's tile in \"On in <profile>\", not pinned") {
          // On in this workspace's profile (the manager's drag & drop), unpinned; the state restore puts it back.
          model.setState(probe.id, inProfile: model.profile(of: workspace), .on)
          await model.syncChromeEnabledState()
          if !app.layout.showLeftPanel { app.layout.showLeftPanel = true }
          if !(app.rightPanel.showing && app.rightPanel.sideViewType == .extensions) { system.env.context.toggleSideView(.extensions) }
          try await ctx.waitUntil("probe tile laid out in the manager", timeout: 5) {
            E2EViewFrames.frame(tileID, in: w) != nil && E2EViewFrames.frame(pinID, in: w) != nil
          }
          let tile = try ctx.unwrap(E2EViewFrames.frame(tileID, in: w), "tile frame")
          let section = try ctx.unwrap(E2EViewFrames.frame("extension.section.on", in: w), "\"On in\" section frame")
          ctx.expect(section.contains(NSPoint(x: tile.midX, y: tile.midY)), "tile is in the \"On in <profile>\" section",
                     "tile \(tile), section \(section)")
          if let off = E2EViewFrames.frame("extension.section.off", in: w) {
            ctx.expect(!off.contains(NSPoint(x: tile.midX, y: tile.midY)), "tile is not in \"Off\"")
          }
          ctx.expect(model.isActive(probe.id, in: workspace), "model: on in this workspace's profile")
          // Observable outcomes are awaited (bounded), never sampled once: renders can lag while the app isn't frontmost.
          try await ctx.waitUntil("not pinned yet: model + no icon in the title pill", timeout: 5) {
            !model.isPinned(probe.id, in: workspace) && !pinnedIconShown()
          }
          try await UISuites().windowAtRest(ctx, "extensions manager settled", in: w)
          ctx.capture(w, "extensions-manager")
        }

        /// A real click on a tagged control, or — when the app isn't in front — the action the control performs. Callers
        /// then wait (bounded) for the same observable outcome on both paths.
        @MainActor func click(_ id: String, _ fallback: () -> Void) async throws {
          let frame = try ctx.unwrap(E2EViewFrames.frame(id, in: w), "\(id) on screen")
          if ctx.canUseRealInput(w) {
            await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.midY), in: w)
          } else {
            fallback()
          }
        }
        /// A control clicked where it is once it stays put: the title pill widens as the right panel slides away, and a
        /// popover moves with the icon it hangs from.
        @MainActor func clickSettled(_ id: String, _ fallback: () -> Void) async throws {
          guard ctx.canUseRealInput(w) else { fallback(); return }
          let settled = try await ctx.waitUntilSteady("\(id) on screen", timeout: 1.5, interval: 0.04, consecutiveReads: 2) {
            E2EViewFrames.frame(id, in: w)
          }
          await E2EInput.hover(to: NSPoint(x: settled.midX, y: settled.midY), in: w)
          try await UISuites().windowAtRest(ctx, "\(id) hover settled", in: w)
          try await click(id, fallback)
        }
        /// The pinned icon in the title pill, clicked as a person does.
        @MainActor func clickPinnedIcon() async throws { try await clickSettled(pinnedIconID) { extensions.togglePopup(probe.id) } }
        @MainActor func clickInPopover(_ id: String, _ fallback: () -> Void) async throws { try await clickSettled(id, fallback) }

        try await ctx.step("pin / unpin / pin with the tile's pin button → the title pill's icon follows") {
          for pinned in [true, false, true] {
            try await click(pinID) { model.setPinned(probe.id, in: workspace, pinned: pinned) }
            try await ctx.waitUntil("\(pinned ? "pinned" : "unpinned") (model + title pill)", timeout: 5) {
              model.isPinned(probe.id, in: workspace) == pinned && pinnedIconShown() == pinned
            }
            if pinned, let icon = E2EViewFrames.frame(pinnedIconID, in: w) {
              // In the main page's title pill, after Copy link (the title's plate ends with it; the pins follow it).
              let pill = E2EViewFrames.frame("topbar.titleBar", in: w), link = E2EViewFrames.frame("topbar.button.link", in: w)
              ctx.expect((pill.map { $0.contains(NSPoint(x: icon.midX, y: icon.midY)) } ?? false) && (link.map { icon.minX >= $0.maxX - 0.5 } ?? true),
                         "pinned icon sits in the title pill after Copy link", "icon \(icon) pill \(String(describing: pill)) link \(String(describing: link))")
              ctx.capture(w, "extensions-manager-pinned")
            }
          }
          try await UISuites().windowAtRest(ctx, "pinned icon settled", in: w)
          ctx.capture(w, "extensions-pinned-icon")
        }

        /// The popover hangs from the icon: its card right under it (the arrow sits above the card's frame), the icon's
        /// center within the card's width. Window coordinates, y up.
        @MainActor func popoverHangsFromIcon() -> Bool {
          guard let card = E2EViewFrames.frame("extension.popover", in: w), let icon = E2EViewFrames.frame(pinnedIconID, in: w) else { return false }
          return card.maxY <= icon.minY && icon.minY - card.maxY < 24 && card.minX <= icon.midX && icon.midX <= card.maxX
        }

        try await ctx.step("click the pinned icon → the popover hangs from it; chrome.tabs.query({active, currentWindow}) = this tab") {
          system.env.context.toggleSideView(.extensions)   // close the manager
          try await ctx.waitUntil("manager closed", timeout: 5) { !app.rightPanel.showing }
          await f.clearReport("ext.popup")
          try await clickPinnedIcon()
          try await ctx.waitUntil("popover open", timeout: 10) { extensions.popup?.placement == .anchored && extensions.popup?.handle != nil }
          try await ctx.waitUntil("popover hangs from the pinned icon", timeout: 5) { popoverHangsFromIcon() }
          let card = E2EViewFrames.frame("extension.popover", in: w)
          ctx.expect((card?.width ?? 0) >= ExtensionsSystem.popupMinWidth, "popover at least the Workspace Settings popover's width",
                     String(describing: card))
          ctx.expect(!app.rightPanel.showing, "the right panel stays closed")
          try await ctx.waitUntil("popup reported", timeout: 20) { await f.report("ext.popup") != .null }
          let r = await f.report("ext.popup")
          ctx.expectEqual(r["cur"].array?.first?["id"].int, pageTabID, "popup's active tab is the page's tab (same id as the content script's sender.tab.id)")
          if pageTabID != browser.id.rawValue { ctx.log("note: extension tab id \(String(describing: pageTabID)) ≠ BrowserID \(browser.id.rawValue) in the Dew window") }
          ctx.expect(r["cur"].array?.first?["url"].string?.contains("/extension/page.html") ?? false, "active tab url", r.brief())
          try await UISuites().windowAtRest(ctx, "extension popover settled", in: w)
          ctx.capture(w, "extensions-popover")
        }

        /// The popup's page on screen in the frame tagged `id`: in this window, not hidden, with a size, its center inside
        /// that frame. A page left in the right panel's departing view shows the popover as an empty gray card.
        @MainActor func pageShown(_ handle: any BrowserHandle, in id: String) -> Bool {
          let view = handle.view
          guard view.window === w, !view.isHiddenOrHasHiddenAncestor, view.bounds.width > 1, view.bounds.height > 1,
                let frame = E2EViewFrames.frame(id, in: w) else { return false }
          let rect = view.convert(view.bounds, to: nil)
          return frame.contains(NSPoint(x: rect.midX, y: rect.midY))
        }
        @MainActor func pageWhere(_ handle: any BrowserHandle) -> String {
          let view = handle.view
          return "window \(view.window === w), hidden \(view.isHiddenOrHasHiddenAncestor), in window \(view.convert(view.bounds, to: nil)), "
            + "popover \(String(describing: E2EViewFrames.frame("extension.popover", in: w))), "
            + "side \(String(describing: E2EViewFrames.frame("extension.side.page", in: w)))"
        }
        /// Waits (bounded) for the page in the frame tagged `id`, saying where it is if it never gets there.
        @MainActor func waitForPage(_ handle: any BrowserHandle, in id: String, _ description: String) async throws {
          do {
            try await ctx.waitUntil(description, timeout: 3) { pageShown(handle, in: id) }
          } catch {
            ctx.log("the popup's page: \(pageWhere(handle))")
            throw error
          }
        }

        /// A picture of the page in `window`'s side card: a Chromium compositor context hosted in its layers
        /// (`CALayerHost`). With the page in the popover, that's its mirror.
        @MainActor func mirrorShown(in window: NSWindow) -> Bool {
          guard let content = window.contentView, let sideHost = RightPanelFrames.sideCardHost(in: content), sideHost.window === window,
                let layer = sideHost.layer, let hostClass = NSClassFromString("CALayerHost") else { return false }
          func hosts(_ layer: CALayer) -> Bool {
            !layer.isHidden && (layer.isKind(of: hostClass) || (layer.sublayers ?? []).contains(where: hosts))
          }
          return hosts(layer)
        }
        @MainActor func showsPopupView(_ state: AppState) -> Bool {
          if case .modal(.extensionPopup) = state.rightPanel.sideViewType { true } else { false }
        }

        try await ctx.step("Send to side docks the same page in the right panel; its button sends it back to its icon, its page showing") {
          let handle = try ctx.unwrap(extensions.popup?.handle, "popup browser")
          _ = try await ctx.js(handle, "(document.getElementById('q').value = 'kept', true)")
          let sideHost = try ctx.unwrap(w.contentView.flatMap { RightPanelFrames.sideCardHost(in: $0) }, "the side card's host")
          // Docked and back again a few times: the page goes with the popup each time and stays there once the right
          // panel's slide is over (never an empty gray card).
          for round in 1...3 {
            try await ctx.waitUntil("Send to side laid out (round \(round))", timeout: 5) {
              E2EViewFrames.frame("extension.popover.sendToSide", in: w) != nil
            }
            try await clickInPopover("extension.popover.sendToSide") { extensions.movePopup(to: .side) }
            try await ctx.waitUntil("popup docked in the right panel (round \(round))", timeout: 5) {
              extensions.sidePopupExtensionID == probe.id && app.rightPanel.showing
            }
            ctx.expect(extensions.popup?.handle === handle, "the same page moved, not reopened (round \(round))")
            try await ctx.waitUntil("side card landed (round \(round))", timeout: 3) { sideHost.landed }
            try await UISuites().windowAtRest(ctx, "docked popup settled (round \(round))", in: w)
            try await waitForPage(handle, in: "extension.side.page", "its page shows in the right panel (round \(round))")
            if round == 1 {
              let docked = try await ctx.js(handle, "document.getElementById('q').value")
              ctx.expectEqual(docked.string, "kept", "what was typed stays")
              ctx.capture(w, "extensions-popup-docked")
            }
            try await ctx.waitUntil("the side view's button laid out (round \(round))", timeout: 5) {
              E2EViewFrames.frame("extension.side.backToIcon", in: w) != nil
            }
            // Round 1, at every run-loop activity while the right panel slides shut: its side view is still the popup's,
            // with a mirror of its page (a picture of the page as it goes, not the manager and Home
            // flipping in); the live page is already in the popover. Round 3: with animations off nothing slides, so
            // nothing is mirrored and the side view goes at once.
            let slide = Slide()
            let observer = round == 1 ? CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.allActivities.rawValue, true, 0) { _, _ in
              MainActor.assumeIsolated {
                guard sideHost.phase == .leaving else { return }
                slide.leaving += 1
                if mirrorShown(in: w) && showsPopupView(app) { slide.mirrored += 1 }
              }
            } : nil
            if let observer { CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes) }
            do {
              let animationsWere = AnimationPolicy.app
              if round == 3 { AnimationPolicy.app = .disabled }
              defer { AnimationPolicy.app = animationsWere }
              try await click("extension.side.backToIcon") { extensions.movePopup(to: .anchored) }
              if round == 3 {
                // Within the click's run-loop turn: the AppKit app's views follow it later in that turn (StateObservation);
                // when the harness clicks by calling the action, the check runs before that turn ends.
                try await ctx.waitUntil("animations off: nothing slides or is mirrored, the side view goes at once", timeout: 0.1) {
                  sideHost.phase != .leaving && !mirrorShown(in: w) && app.rightPanel.sideViewType == .home
                }
              }
            }
            try await ctx.waitUntil("the side view's gone back from the popup's, no mirror left (round \(round))", timeout: 3) {
              !mirrorShown(in: w) && app.rightPanel.sideViewType == .home
            }
            if let observer {
              CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
              ctx.expect(slide.leaving > 0, "the right panel slid shut", "\(slide.leaving) activities")
              ctx.expect(slide.mirrored == slide.leaving, "the popup's side view with its page mirrored all the way out",
                         "\(slide.mirrored) of \(slide.leaving) activities")
            }
            try await ctx.waitUntil("back under its icon, the panel closed (round \(round))", timeout: 5) {
              popoverHangsFromIcon() && !app.rightPanel.showing
            }
            ctx.expect(extensions.popup?.handle === handle, "still the same page (round \(round))")
            try await waitForPage(handle, in: "extension.popover", "its page shows in the popover again (round \(round))")
            try await UISuites().windowAtRest(ctx, "popover back to icon settled (round \(round))", in: w)
            ctx.capture(w, "extensions-popover-back-to-icon-\(round)")
          }
          let back = try await ctx.js(handle, "document.getElementById('q').value")
          ctx.expectEqual(back.string, "kept", "what was typed still stays")
          try await clickPinnedIcon()
          try await ctx.waitUntil("a second click on the icon closes the popover", timeout: 5) { extensions.popup == nil }
        }

        try await ctx.step("a popup window the popup opens (windows.create, Checker Plus's compose) shows as a card, and the popover closes as in Chrome") {
          try await clickPinnedIcon()
          try await ctx.waitUntil("popover open", timeout: 10) { extensions.popup?.placement == .anchored && extensions.popup?.handle != nil }
          let handle = try ctx.unwrap(extensions.popup?.handle, "popup browser")
          let url = try ctx.fixture("/nav/a.html")
          _ = try await ctx.js(handle, "(chrome.windows.create({url: \(ctx.jsString(url.absoluteString)), type: 'popup', width: 420, height: 360}), 1)",
                               userGesture: true)
          @MainActor func card() -> (any BrowserHandle)? {
            for m in app.cards.presentersWithMiniWindows.flatMap(\.all) {
              if case .popup(let b, _) = m, app.runtime.isExtensionWindow(b) { return b }
            }
            return nil
          }
          try await ctx.waitUntil("its window is a card over the page", timeout: 10) { card() != nil }
          try await ctx.waitUntil("the popover closed, not left over the card", timeout: 5) { extensions.popup == nil }
          try await UISuites().windowAtRest(ctx, "extension popup card settled", in: w)
          ctx.capture(w, "extensions-popup-window-card")
          if let opened = card() {
            app.runtime.closePopup(opened)
            for presenter in app.cards.presentersWithMiniWindows { presenter.dismissPopup(opened) }
          }
        }

        try await ctx.step("in a second window: docked there and back to its icon, that window's side view goes back once its own panel has slid shut") {
          let windows = try ctx.unwrap(app.services.windows, "windows")
          let statesBefore = model.profileStates
          model.setOn(probe.id, true, inProfiles: model.profileIDs)   // on in the second window's workspace's profile too
          let second = try ctx.unwrap(windows.openNewWindow(presentsSearch: false), "a second browser window")
          @MainActor func putBack() async {
            if extensions.popup != nil { extensions.closePopup() }
            if second.window?.isVisible == true { second.window?.close() }
            windows.activate(app)
            model.replaceSettings(model.settings, states: statesBefore)
            await model.syncChromeEnabledState()
          }
          ctx.onCleanup { await putBack() }
          try await ctx.waitUntil("the second window is the active one", timeout: 5) { windows.active === second && second.window?.isVisible == true }
          let w2 = try ctx.unwrap(second.window, "the second window")
          let workspace2 = try ctx.unwrap(second.currentWorkspace?.id, "the second window's workspace")
          await model.syncChromeEnabledState()
          let page2 = await d.e2eCreateTab(url: try ctx.fixture("/extension/page.html"), workspaceID: workspace2.uuidString, parentID: nil, select: true)
          try await ctx.waitUntil("a page shows in the second window", timeout: 10) {
            second.focusedTab?.id.uuidString == page2 && second.focusedTab.flatMap { app.runtime.browser(for: $0) }?.view.window === w2
          }
          try await ctx.waitUntil("probe enabled for it", timeout: 10) {
            await extensions.controller.refresh()
            return extensions.controller.installed.first { $0.id == probe.id }?.isEnabled == true
          }
          extensions.togglePopup(probe.id, placement: .side)
          try await ctx.waitUntil("docked in the second window's right panel", timeout: 10) {
            extensions.sidePopupExtensionID == probe.id && second.rightPanel.showing && showsPopupView(second)
          }
          let sideHost2 = try ctx.unwrap(w2.contentView.flatMap { RightPanelFrames.sideCardHost(in: $0) }, "its side card's host")
          try await ctx.waitUntil("second window side card landed", timeout: 3) { sideHost2.landed }
          try await UISuites().windowAtRest(ctx, "second window side card settled", in: w2)
          let firstSideView = app.rightPanel.sideViewType
          extensions.movePopup(to: .anchored)
          try await ctx.waitUntil("its panel slid shut", timeout: 3) { sideHost2.phase == .hidden }
          // At its slide's end, not the 1 s fallback: the end-of-slide is the second window's own.
          try await ctx.waitUntil("the second window's side view back to Home with its slide, no mirror left", timeout: 0.2) {
            second.rightPanel.sideViewType == .home && !mirrorShown(in: w2)
          }
          ctx.expectEqual(app.rightPanel.sideViewType, firstSideView, "the first window's side view untouched")
          // Back to the first window as it was, for the steps after.
          await putBack()
          try await ctx.waitUntil("the first window active again, the probe as it was", timeout: 5) {
            windows.active === app && extensions.currentWorkspaceID == workspace && model.profileStates == statesBefore
          }
        }

        try await ctx.step("not pinned: opened (as P or the launcher do), it hangs from the puzzle and no icon of its own shows") {
          model.setPinned(probe.id, in: workspace, pinned: false)
          try await ctx.waitUntil("unpinned: no icon in the title pill", timeout: 5) { !pinnedIconShown() }
          extensions.togglePopup(probe.id)
          // Opening it shifts nothing in the bar: an unpinned popup anchors to the trailing puzzle.
          try await ctx.waitUntil("the popover opens, hanging from the puzzle, with no icon of its own", timeout: 10) {
            guard extensions.popup?.handle != nil, !pinnedIconShown(), let card = E2EViewFrames.frame("extension.popover", in: w),
                  let puzzle = E2EViewFrames.frame("extension.overflow.\(workspace.uuidString)", in: w) else { return false }
            return card.maxY <= puzzle.minY && puzzle.minY - card.maxY < 24 && card.minX <= puzzle.midX && puzzle.midX <= card.maxX
          }
          ctx.expect(!model.isPinned(probe.id, in: workspace), "opening it didn't pin it")
          try await UISuites().windowAtRest(ctx, "unpinned popover settled", in: w)
          ctx.capture(w, "extensions-popover-unpinned")
          if ctx.canUseRealInput(w) { await E2EInput.press(.escape, in: w) } else { extensions.closePopup(refocusPage: true) }
          try await ctx.waitUntil("Esc closes the popover, still no icon", timeout: 5) { extensions.popup == nil && !pinnedIconShown() }
          ctx.expect(!model.isPinned(probe.id, in: workspace), "still not pinned")
        }
      }

      Self.addExtensionActionTests(s, requires: web)

      s.test("import: fixture Chrome profile → history, Favorites workspace, shelves, its extension added", timeout: 90,
             requires: [.shellDriver, .commandDriver]) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let importer = try ctx.unwrap(system.importer, "ImportSystem wired")
        let home = try FixtureChromeHome.make()
        let originalLocator = importer.locator
        importer.locator = BrowserImportLocator(homeDirectory: home)
        let store = E2EScriptedWebStore()
        importer.webStore = store
        ctx.onCleanup {
          importer.locator = originalLocator
          importer.webStore = nil
          system.extensions?.model.cancelExpectedInstall(FixtureChromeHome.extensionID)
          try? FileManager.default.removeItem(at: home)
        }
        let historyBefore = system.env.context.historyEntries().count
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let emptyHome = ctx.givingBackEmptyHome(app: app)
        // On its own, the test starts with nothing but that Home: it must give way, to a workspace the import brought.
        let onlyHome = emptyHome.map { app.library.regularVisibleWorkspaces == [$0] } ?? false
        let startedOnHome = emptyHome != nil && app.library.currentWorkspace === emptyHome

        try await ctx.step("Import from Chrome") {
          importer.presentImport(browser: .chrome)
          try await ctx.waitUntil("import modal", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "syncBrowserView" }
          let flow = try ctx.unwrap(importer.currentFlow, "import flow")
          try await ctx.waitUntil("profile counted", timeout: 10) { !flow.scanning && flow.scan != nil }
          try await UISuites().windowAtRest(ctx, "import confirm settled", in: w)
          ctx.capture(w, "import-confirm")
          ctx.expectEqual(flow.profiles.map(\.name), ["Personal"], "profile name from Local State")
          ctx.expectEqual(flow.kind(of: .history)?.count, 2, "pages of history counted before importing")
          ctx.expectEqual(flow.kind(of: .bookmarks)?.count, 3, "bookmarks counted")
          flow.selectedTypes = [.history, .bookmarks, .session, .extensions]   // no cookies / passwords: they'd ask for the Keychain
          ctx.expect(flow.upcomingPrompts.isEmpty, "no prompt ahead without cookies / passwords", "\(flow.upcomingPrompts)")
          importer.startImport(flow)
          try await ctx.waitUntil("all moved in", timeout: 20) { flow.stage == .finished }
          let summary = try ctx.unwrap(flow.summary, "summary")
          ctx.expectEqual(summary.historyItems, 2, "history items")
          ctx.expectEqual(summary.bookmarks, 3, "bookmarks")
          ctx.expectEqual(flow.extensions.map(\.name), ["Fixture Helper"], "its Web Store extension")
          ctx.expect(flow.extensions.first?.manifest?.contains("Fixture Helper") == true, "with its manifest for the store's call")
          ctx.expect(flow.promptLog.isEmpty, "no macOS prompt", "\(flow.promptLog)")
          let installer = try ctx.unwrap(flow.installer, "installing by itself")
          try await ctx.waitUntil("added, with nothing opened or asked", timeout: 10) { installer.isFinished }
          ctx.expectEqual(installer.items.map(\.state), [.added], "added")
          ctx.expectEqual(store.installed, [FixtureChromeHome.extensionID], "one store install")
          ctx.expect(!system.env.context.tabs.contains { $0.url?.host == "chromewebstore.google.com" }, "no store page opened")
          try await UISuites().windowAtRest(ctx, "import extensions added settled", in: w)
          ctx.capture(w, "import-extensions-added")
          importer.finishImport(flow)
        }

        try await ctx.step("library updated") {
          try await ctx.waitUntil("Bookmarks bar + window workspaces", timeout: 5) {
            let titles = d.e2eWorkspaces().map(\.title)
            return titles.contains("Bookmarks bar") && titles.contains("Chrome window 1")
          }
          let favorites = try ctx.unwrap(d.e2eWorkspaces().first { $0.title == "Bookmarks bar" }, "Bookmarks bar workspace")
          ctx.expectEqual(favorites.tabs.compactMap { $0.url?.host }, ["mail.example.com", "tracker.example.com"], "bookmarks bar pages")
          try await ctx.waitUntil("history index reloaded", timeout: 5) { system.env.context.historyEntries().count >= historyBefore + 2 }
          let homeGone = emptyHome.map { !app.library.workspaces.contains($0) } ?? false
          if onlyHome { ctx.expect(homeGone, "the empty Home gave way to the imported workspaces") }
          if startedOnHome, homeGone {
            let current = d.e2eWorkspaces().first { $0.id == d.e2eCurrentWorkspaceID() }?.title
            ctx.expect(current == "Bookmarks bar" || current == "Chrome window 1", "on a workspace the import brought", current ?? "none")
          }
          await d.e2eSelectWorkspace(id: favorites.id)
          try await UISuites().windowAtRest(ctx, "imported workspace settled", in: w)
          ctx.capture(w, "import-favorites-workspace")
        }

        // The browser's site icons came with the pages (`ImportedPageIcons`): by page (Mail, the open tab), else by site
        // (Tracker), shown from Dew's icon store before any visit. Captured in light and dark first, so a build without
        // them gives the "before" pictures.
        try await ctx.step("imported pages show their site icons") {
          let favorites = try ctx.unwrap(app.library.workspacesArray.first { $0.title == "Bookmarks bar" }, "Bookmarks bar workspace")
          let window = try ctx.unwrap(app.library.workspacesArray.first { $0.title == "Chrome window 1" }, "window workspace")
          let pages = favorites.tabs + window.tabs
          @MainActor func shown(_ tab: BrowserTab) -> NSImage? {
            FaviconLoader.shared.rowImage(engineImage: nil, faviconURL: tab.faviconURL, pageURL: tab.url, isPrivate: false)
          }
          let before = NSApp.appearance
          for dark in [false, true] {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            try await UISuites().waitAppearance(ctx, in: w, dark: dark)
            try await UISuites().windowAtRest(ctx, "import icons \(dark ? "dark" : "light") settled", in: w)
            ctx.capture(w, "import-icons-\(dark ? "dark" : "light")")
          }
          NSApp.appearance = before
          // A page that has loaded since (the workspace the import opened on) has its own icon from the visit: only the
          // pages not visited yet are the import's to judge, and there are always some.
          var judged = 0
          for (page, icon) in FixtureChromeHome.pageIcons {
            let tab = try ctx.unwrap(pages.first { $0.url?.absoluteString == page }, "imported page \(page)")
            ctx.expect(FaviconLoader.shared.diskCache?.load(URL(string: icon)!) != nil, "\(page): its icon is in Dew's store")
            guard tab.liveState.loadState == .notLoaded else { continue }
            judged += 1
            ctx.expectEqual(tab.faviconURL?.absoluteString, icon, "\(page): the browser's icon")
            try await ctx.waitUntil("\(page): its row shows it", timeout: 5) { shown(tab) != nil }
          }
          ctx.expect(judged >= 2, "pages not visited yet judged", "\(judged)")
          ctx.expect(pages.first { $0.url?.host == "open-tab-2.example.com" }?.faviconURL == nil, "no icon in the browser: none set")
        }

        // Bookmarks onto Shelves: the bar's loose pages a "Bar" shelf, its folder a shelf,
        // the other bookmarks an "Other" shelf; no tags.
        try await ctx.step("bookmarks on Shelves") {
          let titles = app.library.shelves.map(\.title)
          for name in ["Bar", "Work", "Other"] { ctx.expect(titles.contains(name), "a \(name) shelf", "\(titles)") }
          ctx.expect(app.library.isShelved(URL(string: "https://tracker.example.com/")!), "the Work folder's page on its shelf")
          system.env.run(.showShelves)
          try await ctx.waitUntil("Shelves", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "shelves" }
          try await UISuites().windowAtRest(ctx, "Shelves settled", in: w)
          ctx.capture(w, "import-shelves")
          system.env.modals.dismiss()
        }
      }

      // SigmaOS's extensions, from its container's `Documents/Extensions` (`SigmaOSImportScanner.extensions`): the one the
      // store has adds itself with the copy's manifest, nothing opened or asked; one the store doesn't have drops out; one
      // here already (the probe, off here) takes SigmaOS's places on the workspace the import made, on and pinned there
      // only (`ExtensionsModel.takeSigmaOSPlaces`; places of one that comes in later: its unit tests).
      s.test("import: fixture SigmaOS store → its extension added by itself, one here already on and pinned where SigmaOS had it",
             timeout: 90, requires: web) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let importer = try ctx.unwrap(system.importer, "ImportSystem wired")
        let extensions = try ctx.unwrap(system.extensions, "ExtensionsSystem wired")
        let model = extensions.model
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        // An empty Home gives way to the workspace the import brings: put back at the end.
        _ = ctx.givingBackEmptyHome(app: app)
        let probe = try await ctx.probeExtension()
        try await ctx.waitUntil("probe in the extensions model", timeout: 10) { model.info(probe.id) != nil }
        let helper = FixtureChromeHome.extensionID, gone = String(repeating: "d", count: 32)
        // SigmaOS's container in a fixture home: its store (read as below: the reader has its own tests) and its extensions.
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("SigmaOSExtensions-\(UUID().uuidString)", isDirectory: true)
        let data = home.appendingPathComponent("Library/Containers/\(SigmaOSStoreLocator.releaseBundleID)/Data")
        let storeFolder = data.appendingPathComponent("Library/Application Support/SigmaOS")
        try FileManager.default.createDirectory(at: storeFolder, withIntermediateDirectories: true)
        try Data().write(to: storeFolder.appendingPathComponent("Model.sqlite"))
        for (id, name) in [(helper, "Fixture Helper"), (probe.id, "Dew E2E Probe"), (gone, "Gone From The Store")] {
          let folder = data.appendingPathComponent("Documents/Extensions/\(id)", isDirectory: true)
          try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
          try JSONSerialization.data(withJSONObject: ["name": name, "version": "1.0", "manifest_version": 3])
            .write(to: folder.appendingPathComponent("manifest.json"))
        }
        let work = UUID()
        let snapshot = SigmaOSSnapshot(sourceStoreUUID: "E2E-SIGMAOS-EXTENSIONS", currentWorkspaceID: work, workspaces: [
          // Cookies of its own: a profile of its own here, so where the probe lands is that profile (extensions are per
          // profile), and the current workspace's stays as it was.
          SigmaOSWorkspace(id: work, title: "Dew E2E SigmaOS Work", icon: "💼", separateCookies: true, pinnedExtensionIDs: [probe.id],
                           activeExtensionIDs: [probe.id, helper, gone], tabs: [SigmaOSTab(id: UUID(), url: "https://example.com/", title: "Page")]),
        ])
        let saved = (importer.locator, importer.readSigmaOS, importer.offersSigmaOS)
        let folderRead = importer.defaults.object(forKey: SigmaOSFolderAccess.readKey)
        let store = E2EScriptedWebStore([gone: .notOnStore])
        ctx.onCleanup {
          (importer.locator, importer.readSigmaOS, importer.offersSigmaOS) = saved
          importer.webStore = nil
          importer.defaults.set(folderRead, forKey: SigmaOSFolderAccess.readKey)
          model.cancelExpectedInstall(helper)
          if E2EDrivers.commands?.e2ePresentedModalID == "syncBrowserView", let flow = importer.currentFlow { importer.finishImport(flow) }
          try? FileManager.default.removeItem(at: home)
        }
        importer.locator = BrowserImportLocator(homeDirectory: home)
        importer.offersSigmaOS = true
        importer.webStore = store
        SigmaOSFolderAccess.noteRead(in: importer.defaults)
        importer.readSigmaOS = { locator in
          let data = locator.dataDirectory(for: .sigmaOS)
          var scan = BrowserImportScan(browser: .sigmaOS, profiles: [])
          var counts = SigmaOSImportCounts(snapshot)
          let found = SigmaOSImportScanner.extensions(containerDataDirectory: data, snapshot: snapshot)
          counts.extensions = found.count
          scan.sigmaOS = counts
          scan.counts = counts.kinds
          return SigmaOSImportScanner.Result(scan: scan, snapshot: snapshot, dataDirectory: data, extensions: found)
        }
        // Off here, so where it lands is SigmaOS's doing.
        model.setOnEverywhere(probe.id, false)
        let elsewhere = try ctx.unwrap(extensions.currentWorkspaceID, "the current workspace")

        try await ctx.step("Import from SigmaOS: Workspaces and Extensions") {
          importer.presentImport(browser: .sigmaOS)
          try await ctx.waitUntil("SigmaOS's page, counted", timeout: 10) {
            importer.currentFlow.map { $0.browser == .sigmaOS && $0.stage == .confirm && !$0.scanning && $0.kind(of: .extensions)?.count != nil } ?? false
          }
          let flow = try ctx.unwrap(importer.currentFlow, "import flow")
          ctx.expectEqual(flow.kind(of: .extensions)?.count, 3, "its three extension folders counted")
          ctx.expectEqual(flow.kind(of: .extensions)?.subtitle, "Added from the Chrome Web Store, on and pinned where they were.", "its line")
          try await UISuites().windowAtRest(ctx, "SigmaOS extensions confirm settled", in: w)
          ctx.capture(w, "import-sigmaos-extensions-confirm")
          flow.selectedTypes = [.session, .extensions]   // no logins / passwords: they'd ask
          ctx.expect(flow.upcomingPrompts.isEmpty, "nothing asked ahead", "\(flow.upcomingPrompts)")
          importer.startImport(flow)
          try await ctx.waitUntil("all moved in", timeout: 20) { flow.stage == .finished }
          ctx.expectEqual(flow.extensions.map(\.name), ["Fixture Helper", "Gone From The Store"], "the ones not here install by themselves")
          let installer = try ctx.unwrap(flow.installer, "installing by itself")
          try await ctx.waitUntil("done, with nothing opened or asked", timeout: 10) { installer.isFinished }
          ctx.expectEqual(installer.shown.map(\.state), [.added], "added; the one the store doesn't have drops out")
          ctx.expectEqual(store.installed, [helper], "one store install")
          ctx.expect(store.installedWith[helper]?.contains("Fixture Helper") == true, "with the copy's manifest")
          ctx.expect(flow.promptLog.isEmpty, "no macOS prompt", "\(flow.promptLog)")
          ctx.expect(!system.env.context.tabs.contains { $0.url?.host == "chromewebstore.google.com" }, "no store page opened")
          try await UISuites().windowAtRest(ctx, "SigmaOS extensions added settled", in: w)
          ctx.capture(w, "import-sigmaos-extensions-added")
          importer.finishImport(flow)
        }

        try await ctx.step("the probe: on and pinned in the profile of the workspace SigmaOS's became, nowhere else") {
          ctx.expect(d.e2eWorkspaces().contains { $0.id == work.uuidString }, "the workspace came over under its SigmaOS id")
          ctx.expect(model.isActive(probe.id, in: work), "on there")
          ctx.expect(model.isPinned(probe.id, in: work), "pinned there")
          ctx.expect(!model.isActive(probe.id, in: elsewhere), "still off where it was off")
          await d.e2eSelectWorkspace(id: work.uuidString)
          let pinnedIconID = "extension.pinned.\(work.uuidString).\(probe.id)"
          _ = try await ctx.visibleControl(pinnedIconID, in: w, "its pinned icon in the title pill", timeout: 5)
          try await UISuites().windowAtRest(ctx, "SigmaOS pinned icon settled", in: w)
          ctx.capture(w, "import-sigmaos-extension-pinned")
        }
      }

      // The other browser's extensions from folders (its "Load unpacked"): the import lists one row for them, which opens
      // `dew://unpacked-extensions`; Add loads the same folder (same id, on in every profile: each row's picker says
      // "All profiles", its menu picks one or several for that row, never none; once added, it says where it's on now and
      // changes it as Settings › Profiles does), a folder gone since says why, Remove takes it out; the Extensions
      // manager has a row back to the page.
      s.test("import: extensions from folders wait on their own page; Add loads the same folder, Remove takes it out", timeout: 150,
             requires: [.shellDriver, .commandDriver, .realEngine]) { ctx in
        let (_, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let importer = try ctx.unwrap(system.importer, "ImportSystem wired")
        let extensions = try ctx.unwrap(system.extensions, "ExtensionsSystem wired")
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let model = extensions.model
        let home = try FixtureChromeHome.make()
        let profile = home.appendingPathComponent("Library/Application Support/Google/Chrome/Default")
        let tool = try FixtureChromeHome.addUnpacked(home: home, profile: profile, name: "Fixture Dev Tool", icon: .systemIndigo)
        let gone = try FixtureChromeHome.addUnpacked(home: home, profile: profile, name: "Fixture Moved Tool", icon: .systemOrange)
        let originalLocator = importer.locator
        importer.locator = BrowserImportLocator(homeDirectory: home)
        let store = E2EScriptedWebStore()
        importer.webStore = store
        let recordBefore = extensions.unpackedRecord
        // A second profile: the page says where Add lands them.
        let work = app.actions.createProfile(name: "E2E Folders Work \(Int.random(in: 1000...9999))")
        ctx.onCleanup {
          if app.library.profile(withID: work.id) != nil { app.actions.deleteProfile(work.id) }
          importer.locator = originalLocator
          importer.webStore = nil
          model.cancelExpectedInstall(FixtureChromeHome.extensionID)
          model.cancelExpectedInstall(tool.id)
          if model.info(tool.id) != nil { try? await model.uninstall(tool.id) }
          if E2EDrivers.commands?.e2ePresentedModalID == "syncBrowserView", let flow = importer.currentFlow { importer.finishImport(flow) }
          if app.rightPanel.showing, app.rightPanel.sideViewType == .extensions { system.env.context.toggleSideView(.extensions) }
          for tab in system.env.context.tabs where DewPage.page(tab.url) == .unpackedExtensions {
            system.env.context.closeTab(tab.id, source: .app, stackUndo: false, userInitiated: false, canUndo: false)
          }
          extensions.unpackedRecord = recordBefore
          extensions.unpackedStore.save(recordBefore)
          extensions.unpackedOffer = nil
          try? FileManager.default.removeItem(at: home)
        }
        try await ctx.waitUntil("Dew has the engine's list", timeout: 15) { extensions.controller.isInstalledListCurrent }
        ctx.expect(model.info(tool.id) == nil, "the folder's extension isn't in Dew before")

        try await ctx.step("Import from Chrome: the store's adds itself, the folders' get one row") {
          importer.presentImport(browser: .chrome)
          try await ctx.waitUntil("import modal", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "syncBrowserView" }
          let flow = try ctx.unwrap(importer.currentFlow, "import flow")
          try await ctx.waitUntil("profile counted", timeout: 10) { !flow.scanning && flow.scan != nil }
          ctx.expectEqual(flow.kind(of: .extensions)?.count, 1, "the store's counted (folders aren't opened for the list)")
          flow.selectedTypes = [.extensions]
          importer.startImport(flow)
          try await ctx.waitUntil("all moved in", timeout: 20) { flow.stage == .finished }
          ctx.expectEqual(flow.extensions.map(\.name), ["Fixture Helper"], "the store's install by themselves")
          ctx.expectEqual(flow.folderCount, 2, "two from folders, for their page")
          ctx.expectEqual(Set(extensions.unpackedRecord.entries.map(\.id)), [tool.id, gone.id], "recorded under the ids Chrome gave their folders")
          ctx.expect(extensions.unpackedRecord.entries.allSatisfy { $0.icon != nil }, "their icons copied")
          let installer = try ctx.unwrap(flow.installer, "the store's installing")
          try await ctx.waitUntil("the store's added", timeout: 10) { installer.isFinished }
          _ = try await ctx.visibleControl("import.extensions.folders", in: w, "2 extensions from folders · Review")
          try await UISuites().windowAtRest(ctx, "import review row settled", in: w)
          ctx.expect(model.info(tool.id) == nil, "nothing loaded from a folder")
          ctx.capture(w, "import-extensions-review-row")
          let row = try await ctx.visibleControl("import.extensions.folders", in: w, "the Review row")
          await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: w)
          try await ctx.waitUntil("the page in front", timeout: 5) { app.currentWorkspace?.primaryTab?.dewPage == .unpackedExtensions }
          ctx.expect(E2EDrivers.commands?.e2ePresentedModalID != "syncBrowserView", "the import closed")
        }
        let offer = extensions.unpackedOfferForPage()

        try await ctx.step("the page: both listed with what they reach, nothing added; one opened shows Chrome's lines") {
          _ = try await ctx.visibleControl("unpacked.row.\(gone.id)", in: w, "both rows", timeout: 5)
          ctx.expectEqual(offer.items.map(\.ext.name), ["Fixture Dev Tool", "Fixture Moved Tool"], "by name")
          ctx.expect(offer.items.allSatisfy { $0.state == .offered }, "not added")
          ctx.expectEqual(ExtensionPermissionMessages.summary(offer.items[0].lines), "All example.com sites", "its one line")
          ctx.expect(app.currentWorkspace?.primaryTab?.liveState.hasBrowser == false, "never loaded in the engine")
          try await UISuites().windowAtRest(ctx, "unpacked extensions page settled", in: w)
          ctx.capture(w, "unpacked-page")
          let expand = try await ctx.visibleControl("unpacked.expand.\(tool.id)", in: w, "Fixture Dev Tool's details")
          await E2EInput.click(at: NSPoint(x: expand.midX, y: expand.midY), in: w)
          _ = try await ctx.visibleControl("unpacked.details.\(tool.id)", in: w, "Chrome's lines and its folder")
          try await UISuites().windowAtRest(ctx, "unpacked extensions expanded settled", in: w)
          ctx.capture(w, "unpacked-page-expanded")
          await E2EInput.click(at: NSPoint(x: expand.midX, y: expand.midY), in: w)
        }

        // An anchor's view is the probe placed inside the control it tags.
        @MainActor func picker(_ id: String) -> WorkspaceSettings.ProfileButton? {
          E2EViewFrames.tagged("unpacked.profiles.\(id)", in: w)?.view.superview as? WorkspaceSettings.ProfileButton
        }
        @MainActor func says(_ id: String) -> String? { picker(id).flatMap { $0.isHidden ? nil : $0.accessibilityLabel() } }
        @MainActor func menu(_ id: String) async throws -> [DewMenuEntry] {
          let frame = try await ctx.visibleControl("unpacked.profiles.\(id)", in: w, "its profiles")
          return try ctx.unwrap(DewBackgroundMenus.items(at: NSPoint(x: frame.midX, y: frame.midY), in: w), "its menu")
        }

        try await ctx.step("each row's picker: All profiles; its menu picks one or several for that row only, never none") {
          ctx.expect(offer.items.allSatisfy { $0.ext.profiles.isEmpty }, "they land in every profile")
          ctx.expect(says(tool.id) == "All profiles" && says(gone.id) == "All profiles", "both rows say All profiles",
                     "\(says(tool.id) ?? "none"), \(says(gone.id) ?? "none")")
          let profiles = app.library.profiles
          ctx.expectEqual(try await menu(tool.id).map(\.title), ["All profiles"] + profiles.map(\.name), "All profiles, then each")
          ctx.expect(try await menu(tool.id).allSatisfy(\.checked), "every one ticked")
          // Each but Personal unticked on the first row: Personal alone is left there, and it can't be unticked. The row
          // reads the page again after each pick, as the menu closes.
          var left = Set(profiles.map(\.id))
          for other in profiles where !other.isPersonal {
            try ctx.unwrap(try await menu(tool.id).first { $0.title == other.name }, other.name).pick()
            left.remove(other.id)
            let expected = [false] + profiles.map { left.contains($0.id) }
            try await ctx.waitUntil("\(other.name) unticked", timeout: 5) { (try? await menu(tool.id).map(\.checked)) == expected }
          }
          let personal = app.library.personalProfile.name
          try await ctx.waitUntil("the first row says \(personal)", timeout: 5) { says(tool.id) == personal }
          ctx.expect(offer.items.first { $0.id == tool.id }?.ext.profiles == [BrowserProfile.personalID], "Personal only")
          // A pick on one row leaves the other alone.
          ctx.expect(offer.items.first { $0.id == gone.id }?.ext.profiles.isEmpty == true && says(gone.id) == "All profiles",
                     "the other row still lands in every profile")
          ctx.expect(try await menu(tool.id).first { $0.title == personal }?.enabled == false, "the last one ticked can't be unticked")
          try ctx.unwrap(try await menu(tool.id).first { $0.title == "All profiles" }, "All profiles").pick()
          ctx.expect(offer.items.allSatisfy { $0.ext.profiles.isEmpty }, "All profiles again")
          try await ctx.waitUntil("All profiles again on the first row", timeout: 5) { says(tool.id) == "All profiles" }
          // Only Work, then Work deleted: Personal is left alone, the row has no picker, and Add (next) lands it
          // everywhere.
          extensions.setUnpackedProfiles([work.id], for: [tool.id])
          try await ctx.waitUntil("the first row says \(work.name)", timeout: 5) { says(tool.id) == work.name }
          app.actions.deleteProfile(work.id)
          try await ctx.waitUntil("one profile: no picker", timeout: 5) { says(tool.id) == nil && says(gone.id) == nil }
          ctx.expect(offer.items.first { $0.id == tool.id }?.ext.landing(among: model.profileIDs).profiles.isEmpty == true,
                     "\(work.name) deleted: all profiles")
        }

        try await ctx.step("Add loads the folder: same id, on in every profile, quietly") {
          let add = try await ctx.visibleControl("unpacked.add.\(tool.id)", in: w, "Fixture Dev Tool's Add")
          await E2EInput.click(at: NSPoint(x: add.midX, y: add.midY), in: w)
          try await ctx.waitUntil("added", timeout: 30) { offer.items.first?.state == .added }
          ctx.expect(model.info(tool.id) != nil, "in Dew under its id")
          ctx.expect(model.isActive(tool.id, in: app.currentWorkspace?.id), "on here")
          // The only source profile's, then picked for a profile deleted since: on in every profile.
          ctx.expectEqual(Set(model.onProfiles(tool.id)), Set(model.profileIDs), "on in every profile")
          ctx.expect(model.newlyInstalledID != tool.id, "no \"New extension!\" for it")
          ctx.expect(extensions.unpackedRecord.entries.first { $0.id == tool.id }?.addedByDew == true, "remembered as Dew's to remove")
          try await UISuites().windowAtRest(ctx, "unpacked extension added settled", in: w)
          ctx.capture(w, "unpacked-page-added")
        }

        try await ctx.step("an added row says where it's on now, and its picker turns it on or off as Settings › Profiles does") {
          // A new profile starts with Personal's extensions: on there too.
          let side = app.actions.createProfile(name: "E2E Folders Side \(Int.random(in: 1000...9999))")
          ctx.onCleanup { if app.library.profile(withID: side.id) != nil { app.actions.deleteProfile(side.id) } }
          try await ctx.waitUntil("the added row says All profiles", timeout: 5) { says(tool.id) == "All profiles" }
          // Turned off in the new profile elsewhere (the panel, Settings): the row follows.
          model.setOn(tool.id, false, inProfiles: [side.id])
          let personal = app.library.personalProfile.name
          try await ctx.waitUntil("the added row says \(personal)", timeout: 5) { says(tool.id) == personal }
          // Its menu is Settings › Profiles': the new profile picked, on there again.
          try ctx.unwrap(try await menu(tool.id).first { $0.title == side.name }, side.name).pick()
          try await ctx.waitUntil("on in \(side.name) again, All profiles", timeout: 5) {
            model.isOn(tool.id, inProfile: side.id) && says(tool.id) == "All profiles"
          }
          // The row not added yet still says where Add would land it.
          ctx.expect(says(gone.id) == "All profiles", "the other row: All profiles")
          try await UISuites().windowAtRest(ctx, "unpacked extension added, two profiles settled", in: w)
          ctx.capture(w, "unpacked-page-added-profiles")
          app.actions.deleteProfile(side.id)
        }

        try await ctx.step("a folder gone since the import: its row says so, nothing added") {
          try FileManager.default.removeItem(at: gone.folder)
          let add = try await ctx.visibleControl("unpacked.add.\(gone.id)", in: w, "Fixture Moved Tool's Add")
          await E2EInput.click(at: NSPoint(x: add.midX, y: add.midY), in: w)
          try await ctx.waitUntil("its reason", timeout: 10) { offer.items.last?.state == .failed("Its folder isn't there any more") }
          ctx.expect(model.info(gone.id) == nil, "not in Dew")
          _ = try await ctx.visibleControl("unpacked.failed.\(gone.id)", in: w, "the reason in its row")
          try await UISuites().windowAtRest(ctx, "unpacked extension failed settled", in: w)
          ctx.capture(w, "unpacked-page-failed")
        }

        try await ctx.step("the Extensions manager: a row back to the page, with how many to add") {
          if !(app.rightPanel.showing && app.rightPanel.sideViewType == .extensions) { system.env.context.toggleSideView(.extensions) }
          _ = try await ctx.visibleControl("extensions.unpacked", in: w, "From folders on your Mac · 1", timeout: 5)
          ctx.expectEqual(extensions.unpackedToAdd, 1, "one left to add")
          try await UISuites().windowAtRest(ctx, "extensions manager unpacked row settled", in: w)
          ctx.capture(w, "extensions-manager-unpacked")
          system.env.context.toggleSideView(.extensions)
        }

        try await ctx.step("Remove on an added one takes it out of Dew") {
          await offer.toggle(tool.id)
          try await ctx.waitUntil("not added", timeout: 30) { offer.items.first?.state == .offered }
          ctx.expect(model.info(tool.id) == nil, "gone from Dew")
          ctx.expect(extensions.unpackedRecord.entries.first { $0.id == tool.id }?.addedByDew == false, "no longer Dew's")
        }
      }

      // Only an empty Home gives way: one with pages stays, even when every other workspace has pages too.
      s.test("import: a Home with pages stays", timeout: 60, requires: [.shellDriver, .commandDriver]) { ctx in
        let (d, _, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let importer = try ctx.unwrap(system.importer, "ImportSystem wired")
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let library = app.library
        let homeWorkspace = try ctx.unwrap(library.regularVisibleWorkspaces.first { $0.title == "Home" && $0.icon == "🏠" }, "the Home workspace")
        let home = try FixtureChromeHome.make()
        let originalLocator = importer.locator
        importer.locator = BrowserImportLocator(homeDirectory: home)
        ctx.onCleanup {
          importer.locator = originalLocator
          try? FileManager.default.removeItem(at: home)
        }
        _ = await d.e2eCreateTab(url: try ctx.unwrap(URL(string: "about:blank"), "page"), workspaceID: homeWorkspace.id.uuidString, parentID: nil, select: false)
        ctx.expect(!homeWorkspace.tabs.isEmpty, "Home has a page")

        try await ctx.step("import workspaces, all of them with pages") {
          importer.presentImport(browser: .chrome)
          try await ctx.waitUntil("import modal", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "syncBrowserView" }
          let flow = try ctx.unwrap(importer.currentFlow, "import flow")
          try await ctx.waitUntil("profile counted", timeout: 10) { !flow.scanning && flow.scan != nil }
          flow.selectedTypes = [.bookmarks, .session]
          importer.startImport(flow)
          try await ctx.waitUntil("imported", timeout: 20) { flow.stage == .finished }
          importer.finishImport(flow)
          try await ctx.waitUntil("closed", timeout: 5) { system.env.modals.modal == nil }
          let imported = library.regularVisibleWorkspaces.filter { $0 !== homeWorkspace }
          ctx.expect(!imported.isEmpty && imported.allSatisfy { !$0.tabs.isEmpty }, "every other workspace has pages",
                     imported.map { "\($0.title): \($0.tabs.count)" }.joined(separator: ", "))
          ctx.expect(library.workspaces.contains(homeWorkspace), "Home is still there")
        }
      }

      s.test("import: Back returns to the browser picker; Esc closes the import", timeout: 60, requires: [.shellDriver, .commandDriver]) { ctx in
        let (_, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let importer = try ctx.unwrap(system.importer, "ImportSystem wired")
        let home = try FixtureChromeHome.make()
        let originalLocator = importer.locator
        importer.locator = BrowserImportLocator(homeDirectory: home)
        ctx.onCleanup {
          importer.dismiss()
          importer.locator = originalLocator
          try? FileManager.default.removeItem(at: home)
        }
        try await ctx.step("Back steps from What comes over to Pick browser; Esc closes the import") {
          importer.presentImport(browser: .chrome)
          try await ctx.waitUntil("import modal", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "syncBrowserView" }
          let flow = try ctx.unwrap(importer.currentFlow, "import flow")
          try await ctx.waitUntil("counted", timeout: 10) { !flow.scanning }
          try await UISuites().windowAtRest(ctx, "import confirm settled", in: w)
          ctx.capture(w, "import-what-comes-over")
          importer.goBack(flow)
          try await ctx.waitUntil("back to browser picker", timeout: 3) { flow.stage == .chooseBrowser }
          ctx.expectEqual(E2EDrivers.commands?.e2ePresentedModalID, "syncBrowserView", "the import stays open")
          if ctx.canUseRealInput(w) { await E2EInput.press(.escape, in: w) } else { system.env.modals.clickOut(keyboardShortcut: true) }
          try await ctx.waitUntil("Esc closes the import", timeout: 3) { system.env.modals.modal == nil }
        }
      }

      s.test("import: Import bookmarks' Bookmarks file row opens a file panel, a bookmarks file goes on Shelves and closes the sheet, a file that isn't one says so under the row",
             timeout: 90, requires: [.shellDriver, .commandDriver]) { ctx in
        let (_, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let importer = try ctx.unwrap(system.importer, "ImportSystem wired")
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dew-e2e-bookmarks-file-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let originalLocator = importer.locator
        importer.locator = BrowserImportLocator(homeDirectory: folder)
        ctx.onCleanup {
          for panel in NSApp.windows.compactMap({ $0 as? NSOpenPanel }) { panel.cancel(nil) }
          importer.dismiss()
          importer.locator = originalLocator
          try? FileManager.default.removeItem(at: folder)
        }
        @MainActor func show(_ types: [ImportDataType]?) async throws -> ImportFlow {
          importer.dismiss()
          importer.presentImport(types: types)
          try await ctx.waitUntil("import modal", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "syncBrowserView" }
          let flow = try ctx.unwrap(importer.currentFlow, "import flow")
          flow.browsers = [ImportBrowserOption(browser: .safari, isInstalled: true, hasData: true, isDefault: false)]
          try await ctx.waitUntil("the file row", timeout: 5) { E2EViewFrames.frame("import.row.bookmarksFile", in: w) != nil }
          try await UISuites().windowAtRest(ctx, "bookmarks file row settled", in: w)
          return flow
        }
        let shelf = "E2E file shelf \(UUID().uuidString.prefix(6))"
        let good = folder.appendingPathComponent("bookmarks.html")
        try """
        <!DOCTYPE NETSCAPE-Bookmark-file-1>
        <TITLE>Bookmarks</TITLE>
        <H1>Bookmarks</H1>
        <DL><p>
            <DT><H3>\(shelf)</H3>
            <DL><p>
                <DT><A HREF="https://example.com/e2e-file-1" ADD_DATE="1700000000">First</A>
                <DT><H3>Inner</H3>
                <DL><p>
                    <DT><A HREF="https://example.com/e2e-file-2" ADD_DATE="1700000000">Second</A>
                </DL><p>
            </DL><p>
        </DL><p>
        """.write(to: good, atomically: true, encoding: .utf8)
        let bad = folder.appendingPathComponent("not-bookmarks.html")
        try "<html><body><a href=\"https://example.com/\">A link</a></body></html>".write(to: bad, atomically: true, encoding: .utf8)

        try await ctx.step("the row shows in Import bookmarks, and opens a file panel") {
            _ = try await show([.bookmarks])
            let row = try await ctx.visibleControl("import.row.bookmarksFile", in: w, "Bookmarks file row")
            await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: w)
            try await ctx.waitUntil("the file panel", timeout: 10) { NSApp.windows.contains { $0 is NSOpenPanel && $0.isVisible } }
            for panel in NSApp.windows.compactMap({ $0 as? NSOpenPanel }) { panel.cancel(nil) }
            try await ctx.waitUntil("the panel closed", timeout: 5) { !NSApp.windows.contains { $0 is NSOpenPanel && $0.isVisible } }
            ctx.expectEqual(E2EDrivers.commands?.e2ePresentedModalID, "syncBrowserView", "canceling the panel keeps the sheet")
        }

        for (types, name): ([ImportDataType]?, String) in [(nil, "Import from Browser"), ([.history], "Import history")] {
          try await ctx.step("no row in \(name)") {
            importer.dismiss()
            importer.presentImport(types: types)
            try await ctx.waitUntil("import modal", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "syncBrowserView" }
            try await ctx.waitUntil("the list", timeout: 5) { E2EViewFrames.frame("import.list", in: w) != nil || E2EViewFrames.frame("import.empty", in: w) != nil }
            try await UISuites().windowAtRest(ctx, "import list settled", in: w)
            let rowAppeared = await ctx.poll(timeout: 0.3) { E2EViewFrames.frame("import.row.bookmarksFile", in: w) != nil }
            ctx.expect(!rowAppeared, "no Bookmarks file row in \(name)")
          }
        }

        try await ctx.step("a file that isn't a bookmarks file: one line under the row, the sheet stays, nothing added") {
          let flow = try await show([.bookmarks])
          let rows = app.library.shelfItems.count
          await importer.importBookmarksFile(at: bad, flow: flow)
          try await ctx.waitUntil("the line under the row", timeout: 5) { E2EViewFrames.visibleFrame("import.file.problem", in: w) != nil }
          ctx.expectEqual(flow.bookmarksFileProblem, .notABookmarksFile, "the problem")
          ctx.expectEqual(E2EDrivers.commands?.e2ePresentedModalID, "syncBrowserView", "the sheet stays")
          ctx.expectEqual(app.library.shelfItems.count, rows, "nothing on Shelves")
          if let line = E2EViewFrames.frame("import.file.problem", in: w), let row = E2EViewFrames.frame("import.row.bookmarksFile", in: w) {
            ctx.expect(line.maxY <= row.minY, "the line is under the row (window coordinates grow upward)")
          }
          ctx.capture(w, "import-file-not-bookmarks")
        }

        try await ctx.step("a bookmarks file: its folder a shelf with the nested one kept, the sheet closes, a toast says how many") {
          let flow = try await show([.bookmarks])
          await importer.importBookmarksFile(at: good, flow: flow)
          try await ctx.waitUntil("closed", timeout: 5) { system.env.modals.modal == nil }
          let made = try ctx.unwrap(app.library.shelves.first { $0.title == shelf }, "the shelf")
          ctx.expectEqual(app.library.shelfSections(made.id).map(\.path), [[], ["Inner"]], "the nested folder kept")
          ctx.expect(app.toasts.visibleToasts.contains { $0.title == "Imported from the bookmarks file" }, "the result toast")
          ctx.capture(w, "import-file-done")
          // The same file again adds nothing new.
          let again = try await show([.bookmarks])
          await importer.importBookmarksFile(at: good, flow: again)
          try await ctx.waitUntil("closed again", timeout: 5) { system.env.modals.modal == nil }
          ctx.expect(app.toasts.visibleToasts.contains { $0.title == "Nothing new from the bookmarks file" }, "nothing new the second time")
          ctx.expectEqual(app.library.shelves.filter { $0.title == shelf }.count, 1, "one shelf")
          if let id = app.library.shelves.first(where: { $0.title == shelf })?.id { _ = app.library.removeShelfItems([id]) }
        }
      }

      s.test("import: with every browser found More browsers expands into a bounded scrollable list (smaller in a short window); when it fits it doesn't scroll",
             timeout: 90, requires: [.shellDriver, .commandDriver]) { ctx in
        let (_, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let importer = try ctx.unwrap(system.importer, "ImportSystem wired")
        // An empty home: the picker's own scan finds nothing, so the browsers below are what it shows.
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("dew-e2e-import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let originalLocator = importer.locator
        let frame = w.frame
        importer.locator = BrowserImportLocator(homeDirectory: home)
        ctx.onCleanup {
          importer.dismiss()
          importer.locator = originalLocator
          w.setFrame(frame, display: true)
          try? FileManager.default.removeItem(at: home)
        }
        @MainActor func show(_ browsers: [ImportBrowser]) async throws {
          importer.dismiss()
          importer.presentImport()
          try await ctx.waitUntil("import modal", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "syncBrowserView" }
          let flow = try ctx.unwrap(importer.currentFlow, "import flow")
          flow.browsers = browsers.map { ImportBrowserOption(browser: $0, isInstalled: true, hasData: true, isDefault: false) }
          flow.browser = browsers.first
          try await ctx.waitUntil("the list", timeout: 5) { E2EViewFrames.frame("import.list", in: w) != nil }
          try await UISuites().windowAtRest(ctx, "import browser list settled", in: w)
        }
        @MainActor func resize(_ height: CGFloat) async throws {
          w.setFrame(NSRect(x: frame.minX, y: frame.maxY - height, width: max(frame.width, 1000), height: height), display: true)
          try await ctx.waitUntil("window height \(Int(height))", timeout: 3) { abs(w.frame.height - height) < 1 }
          try await UISuites().windowAtRest(ctx, "window resize settled", in: w)
        }

        // Window coordinates grow upward: a frame's minY is its bottom.
        for height: CGFloat in [800, 440] {
          try await ctx.step("every browser in a \(Int(height)) pt window: More browsers expands, list scrolls inside the fixed-height sheet to last row") {
            try await resize(height)
            try await show(ImportBrowser.allCases)
            let collapsedSheet = try ctx.unwrap(E2EViewFrames.frame("import.sheet", in: w), "the collapsed card")
            let more = try await ctx.visibleControl("import.moreBrowsers", in: w, "More browsers row")
            await E2EInput.click(at: NSPoint(x: more.midX, y: more.midY), in: w)
            try await ctx.waitUntil("expanded", timeout: 3) { E2EViewFrames.frame("import.moreBrowsers", in: w) == nil }
            try await UISuites().windowAtRest(ctx, "More browsers expanded", in: w)
            let content = try ctx.unwrap(w.contentView?.bounds.height, "the window's height")
            let sheet = try ctx.unwrap(E2EViewFrames.frame("import.sheet", in: w), "the card")
            let title = try ctx.unwrap(E2EViewFrames.frame("import.title", in: w), "the title")
            let list = try ctx.unwrap(E2EViewFrames.frame("import.list", in: w), "the list")
            let rows = try ctx.unwrap(E2EViewFrames.frame("import.list.rows", in: w), "the rows")
            let firstRow = try ctx.unwrap(E2EViewFrames.frame("import.row.chrome", in: w), "the first row")
            ctx.log("window \(Int(content)) pt; card \(Int(sheet.minY))–\(Int(sheet.maxY)), title \(Int(title.minY))–\(Int(title.maxY)), list \(Int(list.minY))–\(Int(list.maxY)), rows \(Int(rows.height)) pt")
            ctx.expect(abs(sheet.height - collapsedSheet.height) < 1, "expanding More browsers keeps the sheet height constant (\(Int(collapsedSheet.height)) vs \(Int(sheet.height)) pt)")
            ctx.expect(list.height <= 354, "the list stays within the fixed sheet's scrollable area (\(Int(list.height)) pt)")
            ctx.expect(list.height >= firstRow.height, "at least a whole row shows (\(Int(list.height)) pt, a row \(Int(firstRow.height)) pt)")
            ctx.expect(sheet.minY >= 23, "the card's bottom is at least 24 pt above the window's (\(Int(sheet.minY)) pt)")
            ctx.expect(content - sheet.maxY >= content * 0.2 - 1, "the card isn't moved up (\(Int(content - sheet.maxY)) pt from the window's top)")
            ctx.expect(title.minY > list.maxY && list.minY > sheet.minY, "the title above the list, both in the card")
            ctx.expect(rows.height > list.height + 20, "the rows are taller than the list (\(Int(rows.height)) in \(Int(list.height)) pt): it scrolls")
            ctx.capture(w, "import-chooser-\(Int(height))-top")

            // The row that ends the full list, in the sheet's order (`SetupImport.sources`: Safari after those with data).
            let flow = try ctx.unwrap(importer.currentFlow, "import flow")
            let last = "import.row.\(try ctx.unwrap(SetupImport.sources(flow).last, "a last source").browser.rawValue)"
            @MainActor func lastRowFullyVisible() -> Bool {
              guard let lastFrame = E2EViewFrames.frame(last, in: w),
                    let lastVisible = E2EViewFrames.visibleFrame(last, in: w) else { return false }
              return abs(lastVisible.height - lastFrame.height) < 1
            }
            for _ in 0..<24 where !lastRowFullyVisible() {
              E2EInput.scroll(dy: -120, at: NSPoint(x: list.midX, y: list.midY), in: w)
              _ = await ctx.poll(timeout: 0.08, interval: 0.02) { lastRowFullyVisible() }
            }
            _ = try await ctx.waitUntilSteady("import list scroll settled", timeout: 2, interval: 0.05, consecutiveReads: 3) {
              E2EViewFrames.frame(last, in: w)
            }
            let lastFrame = try ctx.unwrap(E2EViewFrames.frame(last, in: w), "the last row")
            let lastVisible = E2EViewFrames.visibleFrame(last, in: w)
            ctx.expect(lastVisible.map { abs($0.height - lastFrame.height) < 1 } ?? false,
                       "the last row scrolled fully into view", "\(String(describing: lastVisible)) of \(lastFrame)")
            ctx.expectEqual(E2EViewFrames.frame("import.title", in: w)?.maxY, title.maxY, "the title stays put")
            ctx.expectEqual(E2EViewFrames.frame("import.sheet", in: w)?.minY, sheet.minY, "the card stays put")
            ctx.capture(w, "import-chooser-\(Int(height))-end")
            importer.dismiss()
            try await ctx.waitUntil("closed", timeout: 3) { system.env.modals.modal == nil }
          }
        }

        // The sheet's whole 568 pt needs a window of 808 pt or more under the top bar (54 pt): 820.
        try await ctx.step("two browsers in an 820 pt window: the list holds its rows without scrolling while the sheet keeps its fixed height") {
          try await resize(820)
          try await show([.safari, .chrome])
          let sheet = try ctx.unwrap(E2EViewFrames.frame("import.sheet", in: w), "the card")
          let list = try ctx.unwrap(E2EViewFrames.frame("import.list", in: w), "the list")
          let rows = try ctx.unwrap(E2EViewFrames.frame("import.list.rows", in: w), "the rows")
          ctx.expect(abs(sheet.height - SyncBrowserModalView.preferredHeight) < 1, "the sheet keeps its fixed height (\(Int(sheet.height)) pt)")
          ctx.expect(abs(rows.height - list.height) < 1, "the list holds its rows exactly (\(Int(rows.height)) of \(Int(list.height)) pt)")
          ctx.capture(w, "import-chooser-few")
        }

        try await ctx.step("sheet height stays constant across Pick, Profiles, What comes over, and All moved in") {
          try await resize(820)
          try await show([.chrome, .arc])
          let flow = try ctx.unwrap(importer.currentFlow, "import flow")
          let pickHeight = try ctx.unwrap(E2EViewFrames.frame("import.sheet", in: w), "pick sheet").height
          flow.profiles = [
            ImportProfile(name: "Personal", directory: home.appendingPathComponent("Default"), isDefault: true),
            ImportProfile(name: "Work", directory: home.appendingPathComponent("Profile 1")),
          ]
          flow.profile = flow.profiles.first
          flow.stage = .profiles
          try await ctx.waitUntil("profiles stage", timeout: 3) { E2EViewFrames.frame("import.profiles", in: w) != nil }
          try await UISuites().windowAtRest(ctx, "profiles stage settled", in: w)
          let profilesHeight = try ctx.unwrap(E2EViewFrames.frame("import.sheet", in: w), "profiles sheet").height
          flow.stage = .confirm
          try await ctx.waitUntil("confirm stage", timeout: 3) { E2EViewFrames.frame("import.items", in: w) != nil }
          try await UISuites().windowAtRest(ctx, "confirm stage settled", in: w)
          let confirmHeight = try ctx.unwrap(E2EViewFrames.frame("import.sheet", in: w), "confirm sheet").height
          flow.stage = .finished
          try await ctx.waitUntil("finished stage", timeout: 3) { E2EViewFrames.frame("import.stage.done", in: w) != nil }
          try await UISuites().windowAtRest(ctx, "finished stage settled", in: w)
          let doneHeight = try ctx.unwrap(E2EViewFrames.frame("import.sheet", in: w), "done sheet").height
          ctx.expect(abs(pickHeight - SyncBrowserModalView.preferredHeight) < 1,
                     "pick sheet is \(Int(SyncBrowserModalView.preferredHeight)) pt (\(Int(pickHeight)) pt)")
          ctx.expect(abs(profilesHeight - pickHeight) < 1,
                     "profiles sheet matches pick (\(Int(profilesHeight)) vs \(Int(pickHeight)) pt)")
          ctx.expect(abs(confirmHeight - pickHeight) < 1,
                     "confirm sheet matches pick (\(Int(confirmHeight)) vs \(Int(pickHeight)) pt)")
          ctx.expect(abs(doneHeight - pickHeight) < 1,
                     "done sheet matches pick (\(Int(doneHeight)) vs \(Int(pickHeight)) pt)")
        }
      }

      s.test("import: a declined Keychain prompt says so, asks once, and Try again brings the rest", timeout: 90,
             requires: [.shellDriver, .commandDriver]) { ctx in
        let (_, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let importer = try ctx.unwrap(system.importer, "ImportSystem wired")
        let home = try FixtureChromeHome.make(withSecrets: true)
        let originalLocator = importer.locator
        let originalKeys = importer.keyProvider
        let keys = E2EScriptedKeychain(answers: [nil, FixtureChromeHome.safeStoragePassword, nil])
        importer.locator = BrowserImportLocator(homeDirectory: home)
        importer.keyProvider = keys
        ctx.onCleanup {
          importer.dismiss()
          importer.locator = originalLocator
          importer.keyProvider = originalKeys
          try? FileManager.default.removeItem(at: home)
        }
        let flow = try await ctx.step("import, decline the Keychain") { () -> ImportFlow in
          importer.presentImport(browser: .chrome)
          try await ctx.waitUntil("import modal", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "syncBrowserView" }
          let flow = try ctx.unwrap(importer.currentFlow, "import flow")
          try await ctx.waitUntil("counted", timeout: 10) { !flow.scanning }
          flow.selectedTypes = [.history, .cookies, .passwords]
          ctx.expectEqual(flow.upcomingPrompts, [.keychain], "the heads-up warns of the Keychain prompt")
          try await UISuites().windowAtRest(ctx, "Keychain heads-up settled", in: w)
          ctx.capture(w, "import-keychain-heads-up")
          importer.startImport(flow)
          try await ctx.waitUntil("declined, said so", timeout: 20) { flow.problem != nil && flow.stage != .importing }
          return flow
        }
        try await ctx.step("the decline is shown with a way on") {
          let problem = try ctx.unwrap(flow.problem, "problem")
          ctx.expectEqual(problem.kind, .keychainDeclined, "kind")
          ctx.expectEqual(Set(problem.kinds), [.cookies, .passwords], "cookies and passwords left out")
          ctx.expect(problem.canContinueWithout, "history came in: can go on without")
          ctx.expect(problem.message.contains("Keychain"), "the message names the Keychain", problem.message)
          ctx.expectEqual(keys.asked, 1, "one Keychain prompt for cookies and passwords together")
          ctx.expectEqual(flow.promptLog, [.keychain], "prompt log")
          ctx.expectEqual(flow.summary?.historyItems, 2, "history imported anyway")
          ctx.expectEqual(E2EDrivers.commands?.e2ePresentedModalID, "syncBrowserView", "the import stays open (not a silent end)")
          try await UISuites().windowAtRest(ctx, "Keychain declined settled", in: w)
          ctx.capture(w, "import-keychain-declined")
        }
        try await ctx.step("Try again: asks once more, brings cookies and passwords") {
          importer.retryDeclined(flow)
          try await ctx.waitUntil("finished", timeout: 20) { flow.stage == .finished && flow.problem == nil }
          ctx.expectEqual(keys.asked, 2, "one more prompt for the retry")
          let summary = try ctx.unwrap(flow.summary, "summary")
          ctx.expect(summary.cookies > 0, "cookies imported", "\(summary.cookies)")
          ctx.expectEqual(summary.passwords, 1, "the login imported")
          ctx.expect(summary.declined.isEmpty, "nothing left out", "\(summary.declined)")
          importer.finishImport(flow)
          try await ctx.waitUntil("closed", timeout: 5) { system.env.modals.modal == nil }
          _ = await ctx.poll(timeout: 3) { E2EViewFrames.frame("toast.browserImport.done", in: w) != nil }
          try await UISuites().windowAtRest(ctx, "retried import toast settled", in: w)
          ctx.capture(w, "import-keychain-retried-toast")
        }
        try await ctx.step("decline again, Continue without: Done closes and the toast says what stayed out") {
          importer.presentImport(browser: .chrome)
          try await ctx.waitUntil("import modal", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "syncBrowserView" }
          let again = try ctx.unwrap(importer.currentFlow, "flow")
          try await ctx.waitUntil("counted", timeout: 10) { !again.scanning }
          again.selectedTypes = [.history, .passwords]
          importer.startImport(again)
          try await ctx.waitUntil("declined", timeout: 20) { again.problem?.kind == .keychainDeclined }
          importer.finishWithoutDeclined(again)
          try await ctx.waitUntil("all moved in", timeout: 5) { again.stage == .finished }
          importer.finishImport(again)
          try await ctx.waitUntil("closed", timeout: 5) { system.env.modals.modal == nil }
          let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app")
          let toast = try ctx.unwrap(app.toasts.toasts.first { $0.id == "browserImport.done" }, "result toast")
          ctx.expectEqual(toast.title, "Nothing imported from Chrome",
                          "re-imported history added 0 new items while passwords failed")
          ctx.expect(toast.text.contains("weren't imported"), "the toast says passwords stayed out", toast.text)
          try await ctx.waitUntil("new toast title visible on screen", timeout: 5) {
            guard E2EViewFrames.frame("import.sheet", in: w) == nil,
                  E2EViewFrames.frame("toast.browserImport.done", in: w) != nil,
                  let root = w.contentView.map({ $0.superview ?? $0 }) else { return false }
            @MainActor func showsTitle(_ view: NSView) -> Bool {
              if let field = view as? NSTextField, !field.isHiddenOrHasHiddenAncestor,
                 field.stringValue == toast.title || field.attributedStringValue.string == toast.title {
                return true
              }
              return view.subviews.contains(where: showsTitle)
            }
            @MainActor func matchingCard(_ view: NSView) -> NSView? {
              if view.accessibilityIdentifier() == "toast.browserImport.done",
                 !view.isHiddenOrHasHiddenAncestor, view.alphaValue > 0.99, showsTitle(view) {
                return view
              }
              return view.subviews.lazy.compactMap(matchingCard).first
            }
            guard let cardView = matchingCard(root) else { return false }
            let layerOpacity = (cardView.layer?.presentation() ?? cardView.layer)?.opacity ?? 1
            if let clip = cardView.superview?.layer,
               abs((clip.presentation() ?? clip).position.y - clip.position.y) >= 1 {
              return false
            }
            return layerOpacity > 0.99
          }
          try await UISuites().windowAtRest(ctx, "continue-without toast settled", in: w)
          ctx.capture(w, "import-continue-without-toast")
        }
      }

      s.test("import: Chrome's data kept by macOS → its folder's Authorize panel; closed, Files & Folders is the fallback and the import goes on once Dew is back", timeout: 90,
             requires: [.shellDriver, .commandDriver]) { ctx in
        let (_, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let importer = try ctx.unwrap(system.importer, "ImportSystem wired")
        guard ImportBrowser.macOSProtectsBrowserData else { try ctx.skip("macOS before 27 doesn't keep Chrome's data") }
        ctx.givingBackEmptyHome(app: try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state"))
        let home = try FixtureChromeHome.make()
        let chrome = home.appendingPathComponent("Library/Application Support/Google/Chrome")
        let originalLocator = importer.locator
        let originalOpener = importer.openSystemSettings
        let originalAuthorize = importer.authorizeFolder
        var opened: [URL] = []
        var asked: [(folder: URL, prompt: ImportFolderPanel.Prompt)] = []
        var resumeAuthorize: CheckedContinuation<Bool, Never>?
        importer.locator = BrowserImportLocator(homeDirectory: home)
        importer.treatsFixtureHomeAsProtected = true
        importer.openSystemSettings = { opened.append($0) }
        // The user closes the panel without Authorize.
        importer.authorizeFolder = { folder, prompt in
          asked.append((folder, prompt))
          return await withCheckedContinuation { resumeAuthorize = $0 }
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: chrome.path)
        ctx.onCleanup {
          if let pending = resumeAuthorize { resumeAuthorize = nil; pending.resume(returning: false) }
          try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: chrome.path)
          importer.dismiss()
          importer.locator = originalLocator
          importer.openSystemSettings = originalOpener
          importer.authorizeFolder = originalAuthorize
          importer.treatsFixtureHomeAsProtected = false
          try? FileManager.default.removeItem(at: home)
        }
        let flow = try await ctx.step("the heads-up names the panel before anything is read") { () -> ImportFlow in
          importer.presentImport(browser: .chrome)
          try await ctx.waitUntil("import modal", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "syncBrowserView" }
          let flow = try ctx.unwrap(importer.currentFlow, "import flow")
          ctx.expectEqual(flow.access, .needsBrowserData, "nothing of Chrome's read yet")
          ctx.expect(flow.scan == nil && !flow.scanning, "no scan of a kept folder before the user goes on")
          flow.selectedTypes = [.history, .bookmarks]
          ctx.expectEqual(flow.upcomingPrompts, [.browserData], "heads-up")
          try await UISuites().windowAtRest(ctx, "Chrome heads-up settled", in: w)
          ctx.capture(w, "import-chrome-heads-up")
          return flow
        }
        try await ctx.step("Import: turned down → the panel on Chrome's folder, not System Settings; closed, it says so") {
          importer.startImport(flow)
          try await ctx.waitUntil("the panel is up", timeout: 10) { flow.access == .authorizingFolder && resumeAuthorize != nil }
          try await UISuites().windowAtRest(ctx, "Chrome authorizing folder settled", in: w)
          ctx.capture(w, "import-chrome-authorizing-folder")
          let finishAuthorize = resumeAuthorize
          resumeAuthorize = nil
          finishAuthorize?.resume(returning: false)
          try await ctx.waitUntil("stopped", timeout: 5) { flow.problem != nil }
          ctx.expectEqual(flow.problem?.kind, .folderNotAuthorized, "says the folder wasn't authorized")
          ctx.expectEqual(flow.problem?.settingsPermission, .browserData, "offers Files & Folders instead")
          ctx.expectEqual(asked.map(\.folder.path), [chrome.path], "one panel, on Chrome's data folder")
          ctx.expectEqual(asked.first?.prompt.line, "Click **Authorize** to import from Google Chrome", "the guide's line")
          ctx.expect(opened.isEmpty, "System Settings stays shut", "\(opened)")
          try await UISuites().windowAtRest(ctx, "Chrome folder-not-authorized settled", in: w)
          ctx.capture(w, "import-chrome-folder-not-authorized")
        }
        try await ctx.step("Open System Settings: Files & Folders opens, the flow waits") {
          importer.allowInSettings(flow)
          try await ctx.waitUntil("waiting for the switch", timeout: 10) { flow.access == .waitingForBrowserData }
          ctx.expectEqual(opened.count, 1, "System Settings opened once")
          ctx.expect(opened.last?.absoluteString.contains("Privacy_FilesAndFolders") == true, "on Files & Folders", "\(opened)")
          ctx.expectEqual(flow.promptLog, [.browserData], "one browser-data step")
          try await UISuites().windowAtRest(ctx, "Chrome waiting for Files & Folders settled", in: w)
          ctx.capture(w, "import-chrome-waiting-files-and-folders")
          // The click on the window that brings Dew back must not close the import waiting for the switch.
          system.env.modals.clickOut(keyboardShortcut: false)
          let dismissed = await ctx.poll(timeout: 0.2) { E2EDrivers.commands?.e2ePresentedModalID != "syncBrowserView" }
          ctx.expect(!dismissed, "a backdrop click keeps the waiting import")
        }
        try await ctx.step("switch on, Dew back in front: the import goes on by itself") {
          try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: chrome.path)
          NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
          try await ctx.waitUntil("imported", timeout: 20) { flow.stage == .finished }
          ctx.expectEqual(flow.summary?.historyItems, 2, "history")
          // Read; on Shelves they may be there already (the fixture profile's spec brings the same ones, adding 0).
          ctx.expect(flow.summary?.succeeded.contains(.bookmarks) == true, "bookmarks")
          ctx.expectEqual(opened.count, 1, "System Settings not opened again")
          ctx.expectEqual(asked.count, 1, "the panel not shown again")
        }
      }

      s.test("import: scripted Chrome profiles and closing the modal during the count", timeout: 60,
             requires: [.shellDriver, .commandDriver]) { ctx in
        _ = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let importer = try ctx.unwrap(system.importer, "ImportSystem wired")
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        ctx.givingBackEmptyHome(app: app)
        let protects = ImportBrowser.macOSProtectsBrowserData
        ImportBrowser.macOSProtectsBrowserData = true
        ctx.onCleanup { ImportBrowser.macOSProtectsBrowserData = protects }
        // Earlier Chrome imports can leave bookmarks on the shared shelves.
        let bookmarkPath = UUID().uuidString + "/"
        let home = try FixtureChromeHome.make(bookmarkPath: bookmarkPath)
        let chrome = home.appendingPathComponent("Library/Application Support/Google/Chrome")
        try FixtureChromeHome.addWorkProfile(to: chrome, bookmarkPath: bookmarkPath)
        let originalLocator = importer.locator
        let originalAuthorize = importer.authorizeFolder
        let profilesBefore = Set(app.library.profiles.map(\.id))
        let shelvesBefore = Set(app.library.shelfItems.keys)
        importer.locator = BrowserImportLocator(homeDirectory: home)
        importer.treatsFixtureHomeAsProtected = true
        importer.authorizeFolder = { folder, _ in
          guard folder.standardizedFileURL.path == chrome.standardizedFileURL.path else { return false }
          try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: chrome.path)
          return true
        }
        ctx.onCleanup {
          try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: chrome.path)
          importer.dismiss()
          importer.locator = originalLocator
          importer.authorizeFolder = originalAuthorize
          importer.treatsFixtureHomeAsProtected = false
          // Bookmark shelves are shared across profiles and outlive the fixture workspaces.
          _ = app.library.removeShelfItems(app.library.shelfItems.keys.filter { !shelvesBefore.contains($0) })
          for profile in app.library.profiles where !profilesBefore.contains(profile.id) { app.library.removeProfile(profile.id) }
          try? FileManager.default.removeItem(at: home)
        }
        importer.presentImport(browser: .chrome)
        try await ctx.waitUntil("import modal", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "syncBrowserView" }
        let flow = try ctx.unwrap(importer.currentFlow, "import flow")
        // No suspension between starting a fresh count and closing its window.
        importer.select(.chrome, in: flow, checksAccess: false)
        flow.access = .ready
        flow.selectedTypes = [.bookmarks]
        importer.startImport(flow)
        importer.dismiss()
        try await ctx.waitUntil("count settled") { flow.stage != .importing }
        ctx.expectEqual(flow.problem?.kind, .cancelled, "closed while counting stops before profile review")
        ctx.expect(flow.summary == nil && flow.stage != .profiles, "no hidden picker and no read")
        try await ctx.waitUntil("closed", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID != "syncBrowserView" }

        let file = home.appendingPathComponent("browser-import-report.json")
        for folder in ["Profile 1", nil] as [String?] {
          if folder != nil {
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: chrome.path)
          }
          ImportScriptedRun.run(spec: "chrome:bookmarks", importer: importer, app: app, reportDirectory: home,
                                noPrompt: false, profileFolder: folder, quitWhenDone: false)
          try await ctx.waitUntil("script reported without a manual choice", timeout: 15) { FileManager.default.fileExists(atPath: file.path) }
          let report = try ctx.unwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any], "report")
          ctx.expectEqual(report["finished"] as? Bool, true, "script finished")
          let summary = try ctx.unwrap(report["summary"] as? [String: Any], "script summary")
          ctx.expectEqual(summary["bookmarks"] as? Int, folder == nil ? 3 : 2, "new bookmarks after each choice")
          if let folder { ctx.expectEqual(report["profile"] as? String, folder, "folder picked after access") }
          ctx.expectEqual(app.library.isShelved(URL(string: "https://tracker.example.com/\(bookmarkPath)")!), folder == nil, "Personal only in the full import")
          ctx.expect(app.library.isShelved(URL(string: "https://wiki.work-e2e.example.com/\(bookmarkPath)")!), "Work saved")
          try FileManager.default.removeItem(at: file)
          try await ctx.waitUntil("script closed", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID != "syncBrowserView" }
        }
      }

      s.test("import: Chrome's data kept by macOS, two profiles → Authorize on its folder, choose Personal only, no System Settings; again, counted on the pick with no panel", timeout: 90,
             requires: [.shellDriver, .commandDriver]) { ctx in
        let (_, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let importer = try ctx.unwrap(system.importer, "ImportSystem wired")
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        ctx.givingBackEmptyHome(app: app)
        // macOS 27's rule on any host: a pinned folder stands in for the kept one.
        let protects = ImportBrowser.macOSProtectsBrowserData
        ImportBrowser.macOSProtectsBrowserData = true
        ctx.onCleanup { ImportBrowser.macOSProtectsBrowserData = protects }
        // Earlier Chrome imports can leave bookmarks on the shared shelves.
        let bookmarkPath = UUID().uuidString + "/"
        let home = try FixtureChromeHome.make(bookmarkPath: bookmarkPath)
        let chrome = home.appendingPathComponent("Library/Application Support/Google/Chrome")
        try FixtureChromeHome.addWorkProfile(to: chrome, bookmarkPath: bookmarkPath)
        let originalLocator = importer.locator
        let originalOpener = importer.openSystemSettings
        let originalAuthorize = importer.authorizeFolder
        let profilesBefore = Set(app.library.profiles.map(\.id))
        var opened: [URL] = []
        var asked = 0
        importer.locator = BrowserImportLocator(homeDirectory: home)
        importer.treatsFixtureHomeAsProtected = true
        importer.openSystemSettings = { opened.append($0) }
        // Authorize: macOS then lets Dew read the folder (every profile in it).
        importer.authorizeFolder = { folder, _ in
          asked += 1
          await Task.yield()
          try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
          return true
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: chrome.path)
        ctx.onCleanup {
          try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: chrome.path)
          importer.dismiss()
          importer.locator = originalLocator
          importer.openSystemSettings = originalOpener
          importer.authorizeFolder = originalAuthorize
          importer.treatsFixtureHomeAsProtected = false
          for profile in app.library.profiles where !profilesBefore.contains(profile.id) { app.library.removeProfile(profile.id) }
          try? FileManager.default.removeItem(at: home)
        }
        importer.presentImport(browser: .chrome)
        try await ctx.waitUntil("import modal", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "syncBrowserView" }
        let flow = try ctx.unwrap(importer.currentFlow, "import flow")
        ctx.expectEqual(flow.access, .needsBrowserData, "nothing of Chrome's read yet")
        flow.selectedTypes = [.bookmarks]
        importer.startImport(flow)
        try await ctx.waitUntil("profiles after Authorize", timeout: 20) { flow.stage == .profiles || flow.stage == .finished }
        ctx.expectEqual(flow.stage, .profiles, "choose before importing")
        ctx.expect(flow.summary == nil && flow.progress == nil, "nothing imported")
        try await ctx.waitUntil("profiles on screen") { E2EViewFrames.frame("import.profiles", in: w) != nil }
        try await UISuites().windowAtRest(ctx, "profiles settled", in: w)
        ctx.capture(w, "import-chrome-authorized-profiles")
        ctx.expectEqual(flow.includedProfiles.count, 2, "both ticked initially")
        let work = try ctx.unwrap(flow.profiles.first { $0.name == "Work" }, "Work")
        importer.toggleProfile(work, in: flow)
        try await UISuites().windowAtRest(ctx, "Work unticked", in: w)
        ctx.capture(w, "import-chrome-personal")
        ctx.expect(!app.library.isShelved(URL(string: "https://tracker.example.com/\(bookmarkPath)")!), "no Personal bookmark before Continue")
        importer.continueFromProfiles(flow)
        try ctx.require(flow.stage == .importing || flow.stage == .finished, "Continue imports without asking for data again")
        ctx.expectEqual(flow.selectedTypes, [.bookmarks], "original kinds retained")
        try await ctx.waitUntil("imported", timeout: 20) { flow.stage == .finished }
        ctx.expectEqual(asked, 1, "one panel")
        ctx.expect(opened.isEmpty, "never opened System Settings", "\(opened)")
        ctx.expect(app.library.isShelved(URL(string: "https://tracker.example.com/\(bookmarkPath)")!), "Personal imported")
        ctx.expect(!app.library.isShelved(URL(string: "https://wiki.work-e2e.example.com/\(bookmarkPath)")!)
                     && !app.library.isShelved(URL(string: "https://board.work-e2e.example.com/\(bookmarkPath)")!),
                   "Work stayed out")
        ctx.expectEqual(Set(app.library.profiles.map(\.id)), profilesBefore, "no Work profile")
        // The same choice across Quit & Reopen. The restored flow must wait for review even
        // if a click arrives before the new count finishes.
        importer.keepForRelaunch(flow)
        importer.dismiss()
        try await ctx.waitUntil("closed before resume", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID != "syncBrowserView" }
        importer.resumePendingImport()
        try await ctx.waitUntil("resumed modal", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "syncBrowserView" }
        let resumed = try ctx.unwrap(importer.currentFlow, "resumed flow")
        if resumed.access != .ready { importer.startImport(resumed) }
        try await ctx.waitUntil("review on resume", timeout: 20) { resumed.stage == .profiles || resumed.stage == .finished }
        ctx.expectEqual(resumed.stage, .profiles, "no automatic import on resume")
        ctx.expectEqual(resumed.includedProfiles.map(\.name), ["Personal"], "Work stays unticked after reopening")
        importer.goBack(resumed)
        ctx.expectEqual(resumed.stage, .confirm, "Back returns to the data choice without importing")
        ctx.expect(resumed.summary == nil, "Back did not import")
        importer.startImport(resumed)
        try await ctx.waitUntil("profile review again") { resumed.stage == .profiles }
        ctx.expectEqual(resumed.includedProfiles.map(\.name), ["Personal"], "Back keeps Work off")
        importer.continueFromProfiles(resumed)
        ctx.expect(resumed.stage != .confirm, "Continue resumes the pending import")
        try await ctx.waitUntil("retried", timeout: 20) { resumed.stage == .finished }
        ctx.expectEqual(Set(app.library.profiles.map(\.id)), profilesBefore, "retry kept Work out")
        // Importing again (or another account on this Mac): the folder is authorized already, so picking Chrome counts
        // it like any browser, with no heads-up, and the import needs no panel.
        importer.dismiss()
        try await ctx.waitUntil("closed", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID != "syncBrowserView" }
        importer.presentImport()
        try await ctx.waitUntil("import modal again", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "syncBrowserView" }
        let again = try ctx.unwrap(importer.currentFlow, "import flow again")
        importer.chooseBrowser(.chrome, in: again)
        await importer.continueFromChooseBrowser(again)
        try await ctx.waitUntil("counted on the pick", timeout: 10) { again.access == .ready && again.scan != nil && !again.scanning }
        ctx.expect(again.upcomingPrompts.isEmpty, "no heads-up", "\(again.upcomingPrompts)")
        ctx.expectEqual(again.profiles.count, 2, "both profiles listed")
        again.selectedTypes = [.bookmarks]
        ctx.expectEqual(again.stage, .profiles, "readable profiles available before confirmation")
        importer.continueFromProfiles(again)
        ctx.expectEqual(again.stage, .confirm, "readable profiles still need one data confirmation")
        ctx.expect(again.progress == nil && again.summary == nil, "confirmation precedes the first read")
        importer.startImport(again)
        try await ctx.waitUntil("imported again", timeout: 20) { again.stage == .finished }
        ctx.expectEqual(asked, 1, "no panel the second time")
        ctx.expect(opened.isEmpty, "never opened System Settings", "\(opened)")
        // A pick that isn't the person's (Setup's of the default browser) lists nothing, even with the folder readable.
        importer.select(.chrome, in: again)
        let oldCheck = again.accessCheck
        importer.select(.safari, in: again, checksAccess: false)
        importer.select(.chrome, in: again, checksAccess: false)
        await oldCheck?.value
        ctx.expect(again.excludedProfiles.isEmpty && again.reviewedProfiles.isEmpty, "a new source starts fresh")
        ctx.expectEqual(again.access, .needsBrowserData, "not listed: still waits for the go-on")
        ctx.expect(again.scan == nil && !again.scanning, "not counted")
      }

      s.test("import: a browser macOS isn't known to keep → the Authorize panel on each folder it turns down (Arc's app folder then User Data; Ardia's Chromium) and the import goes on", timeout: 120,
             requires: [.shellDriver, .commandDriver]) { ctx in
        let (_, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let importer = try ctx.unwrap(system.importer, "ImportSystem wired")
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        ctx.givingBackEmptyHome(app: app)
        // Arc and Ardia aren't on macOS 27.2.1's list (`dataFolderIsProtected`): pinned fixture folders (EACCES) stand in
        // for a rule Apple might add, through the same listing.
        let home = try SetupFixtureHome.make()
        try SetupFixtureHome.addArdia(to: home)
        let support = home.appendingPathComponent("Library/Application Support")
        let arcApp = support.appendingPathComponent("Arc"), arcData = support.appendingPathComponent("Arc/User Data")
        let ardiaData = support.appendingPathComponent("com.ardia.browser/Chromium")
        let originalLocator = importer.locator
        let originalOpener = importer.openSystemSettings
        let originalAuthorize = importer.authorizeFolder
        let favoritesBefore = app.library.favorites(in: .shared)
        var opened: [URL] = []
        var asked: [URL] = []
        importer.locator = BrowserImportLocator(homeDirectory: home)
        importer.openSystemSettings = { opened.append($0) }
        // Authorize: macOS then lets Dew read that folder (and only that one).
        importer.authorizeFolder = { folder, _ in
          asked.append(folder)
          await Task.yield()
          try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
          return true
        }
        ctx.onCleanup {
          for folder in [arcData, arcApp, ardiaData] {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
          }
          for favorite in app.library.favorites(in: .shared) where !favoritesBefore.contains(where: { $0 === favorite }) { app.library.removeFavorite(favorite) }
          importer.dismiss()
          importer.locator = originalLocator
          importer.openSystemSettings = originalOpener
          importer.authorizeFolder = originalAuthorize
          try? FileManager.default.removeItem(at: home)
        }
        let cases: [(browser: ImportBrowser, turnedDown: [URL], panels: [URL])] = [
          // Both kept by rules of their own: the outer folder first (`StorableSidebar.json` is there), then User Data.
          (.arc, [arcData, arcApp], [arcApp, arcData]),
          // Only the engine's folder: `session.json` above it reads as before.
          (.ardia, [ardiaData], [ardiaData]),
        ]
        for row in cases {
          let browser = row.browser
          try await ctx.step("\(browser.displayName): picked, its folder turned down → the heads-up, then one panel per folder") {
            asked = []
            for folder in row.turnedDown { try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path) }
            importer.presentImport()
            try await ctx.waitUntil("import modal", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "syncBrowserView" }
            let flow = try ctx.unwrap(importer.currentFlow, "import flow")
            importer.chooseBrowser(browser, in: flow)
            try await ctx.waitUntil("counted", timeout: 10) { !flow.scanning && flow.scan != nil }
            await importer.continueFromChooseBrowser(flow)
            try await ctx.waitUntil("What comes over", timeout: 5) { flow.stage == .confirm }
            try await UISuites().windowAtRest(ctx, "\(browser.displayName) refused confirm settled", in: w)
            ctx.capture(w, "import-\(browser.rawValue)-refused-confirm")
            ctx.expectEqual(flow.access, .denied, "the pick found the folder turned down, not empty")
            ctx.expectEqual(flow.upcomingPrompts.first, .browserData, "the folder's heads-up, as for Chrome")
            flow.selectedTypes = [.session]
            importer.startImport(flow)
            try await ctx.waitUntil("imported", timeout: 30) { flow.stage == .finished || flow.problem != nil }
            ctx.expectEqual(asked.map(\.standardizedFileURL.path), row.panels.map(\.standardizedFileURL.path), "a panel on each folder turned down, outer first")
            ctx.expect(flow.problem == nil, "no stop", flow.problem?.message ?? "")
            ctx.expect(flow.summary?.succeeded.contains(.session) == true, "its tabs came over", "\(flow.summary?.failures ?? [:])")
            // Read from the authorized folders (what lands may merge into the workspaces of the same name Arc's row made).
            ctx.expect(flow.scan?.spaces?.workspaces.isEmpty == false, "its spaces were read", flow.scan?.summary ?? "no count")
            ctx.expect(opened.isEmpty, "System Settings stays shut", "\(opened)")
            importer.finishImport(flow)
            try await ctx.waitUntil("closed", timeout: 5) { system.env.modals.modal == nil }
          }
        }
        // A file kept on its own, its folders readable: before the pick (the count is turned down) and after it (the
        // import's read is; before the panel this read again and again with no click).
        let sidebar = support.appendingPathComponent("Arc/StorableSidebar.json")
        ctx.onCleanup { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: sidebar.path) }
        for afterCount in [false, true] {
          let when = afterCount ? "after the count" : "before the pick"
          try await ctx.step("a file kept on its own (\(when)), its folders readable → one panel on its folder, still kept → the message: no loop") {
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: sidebar.path)
            if !afterCount { try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: sidebar.path) }
            asked = []
            importer.presentImport()
            try await ctx.waitUntil("import modal", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "syncBrowserView" }
            let flow = try ctx.unwrap(importer.currentFlow, "import flow")
            importer.chooseBrowser(.arc, in: flow)
            try await ctx.waitUntil("counted", timeout: 10) { !flow.scanning && flow.scan != nil }
            await importer.continueFromChooseBrowser(flow)
            try await ctx.waitUntil("What comes over", timeout: 5) { flow.stage == .confirm }
            ctx.expectEqual(flow.access, afterCount ? .ready : .denied, "the count \(afterCount ? "read it" : "was turned down")")
            if afterCount { try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: sidebar.path) }
            // Every time the import starts reading (a loop would start it again and again with no click).
            let reads = ImportStarts(flow)
            defer { reads.stop() }
            flow.selectedTypes = [.session]
            importer.startImport(flow)
            // The panel on the file's folder, Authorize (the stub's chmod opens the folder; the file's own lock stays, as
            // a grant can't change a file's permissions), the read again, still turned down: the message.
            try await ctx.waitUntil("stopped", timeout: 20) { !asked.isEmpty && flow.problem != nil && flow.stage == .confirm && flow.access == .denied }
            let restarted = await ctx.poll(timeout: 1.5, interval: 0.1) { flow.stage != .confirm || flow.problem == nil }
            ctx.expect(!restarted, "stays stopped", "\(flow.stage)")
            ctx.expectEqual(asked.map(\.standardizedFileURL.path), [arcApp.standardizedFileURL.path], "one panel, on the file's folder")
            ctx.expect(reads.count <= 2, "read twice at most (before and after the panel), not again by itself", "\(reads.count) reads")
            ctx.expectEqual(flow.problem?.kind, .browserDataDenied, "the \"Dew needs …'s folder\" stop")
            ctx.expectEqual(flow.access, .denied, "Try again or Files & Folders from here")
            ctx.expect(opened.isEmpty, "System Settings stays shut", "\(opened)")
            try await UISuites().windowAtRest(ctx, "Arc file-refused stopped settled", in: w)
            ctx.capture(w, "import-arc-file-refused-stopped-\(afterCount ? "read" : "count")")
            importer.dismiss()
            try await ctx.waitUntil("closed", timeout: 5) { system.env.modals.modal == nil }
          }
        }
        try await ctx.step("a file kept on its own, its kind unticked → no heads-up, no panel, the ticked kinds import") {
          try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: sidebar.path)
          asked = []
          importer.presentImport()
          try await ctx.waitUntil("import modal", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "syncBrowserView" }
          let flow = try ctx.unwrap(importer.currentFlow, "import flow")
          importer.chooseBrowser(.arc, in: flow)
          try await ctx.waitUntil("counted", timeout: 10) { !flow.scanning && flow.scan != nil }
          await importer.continueFromChooseBrowser(flow)
          try await ctx.waitUntil("What comes over", timeout: 5) { flow.stage == .confirm }
          flow.selectedTypes = [.history]
          ctx.expect(flow.upcomingPrompts.isEmpty, "no heads-up for an unticked kind", "\(flow.upcomingPrompts)")
          importer.startImport(flow)
          try await ctx.waitUntil("imported", timeout: 20) { flow.stage == .finished || flow.problem != nil }
          ctx.expect(flow.stage == .finished, "imported", flow.problem?.message ?? "")
          ctx.expect(flow.summary?.succeeded.contains(.history) == true, "history came over", "\(flow.summary?.failures ?? [:])")
          ctx.expect(asked.isEmpty, "no panel", "\(asked)")
          ctx.expect(opened.isEmpty, "System Settings stays shut", "\(opened)")
          importer.finishImport(flow)
          try await ctx.waitUntil("closed", timeout: 5) { system.env.modals.modal == nil }
        }
      }

      s.test("import: Chrome installed but never opened, its data kept by macOS → no Files & Folders wait, it says there's nothing", timeout: 60,
             requires: [.shellDriver, .commandDriver]) { ctx in
        let (_, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let importer = try ctx.unwrap(system.importer, "ImportSystem wired")
        let protects = ImportBrowser.macOSProtectsBrowserData
        // An empty home: no Chrome folder at all, as for a Chrome that was never opened.
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("dew-e2e-import-empty-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let originalLocator = importer.locator
        let originalOpener = importer.openSystemSettings
        let originalAuthorize = importer.authorizeFolder
        var opened: [URL] = []
        var asked = 0
        importer.locator = BrowserImportLocator(homeDirectory: home)
        importer.treatsFixtureHomeAsProtected = true
        ImportBrowser.macOSProtectsBrowserData = true
        importer.openSystemSettings = { opened.append($0) }
        importer.authorizeFolder = { _, _ in asked += 1; return false }
        ctx.onCleanup {
          importer.dismiss()
          importer.locator = originalLocator
          importer.openSystemSettings = originalOpener
          importer.authorizeFolder = originalAuthorize
          importer.treatsFixtureHomeAsProtected = false
          ImportBrowser.macOSProtectsBrowserData = protects
          try? FileManager.default.removeItem(at: home)
        }
        importer.presentImport(browser: .chrome)
        try await ctx.waitUntil("import modal", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "syncBrowserView" }
        let flow = try ctx.unwrap(importer.currentFlow, "import flow")
        ctx.expect(flow.access != .needsBrowserData, "no Files & Folders step for a browser with no data", "\(flow.access)")
        // The count first (it ran beside the import before, and either could land first): nothing kept from Dew.
        try await ctx.waitUntil("counted", timeout: 10) { !flow.scanning }
        ctx.expect(flow.problem == nil, "the count doesn't call it kept by macOS", "\(String(describing: flow.problem?.kind))")
        importer.startImport(flow)
        try await ctx.waitUntil("an answer", timeout: 10) { flow.problem != nil || flow.access == .waitingForBrowserData }
        ctx.expectEqual(opened.count, 0, "System Settings not opened")
        ctx.expectEqual(asked, 0, "no folder panel")
        ctx.expectEqual(flow.problem?.kind, .nothingFound, "it says there's nothing to import")
        try await UISuites().windowAtRest(ctx, "Chrome no-data settled", in: w)
        ctx.capture(w, "import-chrome-no-data")
      }

      s.test("import: closing the import while it waits for a System Settings switch says it stopped", timeout: 60,
             requires: [.shellDriver, .commandDriver]) { ctx in
        let (_, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let importer = try ctx.unwrap(system.importer, "ImportSystem wired")
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app")
        guard ImportBrowser.macOSProtectsBrowserData else { try ctx.skip("macOS before 27 doesn't keep Chrome's data") }
        let home = try FixtureChromeHome.make()
        let chrome = home.appendingPathComponent("Library/Application Support/Google/Chrome")
        let originalLocator = importer.locator
        let originalOpener = importer.openSystemSettings
        let originalAuthorize = importer.authorizeFolder
        importer.locator = BrowserImportLocator(homeDirectory: home)
        importer.treatsFixtureHomeAsProtected = true
        importer.openSystemSettings = { _ in }
        importer.authorizeFolder = { _, _ in false }
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: chrome.path)
        ctx.onCleanup {
          try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: chrome.path)
          importer.dismiss()
          importer.locator = originalLocator
          importer.openSystemSettings = originalOpener
          importer.authorizeFolder = originalAuthorize
          importer.treatsFixtureHomeAsProtected = false
          try? FileManager.default.removeItem(at: home)
        }
        try await ctx.step("waiting, Esc: closed, and a toast says it stopped") {
          importer.presentImport(browser: .chrome)
          try await ctx.waitUntil("import modal", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "syncBrowserView" }
          let flow = try ctx.unwrap(importer.currentFlow, "import flow")
          flow.selectedTypes = [.history]
          importer.startImport(flow)
          // The panel closed, then Files & Folders (the fallback).
          try await ctx.waitUntil("the panel closed", timeout: 10) { flow.problem?.kind == .folderNotAuthorized }
          importer.allowInSettings(flow)
          try await ctx.waitUntil("waiting for the switch", timeout: 10) { flow.access == .waitingForBrowserData }
          if ctx.canUseRealInput(w) { await E2EInput.press(.escape, in: w) } else { system.env.modals.clickOut(keyboardShortcut: true) }
          try await ctx.waitUntil("closed", timeout: 3) { system.env.modals.modal == nil }
          try await ctx.waitUntil("the toast says it stopped", timeout: 3) {
            app.toasts.toasts.contains { $0.id == "browserImport.done" && $0.title.contains("canceled") }
          }
          ctx.capture(w, "import-closed-while-waiting-toast")
        }
      }

      s.test("import: Safari's folder is authorized in the open panel → it imports with no trip to System Settings; a closed panel says so", timeout: 90,
             requires: [.shellDriver, .commandDriver]) { ctx in
        let (_, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let importer = try ctx.unwrap(system.importer, "ImportSystem wired")
        ctx.givingBackEmptyHome(app: try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state"))
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("dew-e2e-safari-\(UUID().uuidString)")
        let safari = home.appendingPathComponent("Library/Safari")
        try fm.createDirectory(at: safari, withIntermediateDirectories: true)
        let plist: [String: Any] = ["WebBookmarkType": "WebBookmarkTypeList", "Children": [
          ["WebBookmarkType": "WebBookmarkTypeList", "Title": "BookmarksBar", "Children": [
            ["WebBookmarkType": "WebBookmarkTypeLeaf", "URLString": "https://e2e-safari-pick.example.com/", "URIDictionary": ["title": "Safari page"]]]]]]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: safari.appendingPathComponent("Bookmarks.plist"))
        let originalLocator = importer.locator
        let originalOpener = importer.openSystemSettings
        let originalAuthorize = importer.authorizeFolder
        var opened: [URL] = []
        var asked: [(folder: URL, prompt: ImportFolderPanel.Prompt)] = []
        // The user's answer in the panel: nil holds the panel open for capture then closes it; true chooses Authorize, and macOS lets Dew in.
        var answer: Bool? = nil
        var resumeAuthorize: CheckedContinuation<Bool, Never>?
        importer.locator = BrowserImportLocator(homeDirectory: home)
        importer.openSystemSettings = { opened.append($0) }
        importer.authorizeFolder = { folder, prompt in
          asked.append((folder, prompt))
          guard let answer else {
            return await withCheckedContinuation { resumeAuthorize = $0 }
          }
          if answer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
          return answer
        }
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: safari.path)
        ctx.onCleanup {
          if let pending = resumeAuthorize { resumeAuthorize = nil; pending.resume(returning: false) }
          try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: safari.path)
          importer.dismiss()
          importer.locator = originalLocator
          importer.openSystemSettings = originalOpener
          importer.authorizeFolder = originalAuthorize
          try? fm.removeItem(at: home)
        }
        try await ctx.step("the panel closed without Authorize: the flow stops and says what to do") {
          importer.presentImport(browser: .safari)
          try await ctx.waitUntil("import modal", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "syncBrowserView" }
          let flow = try ctx.unwrap(importer.currentFlow, "import flow")
          ctx.expectEqual(flow.access, .needsFullDiskAccess, "detected without a prompt")
          flow.selectedTypes = [.bookmarks]
          importer.startImport(flow)
          try await ctx.waitUntil("the panel is up", timeout: 5) { flow.access == .authorizingFolder && resumeAuthorize != nil }
          try await UISuites().windowAtRest(ctx, "Safari authorizing folder settled", in: w)
          ctx.capture(w, "import-safari-authorizing-folder")
          let finishAuthorize = resumeAuthorize
          resumeAuthorize = nil
          finishAuthorize?.resume(returning: false)
          try await ctx.waitUntil("stopped", timeout: 5) { flow.problem != nil }
          ctx.expectEqual(flow.problem?.kind, .folderNotAuthorized, "says the folder wasn't authorized")
          ctx.expectEqual(flow.problem?.settingsPermission, .fullDiskAccess, "offers Full Disk Access instead")
          ctx.expectEqual(asked.map(\.folder.path), [safari.path], "one panel, on ~/Library/Safari (bookmarks need no container)")
          ctx.expect(asked.first?.prompt.line.contains("bookmarks") == true, "the panel says what's in the folder", asked.first?.prompt.line ?? "")
          ctx.expect(asked.first?.prompt.step == nil, "one folder: no step")
          ctx.expect(opened.isEmpty, "System Settings stays shut", "\(opened)")
          try await UISuites().windowAtRest(ctx, "Safari folder-not-authorized settled", in: w)
          ctx.capture(w, "import-safari-folder-not-authorized")
        }
        try await ctx.step("Try again, Authorize: it imports, no System Settings") {
          let flow = try ctx.unwrap(importer.currentFlow, "import flow")
          answer = true
          importer.retryDeclined(flow)
          try await ctx.waitUntil("imported", timeout: 15) { flow.stage == .finished }
          ctx.expectEqual(flow.summary?.bookmarks, 1, "the bookmark")
          ctx.expectEqual(asked.count, 2, "asked once more")
          ctx.expect(opened.isEmpty, "never opened System Settings", "\(opened)")
          ctx.expect(!flow.promptLog.contains(.fullDiskAccess), "no Full Disk Access", "\(flow.promptLog)")
        }
      }

      s.test("import: Safari's panel closes when the import goes; a second folder left private still imports the first's", timeout: 90,
             requires: [.shellDriver, .commandDriver]) { ctx in
        _ = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let importer = try ctx.unwrap(system.importer, "ImportSystem wired")
        ctx.givingBackEmptyHome(app: try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state"))
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("dew-e2e-safari-\(UUID().uuidString)")
        let safari = home.appendingPathComponent("Library/Safari")
        let container = home.appendingPathComponent("Library/Containers/com.apple.Safari")
        try fm.createDirectory(at: safari, withIntermediateDirectories: true)
        try fm.createDirectory(at: container, withIntermediateDirectories: true)
        let plist: [String: Any] = ["WebBookmarkType": "WebBookmarkTypeList", "Children": [
          ["WebBookmarkType": "WebBookmarkTypeList", "Title": "BookmarksBar", "Children": [
            ["WebBookmarkType": "WebBookmarkTypeLeaf", "URLString": "https://e2e-safari-half.example.com/", "URIDictionary": ["title": "Safari page"]]]]]]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: safari.appendingPathComponent("Bookmarks.plist"))
        let originalLocator = importer.locator
        let originalOpener = importer.openSystemSettings
        let originalAuthorize = importer.authorizeFolder
        let originalCancel = importer.cancelFolderPanel
        var opened: [URL] = []
        var asked: [(folder: URL, prompt: ImportFolderPanel.Prompt)] = []
        var cancelled = 0
        // The user's answer per folder: Authorize opens it (macOS lets Dew in); a folder not listed is closed unanswered.
        var authorizes: Set<String> = []
        var holdPanel = false
        var resumeAuthorize: CheckedContinuation<Bool, Never>?
        var authorizeReturned = 0
        importer.locator = BrowserImportLocator(homeDirectory: home)
        importer.openSystemSettings = { opened.append($0) }
        importer.cancelFolderPanel = { cancelled += 1 }
        importer.authorizeFolder = { folder, prompt in
          asked.append((folder, prompt))
          if holdPanel {
            let ok = await withCheckedContinuation { resumeAuthorize = $0 }
            authorizeReturned += 1
            if ok { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
            return ok
          }
          guard authorizes.contains(folder.path) else { return false }
          try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
          return true
        }
        for folder in [safari, container] { try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path) }
        ctx.onCleanup {
          if let pending = resumeAuthorize { resumeAuthorize = nil; pending.resume(returning: false) }
          for folder in [safari, container] { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
          importer.dismiss()
          importer.locator = originalLocator
          importer.openSystemSettings = originalOpener
          importer.authorizeFolder = originalAuthorize
          importer.cancelFolderPanel = originalCancel
          try? fm.removeItem(at: home)
        }
        try await ctx.step("Other browsers while the panel is up closes it, and its late Authorize is dropped") {
          importer.presentImport(browser: .safari)
          try await ctx.waitUntil("import modal", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "syncBrowserView" }
          let flow = try ctx.unwrap(importer.currentFlow, "import flow")
          flow.selectedTypes = [.bookmarks]
          holdPanel = true
          authorizes = [safari.path]
          importer.startImport(flow)
          try await ctx.waitUntil("the panel is up", timeout: 5) { flow.access == .authorizingFolder && resumeAuthorize != nil }
          importer.chooseOtherBrowser(flow)
          ctx.expectEqual(cancelled, 1, "the panel was closed")
          ctx.expect(flow.access != .authorizingFolder, "no longer waiting on the panel", "\(flow.access)")
          let returnsBefore = authorizeReturned
          let lateAuthorize = resumeAuthorize
          resumeAuthorize = nil
          lateAuthorize?.resume(returning: true)
          try await ctx.waitUntil("late Authorize delivered", timeout: 3) { authorizeReturned > returnsBefore }
          let startedLate = await ctx.poll(timeout: 0.4) { flow.summary != nil || flow.stage == .importing }
          ctx.expect(!startedLate, "nothing imported behind the browser list", "\(flow.stage)")
          ctx.expectEqual(asked.count, 1, "one panel")
          importer.dismiss()
          try? fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: safari.path)
        }
        try await ctx.step("another modal in the import's place while the panel is up closes it, and says the import stopped") {
          asked = []
          cancelled = 0
          importer.presentImport(browser: .safari)
          try await ctx.waitUntil("import modal", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "syncBrowserView" }
          let flow = try ctx.unwrap(importer.currentFlow, "import flow")
          flow.selectedTypes = [.bookmarks]
          importer.startImport(flow)
          try await ctx.waitUntil("the panel is up", timeout: 5) { flow.access == .authorizingFolder && resumeAuthorize != nil }
          system.env.modals.present(.favoritePicker)
          // What the import view's onDisappear calls (on a test Mac it didn't run after the swap, nor after a plain
          // dismiss, so the spec doesn't rely on it).
          importer.importViewDidClose(flow)
          try await ctx.waitUntil("the panel was closed", timeout: 5) { cancelled == 1 }
          ctx.expect(flow.access != .authorizingFolder, "no longer waiting on the panel", "\(flow.access)")
          let returnsBefore = authorizeReturned
          let lateAuthorize = resumeAuthorize
          resumeAuthorize = nil
          lateAuthorize?.resume(returning: true)
          try await ctx.waitUntil("late Authorize delivered", timeout: 3) { authorizeReturned > returnsBefore }
          let startedLate = await ctx.poll(timeout: 0.4) { flow.summary != nil || flow.stage == .importing }
          ctx.expect(!startedLate, "nothing imported behind the other modal", "\(flow.stage)")
          system.env.modals.dismiss()
          try? fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: safari.path)
        }
        try await ctx.step("Authorize on ~/Library/Safari, close the container's panel: Continue without imports the bookmarks") {
          asked = []
          holdPanel = false
          authorizes = [safari.path]
          importer.presentImport(browser: .safari)
          try await ctx.waitUntil("import modal", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "syncBrowserView" }
          let flow = try ctx.unwrap(importer.currentFlow, "import flow")
          flow.selectedTypes = [.bookmarks, .session]
          importer.startImport(flow)
          try await ctx.waitUntil("stopped at the second folder", timeout: 10) { flow.problem != nil }
          ctx.expectEqual(asked.map(\.folder.path), [safari.path, container.path], "both folders, in order")
          ctx.expect(asked.first?.prompt.step.map { $0.index == 1 && $0.count == 2 } == true, "says which of two")
          ctx.expect(asked.last?.prompt.line.contains("tabs") == true, "the container is for tabs", asked.last?.prompt.line ?? "")
          ctx.expectEqual(flow.problem?.kind, .folderNotAuthorized, "the second folder wasn't authorized")
          ctx.expectEqual(flow.problem?.kinds, [.session], "only what the second folder holds is left out")
          ctx.expect(flow.problem?.canContinueWithout == true, "offers Continue without")
          importer.finishWithoutDeclined(flow)
          try await ctx.waitUntil("imported", timeout: 15) { flow.stage == .finished }
          ctx.expectEqual(flow.summary?.bookmarks, 1, "the bookmark")
          ctx.expect(opened.isEmpty, "never opened System Settings", "\(opened)")
        }
      }

      s.test("import: Safari's folder authorized but still private → Full Disk Access: its pane opens, the grant is picked up by itself", timeout: 90,
             requires: [.shellDriver, .commandDriver]) { ctx in
        let (_, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let importer = try ctx.unwrap(system.importer, "ImportSystem wired")
        ctx.givingBackEmptyHome(app: try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state"))
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("dew-e2e-safari-\(UUID().uuidString)")
        let safari = home.appendingPathComponent("Library/Safari")
        try fm.createDirectory(at: safari, withIntermediateDirectories: true)
        let plist: [String: Any] = ["WebBookmarkType": "WebBookmarkTypeList", "Children": [
          ["WebBookmarkType": "WebBookmarkTypeList", "Title": "BookmarksBar", "Children": [
            ["WebBookmarkType": "WebBookmarkTypeLeaf", "URLString": "https://e2e-safari.example.com/", "URIDictionary": ["title": "Safari page"]]]]]]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: safari.appendingPathComponent("Bookmarks.plist"))
        let originalLocator = importer.locator
        let originalOpener = importer.openSystemSettings
        let originalAuthorize = importer.authorizeFolder
        var opened: [URL] = []
        var asked: [URL] = []
        importer.locator = BrowserImportLocator(homeDirectory: home)
        importer.openSystemSettings = { opened.append($0) }
        // Authorize chosen, but macOS still keeps the folder private.
        importer.authorizeFolder = { folder, _ in asked.append(folder); return true }
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: safari.path)
        ctx.onCleanup {
          try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: safari.path)
          importer.dismiss()
          importer.locator = originalLocator
          importer.openSystemSettings = originalOpener
          importer.authorizeFolder = originalAuthorize
          try? fm.removeItem(at: home)
        }
        try await ctx.step("no access: the panel, then the pane opens, the flow waits, then picks the grant up") {
          importer.presentImport(browser: .safari)
          try await ctx.waitUntil("import modal", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "syncBrowserView" }
          let flow = try ctx.unwrap(importer.currentFlow, "import flow")
          ctx.expectEqual(flow.access, .needsFullDiskAccess, "detected without a prompt")
          flow.selectedTypes = [.bookmarks]
          ctx.expectEqual(flow.upcomingPrompts, [.fullDiskAccess], "heads-up")
          importer.startImport(flow)
          try await ctx.waitUntil("waiting", timeout: 5) { flow.access == .waitingForFullDiskAccess }
          ctx.expectEqual(asked.map(\.path), [safari.path], "the folder's panel came first")
          ctx.expect(opened.last?.absoluteString.contains("Privacy_AllFiles") == true, "Full Disk Access pane", "\(opened)")
          try await UISuites().windowAtRest(ctx, "Safari Full Disk Access wait settled", in: w)
          ctx.capture(w, "import-safari-waiting-full-disk-access")
          system.env.modals.clickOut(keyboardShortcut: false)
          let dismissed = await ctx.poll(timeout: 0.2) { E2EDrivers.commands?.e2ePresentedModalID != "syncBrowserView" }
          ctx.expect(!dismissed, "a backdrop click keeps the waiting import")
          try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: safari.path)
          try await ctx.waitUntil("picked up and imported", timeout: 15) { flow.stage == .finished }
          ctx.expectEqual(flow.summary?.bookmarks, 1, "the bookmark")
          ctx.expectEqual(opened.count, 1, "opened once")
        }
      }

      s.test("import: Stop says it stopped (never silently)", timeout: 60, requires: [.shellDriver, .commandDriver]) { ctx in
        let (_, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let importer = try ctx.unwrap(system.importer, "ImportSystem wired")
        let home = try FixtureChromeHome.make()
        let originalLocator = importer.locator
        importer.locator = BrowserImportLocator(homeDirectory: home)
        ctx.onCleanup {
          importer.dismiss()
          importer.locator = originalLocator
          try? FileManager.default.removeItem(at: home)
        }
        try await ctx.step("start and stop at once") {
          importer.presentImport(browser: .chrome)
          try await ctx.waitUntil("import modal", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "syncBrowserView" }
          let flow = try ctx.unwrap(importer.currentFlow, "import flow")
          try await ctx.waitUntil("counted", timeout: 10) { !flow.scanning }
          flow.selectedTypes = [.history, .bookmarks]
          importer.startImport(flow)
          importer.cancelImport(flow)
          try await ctx.waitUntil("stopped, said so", timeout: 10) { flow.problem != nil && flow.stage != .importing }
          ctx.expectEqual(flow.problem?.kind, .cancelled, "kind")
          ctx.expectEqual(flow.problem?.message, "Import canceled. Nothing was imported.", "message")
          ctx.expectEqual(E2EDrivers.commands?.e2ePresentedModalID, "syncBrowserView", "shown in the import")
          try await UISuites().windowAtRest(ctx, "import canceled settled", in: w)
          // lint: spelling-ok an E2E capture or suite name, which baselines and briefs look up
          ctx.capture(w, "import-cancelled")
        }
      }

      s.test("import: extensions install by themselves; one asking for more waits for Dew's prompt", timeout: 90,
             requires: [.shellDriver, .commandDriver]) { ctx in
        let (_, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let importer = try ctx.unwrap(system.importer, "ImportSystem wired")
        let extensions = try ctx.unwrap(system.extensions, "extensions")
        let more = ["Read and change all your data on all websites", "Read your browsing history"]
        let ids = ["added", "offhere", "gone", "asks", "offline"].map { $0 + String(repeating: "a", count: 32 - $0.count) }
        let store = E2EScriptedWebStore([ids[2]: .notOnStore, ids[3]: .asksForMore(more), ids[4]: .unreachable])
        importer.webStore = store
        @MainActor func storePages(_ id: String) -> [TabSummary] {
          system.env.context.tabs.filter { $0.url?.host == "chromewebstore.google.com" && $0.url?.path.contains(id) == true }
        }
        ctx.onCleanup {
          importer.webStore = nil
          for id in ids { extensions.model.cancelExpectedInstall(id) }
          for tab in storePages(ids[4]) {
            system.env.context.closeTab(tab.id, source: .commandLine, stackUndo: false, userInitiated: true, canUndo: false)
          }
          importer.dismiss()
          // Its toasts (bottom center) would sit over the next test's window for 2.5 s.
          for id in ["browserImport.done", "browserImport.extensions"] { system.env.context.dismissToast(id: id) }
        }
        let flow = ImportFlow(presetTypes: nil)
        flow.browser = .chrome
        flow.extensions = [
          ImportedExtension(id: ids[0], name: "Tab Notes", manifest: "{}"),
          ImportedExtension(id: ids[1], name: "Reading Ruler", manifest: "{}", isEnabled: false),
          ImportedExtension(id: ids[2], name: "Old Helper", manifest: "{}"),
          ImportedExtension(id: ids[3], name: "Page Marker", manifest: "{}"),
          ImportedExtension(id: ids[4], name: "Color Picker", manifest: "{}"),
        ]
        var summary = BrowserImportSummary(browser: .chrome)
        summary.extensions = flow.extensions
        summary.succeeded = [.extensions]
        flow.summary = summary
        try await ctx.step("they install one by one, behind All moved in") {
          importer.installExtensions(flow)
          flow.stage = .finished
          importer.show(flow)
          let installer = try ctx.unwrap(flow.installer, "installing")
          _ = try await ctx.visibleControl("import.item.extensions", in: w, "the Extensions row", timeout: 5)
          try await ctx.waitUntil("the first one adding", timeout: 5) { installer.items.first?.state == .adding }
          ctx.capture(w, "import-extensions-adding")
          try await ctx.waitUntil("all tried", timeout: 20) { installer.handledCount == installer.total }
          ctx.expectEqual(installer.items.map(\.state), [.added, .added, .notOnStore, .needsApproval(more), .storePage], "states")
          ctx.expectEqual(installer.shown.map(\.ext.name), ["Tab Notes", "Reading Ruler", "Page Marker", "Color Picker"],
                          "the one not on the store has no row")
          ctx.expectEqual(installer.total, 4, "nor is it counted")
          ctx.expectEqual(store.installed, [ids[0], ids[1]], "the two installed so far, the one asking for more not yet")
          ctx.expectEqual(storePages(ids[4]).count, 1, "the store unreachable: its page, as before")
          ctx.expect(storePages(ids[2]).isEmpty && storePages(ids[3]).isEmpty, "no page for the others")
          ctx.expectEqual(extensions.pendingPrompt == nil, true, "nothing asked while All moved in is up")
          try await UISuites().windowAtRest(ctx, "import extensions list settled", in: w)
          ctx.capture(w, "import-extensions-list")
        }
        try await ctx.step("Done: Dew's prompt asks about the one asking for more; Allow installs it") {
          let installer = try ctx.unwrap(flow.installer, "installing")
          importer.finishImport(flow)
          try await ctx.waitUntil("Dew's prompt", timeout: 5) { extensions.pendingPrompt != nil }
          let request = try ctx.unwrap(extensions.pendingPrompt, "the prompt")
          ctx.expectEqual(request.extensionName, "Page Marker", "for that extension")
          ctx.expectEqual(request.lines, more, "listing what's new, in Chrome's words")
          _ = try await ctx.visibleControl("extension.requestPrompt", in: w, "the prompt", timeout: 5)
          ctx.capture(w, "import-extensions-asks-for-more")
          // Intentional real-timer wait: ExtensionsSystem.answerExtensionPrompt ignores Allow within max(0.5, NSEvent.doubleClickInterval).
          await ctx.sleep(max(0.5, NSEvent.doubleClickInterval) + 0.1)
          extensions.answerExtensionPrompt(allow: true)
          try await ctx.waitUntil("installed with the current version", timeout: 10) { installer.isFinished }
          ctx.expectEqual(installer.items[3].state, .added, "added")
          ctx.expectEqual(store.installedWith[ids[3]], "current:\(ids[3])", "with the store's current manifest")
          ctx.expectEqual(installer.notAdded.map(\.ext.name), ["Color Picker"], "what didn't come (the one not on the store unnamed)")
          ctx.expectEqual(ImportSystem.notAddedText(installer.notAdded), "Opened in the Chrome Web Store: Color Picker.", "the toast says so")
        }
      }

      s.test("import: extensions left when Dew quit install at the next launch, with the end toast; another account's are dropped",
             timeout: 60, requires: [.shellDriver, .commandDriver]) { ctx in
        _ = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let importer = try ctx.unwrap(system.importer, "ImportSystem wired")
        let extensions = try ctx.unwrap(system.extensions, "extensions")
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app")
        let ids = ["resumeon", "resumeoff"].map { $0 + String(repeating: "b", count: 32 - $0.count) }
        let store = E2EScriptedWebStore()
        importer.webStore = store
        let setupWasShowing = importer.setupIsShowing
        ctx.onCleanup {
          importer.webStore = nil
          importer.setupIsShowing = setupWasShowing
          PendingExtensionInstalls.clear(in: importer.defaults)
          for id in ids { extensions.model.cancelExpectedInstall(id) }
          system.env.context.dismissToast(id: "browserImport.extensions")
        }
        func record(account: String, date: Date = Date()) -> PendingExtensionInstalls {
          PendingExtensionInstalls(account: account, items: [
            .init(id: ids[0], name: "Tab Notes", iconPath: nil, manifest: "{}", isEnabled: true, defaultPick: false),
            .init(id: ids[1], name: "Reading Ruler", iconPath: nil, manifest: "{}", isEnabled: false, defaultPick: false),
          ], date: date)
        }
        try await ctx.step("another account's record: dropped, nothing installs") {
          PendingExtensionInstalls.clear(in: importer.defaults)
          let other = record(account: importer.accountKey + "-another")
          importer.defaults.set(try JSONEncoder().encode(other), forKey: PendingExtensionInstalls.key)
          importer.resumeExtensionInstalls()
          ctx.expect(importer.resumedInstaller == nil, "not resumed")
          ctx.expect(PendingExtensionInstalls.load(from: importer.defaults) == nil, "the record is dropped")
          let installedAny = await ctx.poll(timeout: 0.6) { !store.installed.isEmpty }
          ctx.expect(!installedAny, "nothing installed", "\(store.installed)")
        }
        try await ctx.step("this account's, a week old: dropped") {
          let old = record(account: importer.accountKey, date: Date().addingTimeInterval(-8 * 86_400))
          importer.defaults.set(try JSONEncoder().encode(old), forKey: PendingExtensionInstalls.key)
          importer.resumeExtensionInstalls()
          ctx.expect(importer.resumedInstaller == nil, "not resumed")
          ctx.expect(PendingExtensionInstalls.load(from: importer.defaults) == nil, "the record is dropped")
        }
        try await ctx.step("this account's: they install behind the setup, each landing as it would have; the toast waits for it") {
          importer.setupIsShowing = { true }
          importer.defaults.set(try JSONEncoder().encode(record(account: importer.accountKey)), forKey: PendingExtensionInstalls.key)
          importer.resumeExtensionInstalls()
          let installer = try ctx.unwrap(importer.resumedInstaller, "resumed")
          ctx.expectEqual(installer.items.map(\.landsOn), [true, false], "on, and off as in the other browser")
          try await ctx.waitUntil("both tried", timeout: 10) { installer.isFinished }
          let toastDuringSetup = await ctx.poll(timeout: 1.5) { app.toasts.visibleToasts.contains { $0.id == "browserImport.extensions" } }
          ctx.expect(!toastDuringSetup, "no toast over the setup")
          importer.setupIsShowing = { false }
          try await ctx.waitUntil("the toast once the setup is done", timeout: 5) {
            app.toasts.visibleToasts.contains { $0.id == "browserImport.extensions" }
          }
          ctx.expectEqual(store.installed, ids, "installed in turn")
          ctx.expect(PendingExtensionInstalls.load(from: importer.defaults) == nil, "the record is dropped once done")
          ctx.expect(importer.resumedInstaller == nil, "let go")
          let toast = app.toasts.visibleToasts.first { $0.id == "browserImport.extensions" }
          ctx.expectEqual(toast?.title, "Added 2 extensions", "the import's end toast")
        }
      }

      s.test("import: Arc and Zen land one to one (spaces, pinned, favorites → applets, folders, splits)", timeout: 90,
             requires: [.shellDriver, .commandDriver]) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let importer = try ctx.unwrap(system.importer, "ImportSystem wired")
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app")
        let home = try FixtureSidebarHomes.make()
        let originalLocator = importer.locator
        let favoritesBefore = app.library.favorites(in: .shared)
        ctx.givingBackEmptyHome(app: app)
        importer.locator = BrowserImportLocator(homeDirectory: home)
        ctx.onCleanup {
          for favorite in app.library.favorites(in: .shared) where !favoritesBefore.contains(where: { $0 === favorite }) { app.library.removeFavorite(favorite) }
          importer.dismiss()
          importer.locator = originalLocator
          try? FileManager.default.removeItem(at: home)
        }
        for browser in [ImportBrowser.arc, .zen] {
          try await ctx.step("import \(browser.displayName)'s sidebar") {
            let free = app.library.favoritePlacesLeft(in: .shared)
            importer.presentImport(browser: browser)
            try await ctx.waitUntil("import modal", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "syncBrowserView" }
            let flow = try ctx.unwrap(importer.currentFlow, "import flow")
            try await ctx.waitUntil("counted", timeout: 10) { !flow.scanning && flow.scan != nil }
            ctx.expectEqual(flow.scan?.summary, browser == .arc ? "1 space · 2 pinned · 2 favorites" : "1 space · 2 pinned · 2 essentials", "summary")
            try await UISuites().windowAtRest(ctx, "\(browser.displayName) import confirm settled", in: w)
            ctx.capture(w, "import-\(browser.rawValue)-confirm")
            flow.selectedTypes = [.session]
            importer.startImport(flow)
            try await ctx.waitUntil("done", timeout: 20) { flow.stage == .finished }
            importer.finishImport(flow)
            try await ctx.waitUntil("closed", timeout: 5) { system.env.modals.modal == nil }
            let summary = try ctx.unwrap(flow.summary, "summary")
            ctx.expectEqual(summary.workspaces, 1, "the space → a workspace")
            ctx.expectEqual(summary.pinnedPages, 2 + max(0, 2 - free), "pinned → locked pages (+ favorites past the applet places)")
            ctx.expectEqual(summary.favorites, min(2, free), "favorites → applets")
            let title = browser == .arc ? "Arc Work" : "Zen Work"
            let workspace = try ctx.unwrap(app.library.workspaces.first { $0.title == title }, "\(title) workspace")
            ctx.expectEqual(workspace.icon, "💼", "the space's icon")
            ctx.expect(workspace.folders.contains { $0.name == "Projects" && $0.dividers.map(\.name) == ["Archive"] }, "folder + divider",
                       "\(workspace.folders.map(\.name))")
            ctx.expectEqual(workspace.tabs.filter(\.displayInSideView).count, 1, "the split's second page to the side")
            await d.e2eSelectWorkspace(id: workspace.id.uuidString)
            try await UISuites().windowAtRest(ctx, "\(browser.displayName) imported sidebar settled", in: w)
            ctx.capture(w, "import-\(browser.rawValue)-sidebar")
          }
        }
      }

      Self.keyboardTests(s)
      Self.numberShortcutTests(s)
      Self.keyboardLayoutTests(s)
      Self.inlineMenuTests(s)
      Self.commandBarFieldTests(s)
      Self.commandBarKeptCardTests(s)
      Self.commandBarDogfoodTests(s)
      Self.commandBarKeysTests(s)
      Self.lazySearchLayoutTests(s)
      Self.commandBarOpenIndexesTests(s)
      Self.commandBarCloseTests(s)

      // Visual evidence for the command bar itself: backdrop over a live page, rows, favicons, the Magic accent of the
      // highlighted row.
      s.test("command bar: Lazy Search over a page, typed results with favicons (captures)", timeout: 60, requires: web) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
        await c.e2eSeedHistory(count: 300)
        let url = try ctx.fixture("/passwords/login.html")
        let tabID = await d.e2eCreateTab(url: url, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
        try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
        if let browser = d.e2eBrowser(tabID: tabID) {
          _ = try? await ctx.waitForJS(browser, "window.__ready === true", timeout: 5)
        }
        try await UISuites().windowAtRest(ctx, "page settled", in: w)

        try await ctx.step("Space opens the command bar") {
          if ctx.canUseRealInput(w), let bounds = w.contentView?.bounds {
            await E2EInput.click(at: NSPoint(x: bounds.midX, y: bounds.height * 0.25), in: w)
            await E2EInput.press(.space, in: w)
          } else {
            system.env.presentLazySearch()
          }
          try await ctx.waitUntil("command bar open", timeout: 3) { c.e2eIsCommandBarOpen }
          try await ctx.waitUntil("default sections shown", timeout: 5) { !c.e2eCommandBarResults().isEmpty }
          try await UISuites().windowAtRest(ctx, "command bar open settled", in: w)
          ctx.capture(w, "command-bar-open")
        }

        try await ctx.step("typed query: ranked results, favicons") {
          let query = "github pull"
          if ctx.canUseRealInput(w) {
            await E2EInput.type(query, in: w)
          } else {
            system.currentLazySearchModel?.searchText = query
          }
          try await ctx.waitUntil("results for the query", timeout: 3) { c.e2eCommandBarText == query && !c.e2eCommandBarResults().isEmpty }
          try await ctx.waitUntil("history rows match the query", timeout: 5) {
            c.e2eCommandBarResults().contains { $0.title.lowercased().contains("github") }
          }
          // Bounded wait for GitHub's favicon (network or disk cache) and its Magic accent color before capture.
          _ = await ctx.poll(timeout: 2) {
            FaviconLoader.shared.rowImage(engineImage: nil, faviconURL: nil, pageURL: URL(string: "https://github.com/"), isPrivate: false) != nil
          }
          try await UISuites().windowAtRest(ctx, "command bar typed settled", in: w)
          ctx.capture(w, "command-bar-typed")
        }

        if ctx.canUseRealInput(w) { await E2EInput.press(.escape, in: w) } else { system.env.modals.dismiss() }
        try await ctx.waitUntil("Esc closes the command bar", timeout: 3) { !c.e2eIsCommandBarOpen }
        await d.e2eCloseTab(id: tabID)
      }

      // The bug this guards: ⌘⏎ on a page's row went to the page, in its workspace, instead of duplicating it.
      s.test("command bar: ⌘⏎ on a page of another workspace opens a copy of it here; ⏎ alone goes to the page",
             timeout: 60, requires: [.shellDriver, .commandDriver, .fixtures, .foreground]) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let there = try await ctx.workspace(d, "Duplicate there", tree: [("1", [])])
        let source = try ctx.unwrap(there.byName["1"].flatMap(UUID.init(uuidString:)).flatMap(app.library.tab(withID:)), "the page")
        let name = "E2E duplicate \(Int.random(in: 10_000...99_999))"
        source.overriddenTitle = name
        let here = try await ctx.workspace(d, "Duplicate here", tree: [("2", []), ("3", [])])
        let shown = try ctx.unwrap(here.byName["2"], "2")
        await d.e2eSelectTab(id: shown)
        try await ctx.waitUntil("2 shown", timeout: 10) { ctx.isDisplayed(d, w, shown) }

        @MainActor func choosePage(command: Bool) async throws {
          system.env.presentLazySearch()
          try await ctx.waitUntil("Lazy Search open", timeout: 3) { system.currentLazySearchModel != nil }
          let model = try ctx.unwrap(system.currentLazySearchModel, "Lazy Search")
          model.searchText = name
          model.highlightedIndex = try ctx.unwrap(model.flatOptions.firstIndex { $0.id.hasSuffix("tab:\(source.id.uuidString)") }, "the page's row")
          try await ctx.waitUntil("the bar's field focused", timeout: 3) {
            w.firstResponder.map(CommandBarFieldRegistry.isCommandBarFieldEditor) == true
          }
          try await UISuites().windowAtRest(ctx, "Lazy Search settled", in: w)
          if ctx.canUseRealInput(w) {
            await E2EInput.press(.returnKey, modifiers: command ? .command : [], in: w)
          } else {
            // No key window, so a posted key never reaches the field: ⌘ is posted (the keyboard monitor tracks it) and a
            // plain ⏎ goes to the window, whose first responder is the bar's field (its ⌘⏎ branch reads
            // `NSApp.currentEvent`, which a key handed to the window isn't).
            ctx.log("app not frontmost: ⏎ handed to the window, ⌘ through the keyboard monitor")
            if command, let e = E2EInput.flagsChanged(.command, keyCode: UInt16(kVK_Command), in: w) { E2EInput.dispatch(e) }
            try await ctx.waitUntil("⌘ held", timeout: 2) { system.env.keyboard.currentModifiers.contains(.command) == command }
            if let e = E2EInput.keyEvent(.keyDown, key: .returnKey, modifiers: [], in: w) { w.sendEvent(e) }
            if let e = E2EInput.keyEvent(.keyUp, key: .returnKey, modifiers: [], in: w) { w.sendEvent(e) }
            if command, let e = E2EInput.flagsChanged([], keyCode: UInt16(kVK_Command), in: w) { E2EInput.dispatch(e) }
          }
          try await ctx.waitUntil("Lazy Search closed", timeout: 3) { system.currentLazySearchModel == nil }
        }

        try await ctx.step("⌘⏎: a copy, opened here after the shown page") {
          try await choosePage(command: true)
          try await ctx.waitUntil("a copy is shown", timeout: 5) {
            app.currentWorkspace?.primaryTab.map { $0 !== source && $0.url == source.url } == true
          }
          let copy = try ctx.unwrap(app.currentWorkspace?.primaryTab, "the copy")
          ctx.expectEqual(d.e2eCurrentWorkspaceID(), here.ws, "still in this workspace (not taken to the page's)")
          ctx.expectEqual(copy.overriddenTitle, "\(name) copy", "a renamed page's copy is '… copy'")
          var expected = here.order
          expected.insert(copy.id.uuidString, at: (expected.firstIndex(of: shown) ?? -1) + 1)
          ctx.expectEqual(ctx.order(d, here.ws), expected, "after the page that was shown")
          ctx.expectEqual(ctx.order(d, there.ws), [source.id.uuidString], "the page stays in its workspace")
          try await ctx.waitUntil("the copy on screen", timeout: 10) { ctx.isDisplayed(d, w, copy.id.uuidString) }
        }

        try await ctx.step("⏎ alone: goes to the page, in its workspace") {
          try await choosePage(command: false)
          try await ctx.waitUntil("its workspace", timeout: 5) { d.e2eCurrentWorkspaceID() == there.ws }
          ctx.expect(app.currentWorkspace?.primaryTab === source, "the page itself")
          ctx.expectEqual(ctx.order(d, there.ws), [source.id.uuidString], "no copy")
        }
      }
    }]
  }
}

/// How many times an import flow went into `.importing` while it watched, each read once the write is done.
@MainActor
private final class ImportStarts {
  private let flow: ImportFlow
  private(set) var count = 0
  private var stopped = false

  init(_ flow: ImportFlow) {
    self.flow = flow
    watch()
  }

  func stop() { stopped = true }

  private func watch() {
    withObservationTracking { _ = flow.stage } onChange: { [weak self] in
      // Inside the write, before the value changes.
      Task { @MainActor in self?.wrote() }
    }
  }

  private func wrote() {
    guard !stopped else { return }
    if flow.stage == .importing { count += 1 }
    watch()
  }
}

/// Every side panel `ExtensionSidePanels` shows while it watches, each read once the write that showed it is done.
@MainActor
private final class ShownSidePanels {
  private let panels: ExtensionSidePanels
  private var seen: [ObjectIdentifier] = []
  private var stopped = false

  init(_ panels: ExtensionSidePanels) {
    self.panels = panels
    watch()
  }

  var count: Int { seen.count }
  func included(_ session: ExtensionSidePanels.Session) -> Bool { seen.contains(ObjectIdentifier(session)) }
  func stop() { stopped = true }

  private func watch() {
    withObservationTracking { _ = panels.shown } onChange: { [weak self] in
      // Inside the write, before the value changes.
      Task { @MainActor in self?.wrote() }
    }
  }

  private func wrote() {
    guard !stopped else { return }
    if let session = panels.shown, !included(session) { seen.append(ObjectIdentifier(session)) }
    watch()
  }
}

/// A fixture page on patch 0026's native path (`E2EContext.nativeFormSignalPage`): its browser, tab and the password
/// script messages it sent.
@MainActor
final class NativeFormSignalPage {
  let browser: any BrowserHandle
  let window: NSWindow
  let tab: UUID
  let system: CommandSystem
  let passwords: PasswordsSystem
  var messages: [(type: String, mainFrame: Bool, token: String)] = []

  init(browser: any BrowserHandle, window: NSWindow, tab: UUID, system: CommandSystem, passwords: PasswordsSystem) {
    self.browser = browser
    self.window = window
    self.tab = tab
    self.system = system
    self.passwords = passwords
  }

  func saw(_ type: String, mainFrame: Bool? = nil, token: String? = nil) -> Bool {
    messages.contains {
      $0.type == type
        && (mainFrame == nil || $0.mainFrame == mainFrame)
        && (token == nil || $0.token == token)
    }
  }

  func lastToken(_ type: String, mainFrame: Bool? = nil) -> String? {
    messages.last { $0.type == type && (mainFrame == nil || $0.mainFrame == mainFrame) && !$0.token.isEmpty }?.token
  }

  /// After the field detector's own look at DOMContentLoaded (a timer it queues there): a field added from now on is
  /// found only through the engine's wakes, K1 or a click.
  func settled(_ ctx: E2EContext) async throws {
    try await ctx.waitForJS(browser, "window.__settled === true", timeout: 5)
  }

  /// The engine's wakes the page's field detector has had (`__dewFields.stats().engineWakes`), -1 if unreadable.
  func engineWakes(_ ctx: E2EContext) async throws -> Int {
    try await ctx.js(browser, "window.__dewFields.stats().engineWakes").int ?? -1
  }

}

@MainActor
private final class NativeFormScriptRecorderBox {
  var buffered: [(tabID: UUID, type: String, mainFrame: Bool, token: String)] = []
  weak var page: NativeFormSignalPage?
}

extension E2EContext {
  /// Opens `passwords/native-signal.html` with `query` in a new page, Dew Keychain the password manager, and checks
  /// that patch 0026's native path is on there: the engine exports the signal (`debugInfo`), the renderer told the page
  /// (`window.dew.nativeFormSignal`), the field detector runs on it, and the engine's own wake (the one after
  /// DOMContentLoaded) reached it. An engine without 0026, or a run with DEW_ENGINE_NO_NATIVE_FORM_SIGNAL=1, is
  /// ENV-blocked; an engine with it whose page isn't on the native path fails.
  /// Under 0026 v2's narrow mode a page with no field at load (`todo`, `loose`, `late`, `frame`) gets no wake there by
  /// design: the renderer's report naming the narrow mode stands in for that wake. The others still need it.
  func nativeFormSignalPage(_ query: [String: String]) async throws -> NativeFormSignalPage {
    let (d, w, _) = try await commandTrackShell()
    let info = DewEngineBootstrap.diagnostics(engine)
    guard info["nativeFormSignal"] as? Bool == true else {
      try envBlocked("engine without Chromium patch 0026 (no dew_native_form_signal_v1 export): the native form signal can't be tested here")
    }
    if info["nativeFormSignalOff"] as? Bool == true {
      try envBlocked("DEW_ENGINE_NO_NATIVE_FORM_SIGNAL=1: this run keeps design B's observers on a 0026 engine")
    }
    let system = try unwrap(E2ECommandDriver.system, "command system")
    let passwords = try unwrap(system.passwords, "PasswordsSystem wired")
    try require(PasswordsSystem.usesTestStore, "E2E uses the in-memory password store (never the Keychain)")
    if let extensions = system.extensions, extensions.currentPasswordManager != ExtensionDefaults.builtIn {
      log("the profile's default password manager is an extension: Dew Keychain for this test")
      extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
    }
    try await waitUntil("Dew is the default password manager", timeout: 3) { passwords.controller.isActive }

    // Attach the script-message recorder BEFORE creating the tab so an early `fields` report during load is never missed.
    let app = try unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let forward = app.runtime.onScriptMessage
    let recorderBox = NativeFormScriptRecorderBox()
    app.runtime.onScriptMessage = { name, body, origin, isMainFrame, id in
      if name == PasswordsPageScript.messageName,
         let object = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] {
        let entry = (object["type"] as? String ?? "?", isMainFrame, object["token"] as? String ?? "")
        if let page = recorderBox.page {
          if id == page.tab { page.messages.append(entry) }
        } else {
          recorderBox.buffered.append((id, entry.0, entry.1, entry.2))
        }
      }
      forward?(name, body, origin, isMainFrame, id)
    }
    onCleanup { app.runtime.onScriptMessage = forward }

    let url = try fixture("/passwords/native-signal.html", query)
    let tabID = await d.e2eCreateTab(url: url, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
    let tab = try unwrap(UUID(uuidString: tabID), "tab id")
    onCleanup { await d.e2eCloseTab(id: tabID) }
    try await waitUntil("native-signal fixture displayed", timeout: 10) { isDisplayed(d, w, tabID) }
    let browser = try unwrap(d.e2eBrowser(tabID: tabID), "page browser")
    let page = NativeFormSignalPage(browser: browser, window: w, tab: tab, system: system, passwords: passwords)
    for item in recorderBox.buffered where item.tabID == tab {
      page.messages.append((item.type, item.mainFrame, item.token))
    }
    recorderBox.buffered.removeAll()
    recorderBox.page = page

    try await waitForJS(browser, "window.__ready === true", timeout: 15)
    let probe = "JSON.stringify({flag: window.dew ? String(window.dew.nativeFormSignal) : 'no window.dew', stats: window.__dewFields ? window.__dewFields.stats() : null})"
    let narrow = Self.formSignalV2(info)
    let noFieldAtLoad = narrow && ["todo", "loose", "late", "frame"].contains(query["case"] ?? "late")
    let active = await poll(timeout: 5) {
      let wake = noFieldAtLoad ? "" : " && window.__dewFields.stats().engineWakes > 0"
      guard (try? await self.js(browser, "!!(window.dew && window.dew.nativeFormSignal === 1 && window.__dewFields && window.__dewFields.stats().native\(wake))"))?.truthy == true else {
        return false
      }
      return !narrow || (DewEngineBootstrap.diagnostics(browser)["nativeFormSignalRenderer"] as? String ?? "").contains("signal v2 narrow")
    }
    let inPage = (try? await js(browser, probe))?.string ?? "?"
    // The renderer's own report says which link broke: the export's lookup, the engine's answer, or the switch.
    let renderer = DewEngineBootstrap.diagnostics(browser)["nativeFormSignalRenderer"] as? String ?? "?"
    let state = "page \(inPage); renderer: \(renderer.isEmpty ? "no report" : renderer)"
    log("native form signal in the page (\(narrow ? "0026 v2 narrow" : "v1")): \(state)")
    try require(active, noFieldAtLoad ? "the native path is on in the page (renderer flag, detector on it, the renderer on v2's narrow mode)"
                                      : "the native path is on in the page (renderer flag, detector on it, an engine wake received)", state)
    return page
  }

  /// This run uses 0026 v2's narrow mode (or 0040 v3 / 0051 v4 narrow modes): the engine exports
  /// dew_native_form_signal_v2 (the helper switches it on by name), and DEW_ENGINE_FORM_SIGNAL isn't v1.
  static func formSignalV2(_ info: [String: Any]) -> Bool {
    guard info["nativeFormSignalV2"] as? Bool == true,
          let mode = info["formSignal"] as? String else { return false }
    return mode == "v2" || mode == "v3" || mode == "v4"
  }
}

extension E2EContext {
  /// Like `shell()`, but reports whether the app could be brought to the front instead of stopping when it can't.
  /// Also snapshots the app state these suites touch and restores it when the test ends (`CommandTrackState`).
  func commandTrackShell() async throws -> (any E2EShellDriving, NSWindow, Bool) {
    guard let d = E2EDrivers.shell else { try skip("E2EShellDriving not registered") }
    await d.e2eWaitUntilReady()
    let w = try unwrap(d.e2eMainWindow, "main window")
    if let app = (NSApp.delegate as? AppDelegate)?.appState, let system = E2ECommandDriver.system {
      let state = CommandTrackState.capture(app: app, system: system, shell: d)
      onCleanup { await state.restore(self, shell: d) }
    }
    let foreground = (try? await env.ensureForeground(w)) != nil
    if !foreground { log("app not frontmost (\(env.frontmostAppDescription)): programmatic fallbacks for clicks / keys") }
    return (d, w, foreground)
  }

  /// An import that brings workspaces deletes an empty "Home" (`ImportSystem.replaceEmptyStarterWorkspace`). A test calls
  /// this before such an import to declare that one deletion: it puts that Home back before `CommandTrackState`'s restore
  /// (cleanups run last registered first). Any other workspace a test deletes, a Home with pages included, still fails
  /// the restore's "no workspace left behind". The deletion also drops link rules and "open in" preferences pointing at
  /// that Home, which aren't put back, so the test fails if there are any.
  @discardableResult
  func givingBackEmptyHome(app: AppState) -> Workspace? {
    let library = app.library
    guard let home = library.regularVisibleWorkspaces.first(where: { $0.title == "Home" && $0.icon == "🏠" && $0.tabs.isEmpty && $0.folders.isEmpty }),
          let index = library.workspaces.firstIndex(of: home) else { return nil }
    let openIn = PagePreference.OpenInWorkspace.workspace(workspaceId: home.id.uuidString)
    expect(!library.linkRules.contains { $0.workspaceID == home.id }, "no link rule points at the empty Home")
    expect(!(library.pagePreferencesArray + [library.defaultPagePreference]).contains { $0.openInWorkspace == openIn },
           "no \"open in\" preference points at the empty Home")
    onCleanup {
      if !library.workspaces.contains(home) { library.insertIntoWorkspaces(home, at: index) }
    }
    return home
  }

  /// Real input needs the app active with `w` key right now (someone may be using the Mac: no per-step guard).
  func canUseRealInput(_ w: NSWindow) -> Bool {
    let ok = NSApp.isActive && w.isKeyWindow
    if !ok { log("app not frontmost (\(env.frontmostAppDescription)): programmatic fallback") }
    return ok
  }

  /// Center of a page element in window coordinates (Dew page views: CSS px → points with the page zoom).
  func pagePoint(_ selector: String, in handle: any BrowserHandle) async throws -> NSPoint {
    let r = try await js(handle, "(function(){ var e = document.querySelector(\(jsString(selector))); if (!e) return null; var b = e.getBoundingClientRect(); return {cx: b.left + b.width / 2, cy: b.top + b.height / 2}; })()")
    guard let cx = r["cx"].double, let cy = r["cy"].double else { try fail("element \(selector) not found") }
    let zoom = pow(1.2, handle.state.zoomLevel)
    let v = handle.view
    return v.convert(NSPoint(x: cx * zoom, y: v.isFlipped ? cy * zoom : v.bounds.height - cy * zoom), to: nil)
  }
}

/// A fake home with an Arc sidebar and a Zen profile, each: one space "… Work" 💼 with a folder "Projects" (a
/// sub-folder "Archive" in it) of two pinned pages, a split of two pages, and two favorites / essentials.
enum FixtureSidebarHomes {
  static func make() throws -> URL {
    let fm = FileManager.default
    let home = fm.temporaryDirectory.appendingPathComponent("dew-e2e-sidebar-\(UUID().uuidString)")
    // Arc
    let arcData = home.appendingPathComponent("Library/Application Support/Arc/User Data/Default")
    try fm.createDirectory(at: arcData, withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: ["profile": [:] as [String: Any]]).write(to: arcData.appendingPathComponent("Preferences"))
    func tab(_ id: String, _ url: String, _ title: String) -> [String: Any] {
      ["id": id, "childrenIds": [] as [String], "data": ["tab": ["savedTitle": title, "savedURL": url]]]
    }
    let items: [Any] = [
      "fav", ["id": "fav", "childrenIds": ["f1", "f2"], "data": ["itemContainer": [:] as [String: Any]]],
      "f1", tab("f1", "https://e2e-arc-mail.example.com/", "Mail"), "f2", tab("f2", "https://e2e-arc-cal.example.com/", "Calendar"),
      "pin", ["id": "pin", "childrenIds": ["folder"], "data": ["itemContainer": [:] as [String: Any]]],
      "folder", ["id": "folder", "title": "Projects", "childrenIds": ["p1", "sub"], "data": ["list": [:] as [String: Any]]],
      "p1", tab("p1", "https://e2e-arc-docs.example.com/roadmap", "Roadmap"),
      "sub", ["id": "sub", "title": "Archive", "childrenIds": ["p2"], "data": ["list": [:] as [String: Any]]],
      "p2", tab("p2", "https://e2e-arc-docs.example.com/old", "Old"),
      "unpin", ["id": "unpin", "childrenIds": ["split"], "data": ["itemContainer": [:] as [String: Any]]],
      "split", ["id": "split", "childrenIds": ["s1", "s2"], "data": ["splitView": [:] as [String: Any]]],
      "s1", tab("s1", "https://e2e-arc-left.example.com/", "Left"), "s2", tab("s2", "https://e2e-arc-right.example.com/", "Right"),
    ]
    let spaces: [Any] = ["space", ["id": "space", "title": "Arc Work", "customInfo": ["iconType": ["emoji_v2": "💼"]],
                                   "profile": ["default": [:] as [String: Any]], "containerIDs": ["pinned", "pin", "unpinned", "unpin"]]]
    try JSONSerialization.data(withJSONObject: ["sidebar": ["containers": [
      ["global": [:] as [String: Any]], ["items": items, "spaces": spaces, "topAppsContainerIDs": [["default": [:] as [String: Any]], "fav"]],
    ]]]).write(to: home.appendingPathComponent("Library/Application Support/Arc/StorableSidebar.json"))

    // Zen
    let zenRoot = home.appendingPathComponent("Library/Application Support/zen")
    let zenProfile = zenRoot.appendingPathComponent("Profiles/e2e.Default (release)")
    try fm.createDirectory(at: zenProfile, withIntermediateDirectories: true)
    try Data("[Profile0]\nName=Default (release)\nIsRelative=1\nPath=Profiles/e2e.Default (release)\nDefault=1\n".utf8)
      .write(to: zenRoot.appendingPathComponent("profiles.ini"))
    try Data().write(to: zenProfile.appendingPathComponent("places.sqlite"))
    func zenTab(_ id: String, _ url: String, _ title: String, pinned: Bool = false, essential: Bool = false, group: String? = nil) -> [String: Any] {
      var tab: [String: Any] = ["entries": [["url": url, "title": title]], "index": 1, "zenSyncId": id, "pinned": pinned || essential,
                                "zenEssential": essential, "zenWorkspace": "{w}"]
      if let group { tab["groupId"] = group }
      return tab
    }
    let sidebar: [String: Any] = [
      "spaces": [["uuid": "{w}", "name": "Zen Work", "icon": "💼", "position": 1]],
      "tabs": [zenTab("e1", "https://e2e-zen-mail.example.com/", "Mail", essential: true),
               zenTab("e2", "https://e2e-zen-cal.example.com/", "Calendar", essential: true),
               zenTab("p1", "https://e2e-zen-docs.example.com/roadmap", "Roadmap", pinned: true, group: "f1"),
               zenTab("p2", "https://e2e-zen-docs.example.com/old", "Old", pinned: true, group: "f2"),
               zenTab("u1", "https://e2e-zen-left.example.com/", "Left", group: "split"),
               zenTab("u2", "https://e2e-zen-right.example.com/", "Right", group: "split")],
      "folders": [["id": "f1", "name": "Projects"], ["id": "f2", "name": "Archive", "parentId": "f1"]],
      "splitViewData": [["groupId": "split", "tabs": ["u1", "u2"]]],
    ]
    try MozLz4.encode(try JSONSerialization.data(withJSONObject: sidebar)).write(to: zenProfile.appendingPathComponent("zen-sessions.jsonlz4"))
    return home
  }
}

/// A page of the strong-password spec: its tab and browser.
@MainActor private struct StrongPasswordPage {
  let tab: UUID
  let browser: any BrowserHandle
}
