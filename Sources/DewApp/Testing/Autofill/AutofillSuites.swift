#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import LocalAuthentication
import LocalAuthenticationEmbeddedUI

/// Address and card autofill end to end in the real app with the real engine (`scripts/run-e2e.sh "autofill*"`): fixture
/// checkout and payment pages, the "Save address?" / "Save card?" prompts, the suggestions under a field, the fills
/// (a card's after an authentication), "Update address?", the cards modal, Settings › Passwords & AutoFill ›
/// Addresses and Cards, and the gating on the default password manager. Runs in background mode: fields are clicked
/// with posted mouse events (the list opens only after the person's click; a field the page focuses by itself opens
/// nothing), keys an agent sends through DevTools (`dew key`) pick nothing, the list's keys are key-down events handed
/// to the page's engine delegate (the path a real press takes after the engine), and card rows are chosen through the
/// call a click makes. One test needs the app in front: real ↓ ⏎ presses, taken by the list in the app's key monitor
/// before the page. Screens are attached as PNGs.
final class AutofillSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("autofill") { s in
      s.summary = "Addresses: save prompt, suggestions, fill, update prompt, Settings tab, off with an extension password manager. Cards: save prompt, suggestions, authenticated fill without the security code, cards modal, Settings tab (captures)."
      let web: Set<E2ERequirement> = [.shellDriver, .commandDriver, .fixtures, .realEngine]

      s.test("addresses: submit → Save address → saved → focus → suggestion → form filled → update → Settings", timeout: 120, requires: web) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let passwords = try ctx.unwrap(system.passwords, "PasswordsSystem wired")
        let autofill = try ctx.unwrap(passwords.autofill, "AutofillSystem wired")
        try ctx.require(PasswordsSystem.usesTestStore && autofill.controller.store is InMemoryAutofillStore,
                        "E2E uses the in-memory store (never the Keychain)")
        if let extensions = system.extensions, extensions.currentPasswordManager != ExtensionDefaults.builtIn {
          ctx.log("the profile's default password manager is an extension: Dew Keychain for this test")
          extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
        }
        try await ctx.waitUntil("Dew is the default password manager", timeout: 3) { passwords.controller.isActive && autofill.controller.isActive }
        // Entries left by an earlier test in this run.
        for address in autofill.controller.allAddresses() { autofill.delete(address) }

        let url = try ctx.fixture("/autofill/e2e-checkout.html")
        let tabID = await d.e2eCreateTab(url: url, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
        let tab = try ctx.unwrap(UUID(uuidString: tabID), "tab id")
        ctx.onCleanup { await d.e2eCloseTab(id: tabID) }
        try await ctx.waitUntil("checkout page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
        let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "page browser")
        try await ctx.waitForJS(browser, "window.__ready === true && !!window.__dewAutofill", timeout: 15)

        try await ctx.step("submit → Save address modal → saved") {
          _ = try await ctx.js(browser, """
            (function () { var set = function (id, v) { document.getElementById(id).value = v; };
              set('name', 'Jane Appleseed'); set('a1', '12 Main St'); set('a2', 'Apt 4'); set('city', 'Springfield'); set('state', 'IL');
              set('zip', '62704'); set('country', 'US'); set('tel', '+1 217 555 0100'); set('email', 'jane@example.com');
              document.getElementById('ship').requestSubmit(); return true; })()
            """)
          try await ctx.waitUntil("Save address modal", timeout: 10) { E2EDrivers.commands?.e2ePresentedModalID == "saveAddress" }
          let pending = try ctx.unwrap(autofill.controller.pendingSaves[tab], "pending save")
          ctx.expect(!pending.isUpdate, "a new address")
          ctx.expectEqual(pending.address.region, "Illinois", "the state select's text")
          try await UISuites().windowAtRest(ctx, "Save address modal at rest", in: w)
          ctx.capture(w, "autofill-save-address")
          autofill.confirmSave(tabID: tab)
          system.env.modals.dismiss()
          try await ctx.waitUntil("modal closed", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == nil }
          let saved = autofill.controller.allAddresses()
          ctx.expectEqual(saved.map(\.fullName), ["Jane Appleseed"], "saved")
          ctx.expectEqual(saved.first?.streetLines, ["12 Main St", "Apt 4"], "both street lines")
        }

        try await ctx.step("reload → focus the name field → suggestions") {
          _ = try await ctx.js(browser, "(window.__beforeReload = true)")
          browser.reload(ignoringCache: false)
          try await ctx.waitForJS(browser, "!window.__beforeReload && window.__ready === true && document.getElementById('name').value === ''", timeout: 15)
          // The page focusing the field by itself opens nothing; the person's click does.
          _ = try await ctx.js(browser, "(function(){ var n = document.getElementById('name'); n.focus(); n.dispatchEvent(new PointerEvent('pointerdown', {bubbles: true})); return true; })()")
          let autoOpened = await ctx.poll(timeout: 1.5) { autofill.controller.suggestions[tab]?.visible == true }
          ctx.expect(!autoOpened, "no list for a field the page focused itself")
          try await clickInPage(ctx, browser, w, "document.getElementById('name')")
          try await ctx.waitUntil("suggestions visible", timeout: 10) { autofill.controller.suggestions[tab]?.visible == true }
          let suggestion = try ctx.unwrap(autofill.controller.suggestions[tab], "suggestion")
          ctx.expectEqual(suggestion.field, "name", "the focused field")
          ctx.expectEqual(suggestion.addresses.map(\.fullName), ["Jane Appleseed"], "the saved address is offered")
          try await UISuites().windowAtRest(ctx, "suggestions at rest", in: w)
          ctx.capture(w, "autofill-suggestions")
        }

        try await ctx.step("a key the page posts picks nothing; the person's ↓ ⏎ → the whole form is filled") {
          let forged = """
            (window.dew.postMessage('dew.autofill', JSON.stringify({ type: 'key', token: 'forged0000', key: 'down' })),
             window.dew.postMessage('dew.autofill', JSON.stringify({ type: 'key', token: 'forged0000', key: 'enter' })), true)
            """
          if let dewWorld = browser as? WebKitBrowserHandle {
            // A WebKit page: Dew's scripts run in a world of their own, and the page has no way to post to Dew at all; a
            // message from that world with a forged token is all there is to check.
            let reachable = try await ctx.js(browser, "typeof window.dew !== 'undefined'")
            ctx.expect(!reachable.truthy, "the page can't reach Dew's messages")
            _ = try await dewWorld.evaluateInDewWorld(forged)
          } else {
            _ = try await ctx.js(browser, forged)
          }
          _ = await ctx.poll(timeout: 0.6) {
            if (autofill.controller.suggestions[tab]?.selectedIndex ?? -1) >= 0 { return true }
            return (try? await ctx.js(browser, "document.getElementById('name').value !== ''").truthy) == true
          }
          let untouched = try await ctx.js(browser, "document.getElementById('name').value === ''")
          ctx.expect(untouched.truthy, "the page's own key messages fill nothing")
          ctx.expectEqual(autofill.controller.suggestions[tab]?.selectedIndex, -1, "nothing highlighted at first")
          // An agent's keys (`dew key down enter`: DevTools Input.dispatchKeyEvent, as `DewCommands.sendKey` sends them).
          // A WebKit page has no DevTools: `dew key` doesn't reach it.
          let agentKeys: [(String, String, Int, String?)] = browser.pageEngine == .webkit ? [] : [("ArrowDown", "ArrowDown", 40, nil), ("Enter", "Enter", 13, "\r")]
          for (key, code, keyCode, text) in agentKeys {
            var down: [String: any Sendable] = ["type": text == nil ? "rawKeyDown" : "keyDown", "modifiers": 0, "key": key, "code": code,
                                                "windowsVirtualKeyCode": keyCode, "nativeVirtualKeyCode": keyCode]
            if let text { down["text"] = text; down["unmodifiedText"] = text }
            _ = try await browser.devToolsMethod("Input.dispatchKeyEvent", params: down)
            _ = try await browser.devToolsMethod("Input.dispatchKeyEvent", params: ["type": "keyUp", "modifiers": 0, "key": key, "code": code,
                                                                                     "windowsVirtualKeyCode": keyCode, "nativeVirtualKeyCode": keyCode])
          }
          _ = await ctx.poll(timeout: 0.6) {
            if (autofill.controller.suggestions[tab]?.selectedIndex ?? -1) >= 0 { return true }
            return (try? await ctx.js(browser, "document.getElementById('name').value !== '' || document.getElementById('email').value !== ''").truthy) == true
          }
          let stillEmpty = try await ctx.js(browser, "document.getElementById('name').value === '' && document.getElementById('email').value === ''")
          ctx.expect(stillEmpty.truthy, "an agent's ↓ ⏎ (DevTools keys) fill nothing")
          ctx.expect(autofill.controller.suggestions[tab]?.selectedIndex ?? -1 < 0, "and highlight nothing")
          if autofill.controller.suggestions[tab]?.visible != true {
            // The page's own Enter may have submitted the form and taken the focus: the person clicks the field again.
            try await clickInPage(ctx, browser, w, "document.getElementById('name')")
            try await ctx.waitUntil("suggestions visible again", timeout: 10) { autofill.controller.suggestions[tab]?.visible == true }
            try await UISuites().windowAtRest(ctx, "suggestions at rest", in: w)
          }
          // A key press after the engine: the page's delegate, as the engine calls it for the person's presses.
          @MainActor func press(_ keyCode: UInt16, _ characters: String) -> Bool {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: w.windowNumber, context: nil, characters: characters,
                                               charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode) else { return false }
            return browser.delegate?.browser(browser, handleKeyEvent: event, isPreDispatch: true) ?? false
          }
          ctx.expect(press(125, String(UnicodeScalar(UInt16(NSDownArrowFunctionKey))!)), "↓ is the list's")
          ctx.expectEqual(autofill.controller.suggestions[tab]?.selectedIndex, 0, "↓ highlights the first row")
          try await waitUntilAutofillAccepts(ctx, autofill, tab: tab)
          ctx.expect(press(36, "\r"), "⏎ is the list's")
          let filled = try await ctx.waitForJS(browser, """
            (function () { var v = function (id) { return document.getElementById(id).value; };
              return v('name') === 'Jane Appleseed' && v('a1') === '12 Main St' && v('a2') === 'Apt 4' && v('city') === 'Springfield' &&
                v('state') === 'IL' && v('zip') === '62704' && v('country') === 'US' && v('email') === 'jane@example.com' && !!window.__result['input.zip']; })()
            """, timeout: 10)
          ctx.expect(filled.truthy, "every field filled, selects included; the page saw input events")
          try await ctx.waitUntil("list hidden after the fill", timeout: 5) { autofill.controller.suggestions[tab]?.visible != true }
          try await UISuites().windowAtRest(ctx, "filled form at rest", in: w)
          ctx.capture(w, "autofill-filled")
        }

        try await ctx.step("submitting what was filled asks nothing; a new phone asks to update; Not now isn't asked again") {
          _ = try await ctx.js(browser, "(document.getElementById('ship').requestSubmit(), true)")
          _ = await ctx.poll(timeout: 0.8) { E2EDrivers.commands?.e2ePresentedModalID != nil }
          ctx.expect(E2EDrivers.commands?.e2ePresentedModalID == nil, "the saved address, unchanged: no prompt")
          _ = try await ctx.js(browser, "(document.getElementById('tel').value = '+1 217 555 0199', document.getElementById('ship').requestSubmit(), true)")
          try await ctx.waitUntil("Update address modal", timeout: 10) { E2EDrivers.commands?.e2ePresentedModalID == "saveAddress" }
          ctx.expect(autofill.controller.pendingSaves[tab]?.isUpdate == true, "an update of the saved one")
          try await UISuites().windowAtRest(ctx, "Update address modal at rest", in: w)
          ctx.capture(w, "autofill-update-address")
          autofill.dismissSave(tabID: tab)
          system.env.modals.dismiss()
          try await ctx.waitUntil("modal closed", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == nil }
          _ = try await ctx.js(browser, "(document.getElementById('go').click(), true)")
          _ = await ctx.poll(timeout: 0.8) { E2EDrivers.commands?.e2ePresentedModalID != nil }
          ctx.expect(E2EDrivers.commands?.e2ePresentedModalID == nil, "declined in this tab: not asked again")
          ctx.expectEqual(autofill.controller.allAddresses().first?.phone, "+1 217 555 0100", "Not now changed nothing")
        }

        try await ctx.step("Settings › Passwords & AutoFill › Addresses") {
          system.env.autofillSection = .addresses
          system.env.modals.present(.accountPreferences(.passwordManager), keyboardShortcut: false)
          try await ctx.waitUntil("Settings open", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "accountPreferences" }
          try await UISuites().windowAtRest(ctx, "Settings addresses at rest", in: w)
          ctx.capture(w, "autofill-settings-addresses")
          let row = try await ctx.visibleControl("autofill.address.row.0", in: w, "the saved address's row")
          await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: w)
          try await ctx.waitUntil("the address's card", timeout: 5) { E2EViewFrames.frame("autofill.address.detail", in: w) != nil }
          try await UISuites().windowAtRest(ctx, "Settings address detail at rest", in: w)
          ctx.capture(w, "autofill-settings-address-detail")
          // Outside delete mode the fields scroll under where "This can't be undone." shows: it takes none of their clicks.
          let content = try ctx.unwrap(w.contentView, "the window's content")
          @MainActor func descendants(of view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + descendants(of: $0) } }
          let warning = try ctx.unwrap(descendants(of: content).first { ($0 as? NSTextField)?.stringValue == "This can't be undone." },
                                       "the delete warning")
          let spot = warning.convert(NSPoint(x: warning.bounds.midX, y: warning.bounds.midY), to: nil)
          let hit = content.hitTest(content.superview?.convert(spot, from: nil) ?? spot)
          ctx.expect(hit !== warning, "outside delete mode the warning takes no click (\(hit.map { String(describing: type(of: $0)) } ?? "nothing"))")
          system.env.modals.dismiss()
          system.env.autofillSection = .passwords
          try await ctx.waitUntil("Settings closed", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == nil }
        }

        try await ctx.step("another password manager takes the logins; addresses stay Dew's") {
          let extensions = try ctx.unwrap(system.extensions, "extensions")
          extensions.model.setDefaultPasswordManager(ExtensionDefaults.off)
          try await ctx.waitUntil("Dew's login script goes", timeout: 5) {
            !passwords.userScripts.contains { $0.name == PasswordsPageScript.scriptName }
          }
          ctx.expect(autofill.controller.isActive, "address autofill stays on")
          ctx.expect(passwords.userScripts.contains { $0.name == AutofillPageScript.scriptName }, "the address script stays registered")
          _ = try await ctx.js(browser, "(function(){ var n = document.getElementById('name'); n.value = ''; n.blur(); return true; })()")
          try await clickInPage(ctx, browser, w, "document.getElementById('name')")
          try await ctx.waitUntil("the saved address offered", timeout: 5) { autofill.controller.suggestions[tab]?.visible == true }
          extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
          try await ctx.waitUntil("Dew's login script back", timeout: 5) {
            passwords.userScripts.contains { $0.name == PasswordsPageScript.scriptName }
          }
        }

        try await ctx.step("Fill cards and addresses with Dew off: no list; on again: the list") {
          let context = system.env.context
          ctx.onCleanup { context.setBoolPreference(.fillCardsAndAddresses, true) }
          context.setBoolPreference(.fillCardsAndAddresses, false)
          ctx.expect(!autofill.controller.isActive, "Dew's card and address fill is off")
          ctx.expect(autofill.controller.suggestions[tab]?.visible != true, "the list showing goes")
          ctx.expect(passwords.isBuiltInDefault && passwords.userScripts.contains { $0.name == PasswordsPageScript.scriptName },
                     "logins stay Dew's")
          _ = try await ctx.js(browser, "(function(){ var n = document.getElementById('name'); n.value = ''; n.blur(); return true; })()")
          try await clickInPage(ctx, browser, w, "document.getElementById('name')")
          _ = await ctx.poll(timeout: 0.8) { autofill.controller.suggestions[tab]?.visible == true }
          ctx.expect(autofill.controller.suggestions[tab]?.visible != true, "no list while off")
          context.setBoolPreference(.fillCardsAndAddresses, true)
          _ = try await ctx.js(browser, "(function(){ document.getElementById('name').blur(); return true; })()")
          try await clickInPage(ctx, browser, w, "document.getElementById('name')")
          try await ctx.waitUntil("the saved address offered again", timeout: 5) { autofill.controller.suggestions[tab]?.visible == true }
        }
        for address in autofill.controller.allAddresses() { autofill.delete(address) }
      }

      // Before / after stills of Settings › Passwords & AutoFill, light, at 2x on the host's Retina screen when the run asks
      // for it (`DEW_E2E_PIXEL_2X=1`). Dew in front and the window key: a switch's "on" track shows its accent only there.
      s.test("settings: Passwords & AutoFill (still, light)", timeout: 60, requires: [.shellDriver, .captures, .foreground]) { ctx in
        let (_, w) = try await ctx.shell()
        try await PixelScreen.moveToTwoX(w, ctx)
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
        if let extensions = app.commandSystem?.extensions, extensions.currentPasswordManager != ExtensionDefaults.builtIn {
          extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
        }
        let scheme = app.colorScheme
        ctx.onCleanup {
          while env.modals.modal != nil { env.modals.dismiss() }
          app.colorScheme = scheme
        }
        app.colorScheme = .light
        app.setBoolPreference(.fillCardsAndAddresses, true)
        env.autofillSection = .passwords
        env.modals.present(.accountPreferences(.passwordManager))
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        try await ctx.waitUntil("the window is key", timeout: 5) { w.isKeyWindow && NSApp.isActive }
        try await ctx.waitUntil("Settings open", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "accountPreferences" }
        try await UISuites().waitAppearance(ctx, in: w, dark: false)
        try await UISuites().windowAtRest(ctx, "Settings at rest", in: w)
        ctx.capture(w, "passwords-autofill-settings")
      }

      s.test("addresses: real ↓ ⏎ presses pick the address (app in front)", timeout: 60, requires: web.union([.foreground])) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let passwords = try ctx.unwrap(system.passwords, "PasswordsSystem wired")
        let autofill = try ctx.unwrap(passwords.autofill, "AutofillSystem wired")
        try ctx.require(PasswordsSystem.usesTestStore && autofill.controller.store is InMemoryAutofillStore,
                        "E2E uses the in-memory store (never the Keychain)")
        if let extensions = system.extensions, extensions.currentPasswordManager != ExtensionDefaults.builtIn {
          extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
        }
        try await ctx.waitUntil("Dew is the default password manager", timeout: 3) { autofill.controller.isActive }
        for address in autofill.controller.allAddresses() { autofill.delete(address) }
        let home = SavedAddress(label: "Home", fullName: "Jane Appleseed", street: "12 Main St\nApt 4", city: "Springfield", region: "IL",
                                postcode: "62704", country: "US", phone: "+1 217 555 0100", email: "jane@example.com")
        try ctx.require(autofill.save(home) == nil, "a saved address")
        ctx.onCleanup { for address in autofill.controller.allAddresses() { autofill.delete(address) } }

        let url = try ctx.fixture("/autofill/e2e-checkout.html")
        let tabID = await d.e2eCreateTab(url: url, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
        let tab = try ctx.unwrap(UUID(uuidString: tabID), "tab id")
        ctx.onCleanup { await d.e2eCloseTab(id: tabID) }
        try await ctx.waitUntil("checkout page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
        let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "page browser")
        try await ctx.waitForJS(browser, "window.__ready === true && !!window.__dewAutofill", timeout: 15)

        try await ctx.step("click the name field → the list → ⎋ → Tab pressed for real into the street field → its list") {
          try await clickInPage(ctx, browser, w, "document.getElementById('name')")
          try await ctx.waitUntil("suggestions visible", timeout: 10) { autofill.controller.suggestions[tab]?.visible == true }
          try await UISuites().windowAtRest(ctx, "suggestions at rest", in: w)
          await E2EInput.press(.escape, in: w)
          try await ctx.waitUntil("⎋ closed the list", timeout: 5) { autofill.controller.suggestions[tab]?.visible != true }
          await E2EInput.press(.tab, in: w)
          try await ctx.waitUntil("Tab into the street field opened its list", timeout: 5) {
            autofill.controller.suggestions[tab]?.visible == true && autofill.controller.suggestions[tab]?.field == "address-line1"
          }
          await E2EInput.press(.escape, in: w)
          try await ctx.waitUntil("closed", timeout: 5) { autofill.controller.suggestions[tab]?.visible != true }
        }

        try await ctx.step("click the name field → the list → ↓ ⏎ pressed for real → filled") {
          _ = try await ctx.js(browser, "(window.__keys = [], document.addEventListener('keydown', function (e) { window.__keys.push(e.key); }, true), true)")
          try await clickInPage(ctx, browser, w, "document.getElementById('name')")
          try await ctx.waitUntil("suggestions visible", timeout: 10) { autofill.controller.suggestions[tab]?.visible == true }
          try await UISuites().windowAtRest(ctx, "suggestions at rest", in: w)
          await E2EInput.press(.downArrow, in: w)
          try await ctx.waitUntil("↓ reached the list", timeout: 5) { autofill.controller.suggestions[tab]?.selectedIndex == 0 }
          try await waitUntilAutofillAccepts(ctx, autofill, tab: tab)
          await E2EInput.press(.returnKey, in: w)
          let filled = try await ctx.waitForJS(browser, """
            (function () { var v = function (id) { return document.getElementById(id).value; };
              return v('name') === 'Jane Appleseed' && v('zip') === '62704' && v('email') === 'jane@example.com'; })()
            """, timeout: 10)
          ctx.expect(filled.truthy, "the person's ↓ ⏎ filled the form")
          let pageKeys = try await ctx.js(browser, "window.__keys.join(',')")
          ctx.expectEqual(pageKeys.string, "", "the list took them: the page saw neither")
        }
      }

      // A one-page checkout sends its card and its address at once: "Save card?" asks first, and once it's answered,
      // "Save address?" (before, the address was dropped: a modal was already up when it came).
      s.test("cards: a checkout with a new card and a new address asks about both, one after the other", timeout: 60, requires: web) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let passwords = try ctx.unwrap(system.passwords, "PasswordsSystem wired")
        let autofill = try ctx.unwrap(passwords.autofill, "AutofillSystem wired")
        try ctx.require(PasswordsSystem.usesTestStore && autofill.controller.store is InMemoryAutofillStore,
                        "E2E uses the in-memory store (never the Keychain)")
        if let extensions = system.extensions, extensions.currentPasswordManager != ExtensionDefaults.builtIn {
          extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
        }
        try await ctx.waitUntil("Dew is the default password manager", timeout: 3) { autofill.controller.isActive }
        @MainActor func clear() {
          for card in autofill.controller.allCards() { autofill.delete(card) }
          for address in autofill.controller.allAddresses() { autofill.delete(address) }
        }
        clear()
        ctx.onCleanup { clear() }
        let url = try ctx.fixture("/autofill/e2e-checkout-card.html")
        let tabID = await d.e2eCreateTab(url: url, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
        let tab = try ctx.unwrap(UUID(uuidString: tabID), "tab id")
        ctx.onCleanup { await d.e2eCloseTab(id: tabID) }
        try await ctx.waitUntil("checkout page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
        let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "page browser")
        try await ctx.waitForJS(browser, "window.__ready === true && !!window.__dewAutofill", timeout: 15)
        _ = try await ctx.js(browser, """
          (function () { var set = function (id, v) { document.getElementById(id).value = v; };
            set('name', 'Jane Appleseed'); set('a1', '12 Main St'); set('city', 'Springfield'); set('zip', '62704');
            set('num', '4242424242424242'); set('exp', '04/31'); set('cvc', '123');
            document.getElementById('checkout').requestSubmit(); return true; })()
          """)
        try await ctx.waitUntil("Save card modal", timeout: 10) { E2EDrivers.commands?.e2ePresentedModalID == "saveCardDetails" }
        try await ctx.waitUntil("the address is pending too", timeout: 5) { autofill.controller.pendingSaves[tab] != nil }
        autofill.answerCardPrompt(tabID: tab, save: true, nickname: "")
        try await ctx.waitUntil("then Save address modal", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "saveAddress" }
        try await UISuites().windowAtRest(ctx, "Save address modal at rest", in: w)
        ctx.capture(w, "autofill-checkout-address-after-card")
        autofill.answerAddressPrompt(tabID: tab, save: true)
        try await ctx.waitUntil("modal closed", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == nil }
        ctx.expectEqual(autofill.controller.allCards().map(\.lastFour), ["4242"], "the card saved")
        ctx.expectEqual(autofill.controller.allAddresses().map(\.fullName), ["Jane Appleseed"], "and the address")

        // Another checkout, "Save card?" closed as Esc does (no answer): "Not now" for both, no "Save address?" after it.
        _ = try await ctx.js(browser, """
          (function () { var set = function (id, v) { document.getElementById(id).value = v; };
            set('name', 'Bob Example'); set('a1', '5 Elm St'); set('city', 'Shelbyville'); set('zip', '62565');
            set('num', '5555555555554444'); set('exp', '05/32'); set('cvc', '321');
            document.getElementById('checkout').requestSubmit(); return true; })()
          """)
        try await ctx.waitUntil("Save card modal again", timeout: 10) { E2EDrivers.commands?.e2ePresentedModalID == "saveCardDetails" }
        try await ctx.waitUntil("its address pending too", timeout: 5) { autofill.controller.pendingSaves[tab] != nil }
        system.env.modals.dismiss()
        try await ctx.waitUntil("closed without an answer", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == nil }
        ctx.expect(autofill.controller.pendingCardSaves[tab] == nil && autofill.controller.pendingSaves[tab] == nil,
                   "Esc drops the card and the address")
        _ = await ctx.poll(timeout: 0.4) { E2EDrivers.commands?.e2ePresentedModalID != nil }
        ctx.expect(E2EDrivers.commands?.e2ePresentedModalID == nil, "no Save address? after it")

        // And a third, with Settings opened over "Save card?": the same as Esc, nothing left to come back later.
        _ = try await ctx.js(browser, """
          (function () { var set = function (id, v) { document.getElementById(id).value = v; };
            set('name', 'Carol Example'); set('a1', '9 Oak St'); set('city', 'Ogden'); set('zip', '84401');
            set('num', '378282246310005'); set('exp', '06/33'); set('cvc', '4321');
            document.getElementById('checkout').requestSubmit(); return true; })()
          """)
        try await ctx.waitUntil("Save card modal a third time", timeout: 10) { E2EDrivers.commands?.e2ePresentedModalID == "saveCardDetails" }
        try await ctx.waitUntil("its address pending too", timeout: 5) { autofill.controller.pendingSaves[tab] != nil }
        system.env.modals.present(.accountPreferences(.passwordManager), keyboardShortcut: false)
        ctx.expect(autofill.controller.pendingCardSaves[tab] == nil && autofill.controller.pendingSaves[tab] == nil,
                   "replaced by Settings: the card and the address dropped")
        system.env.modals.dismiss()
        try await ctx.waitUntil("Settings closed", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == nil }
      }

      s.test("cards: submit → Save card → suggestion → authenticated fill, no security code → cards modal → Settings", timeout: 120, requires: web) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let passwords = try ctx.unwrap(system.passwords, "PasswordsSystem wired")
        let autofill = try ctx.unwrap(passwords.autofill, "AutofillSystem wired")
        try ctx.require(PasswordsSystem.usesTestStore && autofill.controller.store is InMemoryAutofillStore,
                        "E2E uses the in-memory store (never the Keychain)")
        if let extensions = system.extensions, extensions.currentPasswordManager != ExtensionDefaults.builtIn {
          extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
        }
        try await ctx.waitUntil("Dew is the default password manager", timeout: 3) { autofill.controller.isActive }
        for card in autofill.controller.allCards() { autofill.delete(card) }
        // Counts the Touch ID prompts (the test store's authenticator always allows).
        let authenticator = CountingAuthenticator()
        let original = passwords.authenticator
        passwords.authenticator = authenticator
        // The lists share one unlock with fills for the app's run here: one an earlier test opened would answer the fill.
        passwords.managerUnlock.lock()
        ctx.onCleanup {
          passwords.authenticator = original
          for card in autofill.controller.allCards() { autofill.delete(card) }
        }

        let url = try ctx.fixture("/autofill/e2e-payment.html")
        let tabID = await d.e2eCreateTab(url: url, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
        let tab = try ctx.unwrap(UUID(uuidString: tabID), "tab id")
        ctx.onCleanup { await d.e2eCloseTab(id: tabID) }
        try await ctx.waitUntil("payment page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
        let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "page browser")
        try await ctx.waitForJS(browser, "window.__ready === true && !!window.__dewAutofill", timeout: 15)

        try await ctx.step("pay → Save card modal → saved without the security code") {
          _ = try await ctx.js(browser, """
            (function () { var set = function (id, v) { document.getElementById(id).value = v; };
              set('num', '4242 4242 4242 4242'); set('holder', 'Jane Appleseed'); set('mm', '4'); set('yy', '2028'); set('cvc', '123');
              document.getElementById('pay').requestSubmit(); return true; })()
            """)
          try await ctx.waitUntil("Save card modal", timeout: 10) { E2EDrivers.commands?.e2ePresentedModalID == "saveCardDetails" }
          let pending = try ctx.unwrap(autofill.controller.pendingCardSaves[tab], "pending card save")
          ctx.expectEqual(pending.card.displayName, "Visa •••• 4242", "brand and last four")
          ctx.expectEqual(pending.card.expiry, "04/28", "the expiry selects")
          try await UISuites().windowAtRest(ctx, "Save card modal at rest", in: w)
          ctx.capture(w, "autofill-save-card")
          autofill.confirmCardSave(tabID: tab, nickname: "Personal")
          system.env.modals.dismiss()
          try await ctx.waitUntil("modal closed", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == nil }
          let saved = try ctx.unwrap(autofill.controller.allCards().first, "saved card")
          ctx.expectEqual(saved.summary, "Personal · Expires 04/28", "nickname and expiry")
          let secret = try? autofill.controller.store.cardSecret(id: saved.id)
          ctx.expectEqual(secret?.number, "4242424242424242", "the number")
          ctx.expect(authenticator.count == 0, "saving asks for no Touch ID")
        }

        try await ctx.step("reload → focus the number field → the card, brand and last four only") {
          _ = try await ctx.js(browser, "(window.__beforeReload = true)")
          browser.reload(ignoringCache: false)
          try await ctx.waitForJS(browser, "!window.__beforeReload && window.__ready === true && document.getElementById('num').value === ''", timeout: 15)
          try await clickInPage(ctx, browser, w, "document.getElementById('num')")
          try await ctx.waitUntil("card suggestions visible", timeout: 10) { autofill.controller.suggestions[tab]?.visible == true }
          let suggestion = try ctx.unwrap(autofill.controller.suggestions[tab], "suggestion")
          ctx.expectEqual(suggestion.kind, .card, "a card list")
          ctx.expectEqual(suggestion.cards.map(\.displayName), ["Visa •••• 4242"], "the saved card")
          try await UISuites().windowAtRest(ctx, "card suggestions at rest", in: w)
          ctx.capture(w, "autofill-card-suggestions")
        }

        try await ctx.step("choose it → Touch ID → number, name and expiry filled; the security code stays empty and focused") {
          try await waitUntilAutofillAccepts(ctx, autofill, tab: tab)
          autofill.controller.selectRow(tabID: tab, index: 0)
          let filled = try await ctx.waitForJS(browser, """
            (function () { var v = function (id) { return document.getElementById(id).value; };
              return v('num') === '4242424242424242' && v('holder') === 'Jane Appleseed' && v('mm') === '4' && v('yy') === '2028' && v('cvc') === ''; })()
            """, timeout: 10)
          ctx.expect(filled.truthy, "card filled, security code empty")
          ctx.expectEqual(authenticator.count, 1, "one Touch ID prompt for the fill")
          let active = try await ctx.js(browser, "document.activeElement && document.activeElement.id")
          ctx.expectEqual(active.string, "cvc", "the security code has the focus")
          try await UISuites().windowAtRest(ctx, "card filled at rest", in: w)
          ctx.capture(w, "autofill-card-filled")
        }

        try await ctx.step("View cards modal, Add a card, Settings › Cards and Passwords on one unlock") {
          system.env.modals.present(.viewCardCredentials(action: .copy), keyboardShortcut: false)
          try await ctx.waitUntil("cards modal", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "viewCardCredentials" }
          try await UISuites().windowAtRest(ctx, "View cards modal at rest", in: w)
          ctx.capture(w, "autofill-view-cards")
          system.env.modals.dismiss()
          try await ctx.waitUntil("closed", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == nil }

          system.env.modals.present(.addNewCreditCard, keyboardShortcut: false)
          try await ctx.waitUntil("add card modal", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "addNewCreditCard" }
          try await UISuites().windowAtRest(ctx, "Add card modal at rest", in: w)
          ctx.capture(w, "autofill-add-card")
          system.env.modals.dismiss()
          try await ctx.waitUntil("closed", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == nil }

          // The lists share one unlock for the app's run: one an earlier test opened would still be open.
          passwords.managerUnlock.lock()
          // A login, so the Passwords tab below shows a row once it's open.
          try passwords.controller.store.save(host: "example.com", username: "jane@example.com", password: "e2e-cards-tab-1", label: "")
          passwords.controller.storeDidChange()
          ctx.onCleanup {
            try? passwords.controller.store.delete(host: "example.com", username: "jane@example.com")
            passwords.controller.storeDidChange()
          }
          let before = authenticator.count
          system.env.autofillSection = .cards
          system.env.modals.present(.accountPreferences(.passwordManager), keyboardShortcut: false)
          try await ctx.waitUntil("Settings open", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "accountPreferences" }
          try await ctx.waitUntil("Cards unlocked after Touch ID", timeout: 5) { authenticator.count > before && passwords.managerUnlocked }

          // One unlock covers both tabs: Passwords opens on its list without asking again, and so does Cards after it.
          let passwordsTab = try await ctx.visibleControl("autofill.section.passwords", in: w, "the Passwords tab")
          await E2EInput.click(at: NSPoint(x: passwordsTab.midX, y: passwordsTab.midY), in: w)
          // Its rows show only once it's unlocked: a prompt it asked first has counted by then.
          let loginRow = try await ctx.visibleControl("passwords.row", in: w, "the saved login's row", timeout: 5)
          ctx.expectEqual(authenticator.count, before + 1, "the Passwords tab opened on the Cards tab's unlock")
          // A click on a saved login reaches its row (the header's fill above the list once took every click).
          await E2EInput.click(at: NSPoint(x: loginRow.midX, y: loginRow.midY), in: w)
          try await ctx.waitUntil("the login's details", timeout: 5) { E2EViewFrames.frame("passwords.detail", in: w) != nil }
          let cardsTab = try await ctx.visibleControl("autofill.section.cards", in: w, "the Cards tab")
          await E2EInput.click(at: NSPoint(x: cardsTab.midX, y: cardsTab.midY), in: w)
          _ = try await ctx.visibleControl("autofill.card.row.0", in: w, "the saved card's row", timeout: 5)
          ctx.expectEqual(authenticator.count, before + 1, "back on Cards, still no second prompt")
          ctx.expect(passwords.managerUnlocked, "still unlocked")
        }

        try await ctx.step("Settings › Cards: a saved card's details") {
          let row = try await ctx.visibleControl("autofill.card.row.0", in: w, "the saved card's row")
          await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: w)
          try await ctx.waitUntil("the card's details", timeout: 5) { E2EViewFrames.frame("autofill.card.detail", in: w) != nil }
          try await UISuites().windowAtRest(ctx, "Settings card detail at rest", in: w)
          ctx.capture(w, "autofill-settings-cards")
          system.env.modals.dismiss()
          system.env.autofillSection = .passwords
          try await ctx.waitUntil("Settings closed", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == nil }
        }
      }

      s.test("cards: a payment provider's frame gets the number, the page the name and expiry, a third origin nothing", timeout: 90,
             requires: web) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let passwords = try ctx.unwrap(system.passwords, "PasswordsSystem wired")
        let autofill = try ctx.unwrap(passwords.autofill, "AutofillSystem wired")
        let f = try ctx.unwrap(ctx.fixtures, "fixtures")
        try ctx.require(PasswordsSystem.usesTestStore && autofill.controller.store is InMemoryAutofillStore,
                        "E2E uses the in-memory store (never the Keychain)")
        if let extensions = system.extensions, extensions.currentPasswordManager != ExtensionDefaults.builtIn {
          extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
        }
        try await ctx.waitUntil("Dew is the default password manager", timeout: 3) { autofill.controller.isActive }
        try ctx.require(await f.setComeback(up: true), "the third origin's server is up")
        ctx.onCleanup { _ = await f.setComeback(up: false) }
        for card in autofill.controller.allCards() { autofill.delete(card) }
        let card = SavedCard(number: "4242424242424242", expMonth: 4, expYear: 2028)
        try ctx.require(autofill.save(card, secret: CardSecret(number: "4242424242424242", nameOnCard: "Jane Appleseed")) == nil, "a saved card")
        ctx.onCleanup { for card in autofill.controller.allCards() { autofill.delete(card) } }

        let url = try ctx.fixture("/autofill/e2e-payment-frames.html")
        let tabID = await d.e2eCreateTab(url: url, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
        let tab = try ctx.unwrap(UUID(uuidString: tabID), "tab id")
        ctx.onCleanup { await d.e2eCloseTab(id: tabID) }
        try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
        let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "page browser")
        try await ctx.waitForJS(browser, "window.__ready === true", timeout: 15)
        try await ctx.waitUntil("the page and both frames report their card fields", timeout: 10) {
          (autofill.controller.cardFrames[tab]?.count ?? 0) >= 3
        }
        let origins = Set((autofill.controller.cardFrames[tab] ?? [:]).values.map(\.origin))
        ctx.expectEqual(origins.count, 3, "three origins: the page, the provider, a third")

        try await ctx.step("focus the number in the provider's frame → the card → Touch ID → filled where Chromium allows") {
          // A click on the number field inside the provider's frame (its position asked from the frame).
          _ = try await ctx.js(browser, "(window.__framePoints = {}, window.__ask('provider', 'rect'))")
          try await ctx.waitForJS(browser, "!!window.__framePoints.provider", timeout: 5)
          try await clickInPage(ctx, browser, w, point: "window.__framePoints.provider")
          try await ctx.waitUntil("card suggestions in the provider's frame", timeout: 10) { autofill.controller.suggestions[tab]?.visible == true }
          let suggestion = try ctx.unwrap(autofill.controller.suggestions[tab], "suggestion")
          ctx.expect(!suggestion.isMainFrame, "the list is for the provider's frame")
          try await UISuites().windowAtRest(ctx, "card frame suggestions at rest", in: w)
          ctx.capture(w, "autofill-card-frame-suggestions")
          try await waitUntilAutofillAccepts(ctx, autofill, tab: tab)
          autofill.controller.selectRow(tabID: tab, index: 0)
          try await ctx.waitForJS(browser, "document.getElementById('holder').value === 'Jane Appleseed' && document.getElementById('exp').value === '04/28'",
                                  timeout: 10)
          _ = try await ctx.js(browser, "(window.__frameValues = {}, window.__ask('provider', 'values'), window.__ask('third', 'values'))")
          try await ctx.waitForJS(browser, "!!window.__frameValues.provider && !!window.__frameValues.third", timeout: 5)
          let provider = try await ctx.js(browser, "window.__frameValues.provider.num + '|' + window.__frameValues.provider.cvc")
          let third = try await ctx.js(browser, "window.__frameValues.third.num + '|' + window.__frameValues.third.cvc")
          ctx.expectEqual(provider.string, "4242424242424242|", "the provider's frame: the number, no security code")
          ctx.expectEqual(third.string, "|", "the third origin's frame: nothing")
          try await UISuites().windowAtRest(ctx, "card frame filled at rest", in: w)
          ctx.capture(w, "autofill-card-frame-filled")
        }
      }

      // The list scrolls to a row the keys move to, never to one the pointer took: that would put the next row under a
      // still pointer, which would take the highlight in turn, and the rows would run to the end on their own.
      s.test("list: a still pointer in a scrolled list's top room takes the cut row under it, and the rows stay where they are",
             timeout: 60, requires: web) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let passwords = try ctx.unwrap(system.passwords, "PasswordsSystem wired")
        try ctx.require(PasswordsSystem.usesTestStore, "E2E uses the in-memory store (never the Keychain)")
        if let extensions = system.extensions, extensions.currentPasswordManager != ExtensionDefaults.builtIn {
          extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
        }
        try await ctx.waitUntil("Dew is the default password manager", timeout: 3) { passwords.controller.isActive }
        // No glyph in ⏎'s place and no wait: only the rows and the pointer.
        let touchID = ScriptedTouchIDAuthenticator()
        touchID.available = false
        let original = passwords.authenticator
        passwords.authenticator = touchID
        let url = try ctx.fixture("/passwords/login.html")
        let host = try ctx.unwrap(url.host, "the page's host")
        let users = (1...6).map { "e2e-scroll-\($0)" }
        for user in users { try passwords.controller.store.save(host: host, username: user, password: "e2e-pass-\(user)", label: "") }
        passwords.controller.storeDidChange()
        ctx.onCleanup {
          passwords.authenticator = original
          for user in users { try? passwords.controller.store.delete(host: host, username: user) }
          passwords.controller.storeDidChange()
        }
        let tabID = await d.e2eCreateTab(url: url, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
        let tab = try ctx.unwrap(UUID(uuidString: tabID), "tab id")
        ctx.onCleanup { await d.e2eCloseTab(id: tabID) }
        try await ctx.waitUntil("login page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
        let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "page browser")
        try await ctx.waitForJS(browser, "window.__ready === true", timeout: 15)
        try await ctx.waitUntil("login fields", timeout: 10) { passwords.controller.tabsWithLoginFields.contains(tab) }
        try await clickInPage(ctx, browser, w, "document.getElementById('p')")
        try await ctx.waitUntil("the logins' list", timeout: 10) { passwords.controller.suggestions[tab]?.visible == true }
        @MainActor func find<T: NSView>(_ type: T.Type, in view: NSView?) -> T? {
          guard let view else { return nil }
          // Not a list still fading out.
          if let match = view as? T, view.window != nil, (view.layer?.opacity ?? 1) > 0 { return match }
          for sub in view.subviews { if let found = find(type, in: sub) { return found } }
          return nil
        }
        let list = try ctx.unwrap(find(SuggestionList.self, in: w.contentView?.superview), "the list")
        let scroll = try ctx.unwrap(find(NSScrollView.self, in: list), "the list's rows")
        @MainActor func offset() -> CGFloat { scroll.contentView.bounds.origin.y }
        @MainActor func highlighted() -> Int? { passwords.controller.suggestions[tab]?.selectedIndex }

        try await ctx.step("↓ to the fifth login scrolls the rows part-way; a still pointer 4 pt under the panel's top takes the row cut there, once") {
          passwords.controller.highlight(tabID: tab, index: 4)
          try await ctx.waitUntil("the rows scrolled part-way", timeout: 3) { offset() > 20 }
          try await ctx.waitUntilSteady("scroll offset settled", timeout: 3) { offset() }
          let before = offset()
          // The rows sit 8 pt down the scroll, which starts at the panel's top edge: the row under a point 4 pt down.
          let under = Int((before + 4 - 8) / SuggestionList.RowView.height)
          let point = list.convert(NSPoint(x: list.bounds.midX, y: 4), to: nil)
          await E2EInput.hover(to: point, in: w)
          try await ctx.waitUntil("the pointer takes the row cut at the top (\(under))", timeout: 3) { highlighted() == under }
          _ = await ctx.poll(timeout: 1.2) { offset() != before || highlighted() != under }
          ctx.expectEqual(offset(), before, "the rows stay where they are under a still pointer")
          ctx.expectEqual(highlighted(), under, "the highlight stays on the row under the pointer")
        }
      }

      // The list hangs 2 pt under its field (`SuggestionsOverlay.layout`), in points the page's own: when the window goes to a
      // screen of another scale while the list is open, the page doesn't send its field again, and the list stays put.
      s.test("list: an open list stays under its field when its window goes to a screen of another scale and back",
             timeout: 60, requires: web.union([.foreground])) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let passwords = try ctx.unwrap(system.passwords, "PasswordsSystem wired")
        try ctx.require(PasswordsSystem.usesTestStore, "E2E uses the in-memory store (never the Keychain)")
        if let extensions = system.extensions, extensions.currentPasswordManager != ExtensionDefaults.builtIn {
          extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
        }
        try await ctx.waitUntil("Dew is the default password manager", timeout: 3) { passwords.controller.isActive }
        let home = w.frame
        // A screen of another scale than the window's: one the Mac has, else one made for the test (a Retina one beside a
        // 1x window, a 1x one beside a 2x window).
        var other = NSScreen.screens.first { $0.backingScaleFactor != w.backingScaleFactor }
        if other == nil {
          guard let made = E2EVirtualDisplay.firstFree(2...9, width: 1600, height: 1000, name: "Dew E2E other scale",
                                                        hiDPI: w.backingScaleFactor < 2) else {
            try ctx.envBlocked("no screen of another scale than the window's (\(w.backingScaleFactor)x), and macOS made none (CGVirtualDisplay)")
          }
          ctx.onCleanup {
            made.remove()
            _ = await ctx.poll(timeout: 5) { made.screen == nil }
          }
          try await ctx.waitUntil("the screen made for the test", timeout: 5) { made.screen != nil }
          other = made.screen
        }
        let away = try ctx.unwrap(other, "a screen of another scale than the window's (\(w.backingScaleFactor)x)")
        let url = try ctx.fixture("/passwords/login.html")
        let host = try ctx.unwrap(url.host, "the page's host")
        try passwords.controller.store.save(host: host, username: "e2e-scale", password: "e2e-pass-scale", label: "")
        passwords.controller.storeDidChange()
        ctx.onCleanup {
          if w.frame != home { w.setFrame(home, display: true) }
          try? passwords.controller.store.delete(host: host, username: "e2e-scale")
          passwords.controller.storeDidChange()
        }
        let tabID = await d.e2eCreateTab(url: url, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
        let tab = try ctx.unwrap(UUID(uuidString: tabID), "tab id")
        ctx.onCleanup { await d.e2eCloseTab(id: tabID) }
        try await ctx.waitUntil("login page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
        let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "page browser")
        try await ctx.waitForJS(browser, "window.__ready === true", timeout: 15)
        try await ctx.waitUntil("login fields", timeout: 10) { passwords.controller.tabsWithLoginFields.contains(tab) }
        try await clickInPage(ctx, browser, w, "document.getElementById('p')")
        try await ctx.waitUntil("the logins' list", timeout: 10) { passwords.controller.suggestions[tab]?.visible == true }
        // The field's bottom in window points, read once from the page: the window's own points don't change with its screen.
        let fieldBottom = try await pageToWindow(ctx, browser, w, loginFieldBottom).y
        @MainActor func expectUnderThroughout(_ when: String, seconds: TimeInterval) async {
          await expectListUnderField(ctx, w, fieldBottom: fieldBottom, when, seconds: seconds)
        }
        await expectUnderThroughout("where it opened", seconds: 0.3)
        let from = w.backingScaleFactor
        w.setFrameOrigin(NSPoint(x: away.visibleFrame.minX + 8, y: away.visibleFrame.maxY - w.frame.height - 8))
        await expectUnderThroughout("moved to a screen of another scale", seconds: 1.5)
        ctx.expect(w.backingScaleFactor != from, "the window at another scale", PixelScreen.describe(w))
        ctx.expect(passwords.controller.suggestions[tab]?.visible == true, "the list still open")
        _ = ctx.capture(w, "autofill-list-other-scale")
        w.setFrame(home, display: true)
        await expectUnderThroughout("back where it was", seconds: 1.5)
        ctx.expect(w.backingScaleFactor == from, "the window back at its scale", PixelScreen.describe(w))
      }

      // The page's zoom changes with no new place for its field: its width fit (a fixed-width page a little too wide) and
      // ⌘+ leave the field at the same CSS px, so only the ratio the page sends with it says how far away it now is.
      s.test("list: the list stays under its field after the page fits its width, and after ⌘+ zooms it",
             timeout: 60, requires: web.union([.foreground])) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let passwords = try ctx.unwrap(system.passwords, "PasswordsSystem wired")
        try ctx.require(PasswordsSystem.usesTestStore, "E2E uses the in-memory store (never the Keychain)")
        if let extensions = system.extensions, extensions.currentPasswordManager != ExtensionDefaults.builtIn {
          extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
        }
        try await ctx.waitUntil("Dew is the default password manager", timeout: 3) { passwords.controller.isActive }
        let url = try ctx.fixture("/passwords/login.html")
        let host = try ctx.unwrap(url.host, "the page's host")
        try passwords.controller.store.save(host: host, username: "e2e-fit", password: "e2e-pass-fit", label: "")
        passwords.controller.storeDidChange()
        ctx.onCleanup {
          try? passwords.controller.store.delete(host: host, username: "e2e-fit")
          passwords.controller.storeDidChange()
        }
        let tabID = await d.e2eCreateTab(url: url, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
        let tab = try ctx.unwrap(UUID(uuidString: tabID), "tab id")
        ctx.onCleanup {
          app.zoom(tab, .reset)
          await d.e2eCloseTab(id: tabID)
        }
        try await ctx.waitUntil("login page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
        let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "page browser")
        try await ctx.waitForJS(browser, "window.__ready === true", timeout: 15)
        try await ctx.waitUntil("login fields", timeout: 10) { passwords.controller.tabsWithLoginFields.contains(tab) }
        @MainActor func openList(_ when: String) async throws {
          // At the page's zoom now, width fit included (`clickInPage` counts only the zoom level).
          await E2EInput.click(at: try await pageToWindow(ctx, browser, w, loginFieldCenter), in: w)
          try await ctx.waitUntil("\(when): the logins' list", timeout: 10) { passwords.controller.suggestions[tab]?.visible == true }
          let sent = passwords.controller.suggestions[tab]
          ctx.log("\(when): the page sent its field at \(sent?.pageRect.map(NSStringFromRect) ?? "nil") (CSS px) with ratio \(sent?.devicePixelRatio ?? 0)")
        }
        @MainActor func expectUnder(_ when: String, seconds: TimeInterval) async throws {
          let fieldBottom = try await pageToWindow(ctx, browser, w, loginFieldBottom).y
          await expectListUnderField(ctx, w, fieldBottom: fieldBottom, when, seconds: seconds)
        }
        // The field down the page (its top at 60% of the page's height), where a zoom left over is tens of points off.
        _ = try await ctx.js(browser, """
          (function(){ var p = document.getElementById('p');
            document.body.style.paddingTop = Math.max(0, innerHeight * 0.6 - p.getBoundingClientRect().top) + 'px'; return true; })()
          """)
        try await openList("at actual size")
        try await expectUnder("at actual size", seconds: 0.3)
        passwords.controller.hide(tabID: tab)
        _ = try await ctx.js(browser, "(function(){ document.getElementById('p').blur(); return true; })()")
        try await ctx.waitUntil("the list closed", timeout: 5) { shownSuggestionList(in: w) == nil }

        // A fixed-width page as far too wide as a fit takes (48 CSS px, under 5% of a page 960 px wide or more), fitted: the
        // field keeps its CSS px, the page's ratio drops.
        let ratio = try await ctx.js(browser, "devicePixelRatio").double ?? 0
        let widths = try await ctx.js(browser, """
          (function(){ var root = document.scrollingElement; document.documentElement.style.minWidth = (root.clientWidth + Math.min(48, Math.floor(root.clientWidth * 0.05))) + 'px';
            return [root.clientWidth, root.scrollWidth]; })()
          """)
        ctx.log("the page's width and its content's, in CSS px: \(widths)")
        if browser.state.pageWidthFitFactor == nil {
          try await ctx.waitUntil("the page can fit its width", timeout: 8) {
            browser.canFitPageWidth || browser.state.pageWidthFitFactor != nil
          }
          if browser.state.pageWidthFitFactor == nil { env.run(.fitPageWidth) }
        }
        try await ctx.waitUntil("the page fitted", timeout: 8) { browser.state.pageWidthFitFactor != nil }
        try await ctx.waitForJS(browser, "devicePixelRatio < \(ratio)", timeout: 5)
        try await openList("fitted")
        try await expectUnder("fitted", seconds: 1)

        // ⌘+: it closes the list, which opens again under the field at the new zoom.
        let fitted = try await ctx.js(browser, "devicePixelRatio").double ?? 0
        app.zoom(tab, .zoomIn)
        try await ctx.waitForJS(browser, "devicePixelRatio > \(fitted)", timeout: 5)
        if shownSuggestionList(in: w) == nil {
          ctx.log("⌘+ closed the list: opened again")
          try await openList("zoomed in")
        }
        try await expectUnder("zoomed in", seconds: 1)
      }

      // Touch ID in the list (`ListTouchID`): the highlighted login or card shows the glyph in ⏎'s place and a touch
      // fills it with no sheet; ⏎ and a click still ask. E2E has no sensor: the scripted stand-in answers each wait.
      s.test("list touch: the highlighted login or card shows Touch ID in ⏎'s place and a touch fills it with no sheet; ↓ moves it, no touch fills nothing, Esc ends the wait, ⏎ asks in Dew's card, More Passwords keeps ⏎, Touch ID giving up brings ⏎ back",
             timeout: 210, requires: web) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        @MainActor func fillCardShows() -> Bool { if case .fillAsk? = app.cards.top { return true } else { return false } }
        @MainActor func cardWaits(after started: Int) async throws {
          try await ctx.waitUntil("Dew's fill card over the page, its strip waiting", timeout: 5) {
            fillCardShows() && touchID.started > started && touchID.current?.isWaiting == true
          }
        }
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let passwords = try ctx.unwrap(system.passwords, "PasswordsSystem wired")
        let autofill = try ctx.unwrap(passwords.autofill, "AutofillSystem wired")
        try ctx.require(PasswordsSystem.usesTestStore && autofill.controller.store is InMemoryAutofillStore,
                        "E2E uses the in-memory stores (never the Keychain)")
        if let extensions = system.extensions, extensions.currentPasswordManager != ExtensionDefaults.builtIn {
          extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
        }
        try await ctx.waitUntil("Dew is the default password manager", timeout: 3) { passwords.controller.isActive && autofill.controller.isActive }
        let touchID = ScriptedTouchIDAuthenticator()
        let original = passwords.authenticator
        passwords.authenticator = touchID
        // The run's first wait comes before macOS has drawn its glyph once.
        SystemTouchIDLook.forget()
        let url = try ctx.fixture("/passwords/login.html")
        let host = try ctx.unwrap(url.host, "the page's host")
        // A third login whose name runs past the row: the glyph mustn't crowd it.
        let long = "e2e-cyd.with-a-name-much-longer-than-the-row@example.com"
        for (user, password) in [("e2e-ann", "e2e-pass-ann"), ("e2e-bob", "e2e-pass-bob"), (long, "e2e-pass-long")] {
          try passwords.controller.store.save(host: host, username: user, password: password, label: "")
        }
        passwords.controller.storeDidChange()
        for card in autofill.controller.allCards() { autofill.delete(card) }
        ctx.onCleanup {
          passwords.authenticator = original
          for user in ["e2e-ann", "e2e-bob", long] { try? passwords.controller.store.delete(host: host, username: user) }
          passwords.controller.storeDidChange()
          for card in autofill.controller.allCards() { autofill.delete(card) }
        }
        let tabID = await d.e2eCreateTab(url: url, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
        let tab = try ctx.unwrap(UUID(uuidString: tabID), "tab id")
        ctx.onCleanup { await d.e2eCloseTab(id: tabID) }
        try await ctx.waitUntil("login page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
        let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "page browser")
        try await ctx.waitForJS(browser, "window.__ready === true", timeout: 15)
        try await ctx.waitUntil("login fields", timeout: 10) { passwords.controller.tabsWithLoginFields.contains(tab) }
        @MainActor func open() async throws {
          _ = try await ctx.js(browser, "(function(){ ['u', 'p'].forEach(function (id) { var f = document.getElementById(id); f.value = ''; f.blur(); }); return true; })()")
          try await ctx.waitUntil("logins list hidden", timeout: 3) {
            passwords.controller.suggestions[tab]?.visible != true && !browser.state.isEditableFocused
          }
          try await UISuites().windowAtRest(ctx, "login page at rest", in: w)
          try await clickInPage(ctx, browser, w, "document.getElementById('p')")
          try await ctx.waitUntil("the logins' list", timeout: 10) { passwords.controller.suggestions[tab]?.visible == true }
        }
        @MainActor func waiting(row: Int, after started: Int) async throws {
          try await ctx.waitUntil("the glyph on row \(row), its wait going", timeout: 5) {
            ListTouchIDProbe.glyphRow(in: w) == row && touchID.started > started && touchID.current?.isWaiting == true
          }
        }
        @MainActor func filled(_ user: String) async -> Bool {
          await ctx.poll(timeout: 10) {
            (try? await ctx.js(browser, "document.getElementById('u').value + '|' + document.getElementById('p').value").string) == "\(user)|e2e-pass-\(user.dropFirst(4))"
          }
        }

        try await ctx.step("no Touch ID on this Mac: ⏎ on the highlighted row, as before; no wait") {
          touchID.available = false
          try await open()
          _ = await ctx.poll(timeout: 0.9) { ListTouchIDProbe.glyphRow(in: w) != nil || touchID.started > 0 }
          ctx.expect(ListTouchIDProbe.glyphRow(in: w) == nil && touchID.started == 0, "⏎, no glyph, no wait")
          try await E2EWindowHelpers.captureBothAppearances(ctx, w, "list-touchid-login-before", always: true)
          passwords.controller.hide(tabID: tab)
          touchID.available = true
        }

        try await ctx.step("the first login: the glyph in ⏎'s place, its wait after the list's first half second; no touch, nothing filled") {
          try await open()
          try await waiting(row: 0, after: 0)
          // The first wait, before macOS has drawn once: its view starts empty, so the row keeps ⏎ until it has painted.
          ctx.expect(ListTouchIDProbe.slotDrawsSomething(in: w), "the slot isn't empty as the first wait starts")
          try await ctx.waitUntil("the glyph once painted, ⏎ gone", timeout: 3) {
            ListTouchIDProbe.glyphView(in: w)?.showsNothing == false && ListTouchIDProbe.slotDrawsSomething(in: w)
          }
          try ListTouchIDProbe.checkFits(ctx, in: w)
          try await E2EWindowHelpers.captureBothAppearances(ctx, w, "list-touchid-login-after", always: true)
          _ = await ctx.poll(timeout: 0.6) {
            if !touchID.sheetReasons.isEmpty { return true }
            return (try? await ctx.js(browser, "document.getElementById('u').value + document.getElementById('p').value").string) != ""
          }
          let empty = try await ctx.js(browser, "document.getElementById('u').value + document.getElementById('p').value")
          ctx.expectEqual(empty.string, "", "no touch, no fill")
          ctx.expect(touchID.sheetReasons.isEmpty, "nothing asked")
        }

        try await ctx.step("↓: the glyph moves to the next login at once, the same picture as the live one, a new wait for it; a touch fills that login with no sheet") {
          let live = try ctx.unwrap(ListTouchIDProbe.glyphDrawing(in: w), "the live glyph's drawing")
          let started = touchID.started
          passwords.controller.highlight(tabID: tab, index: 1)
          try await ctx.waitUntil("the glyph on the next row", timeout: 2) { ListTouchIDProbe.glyphRow(in: w) == 1 }
          // Before its wait starts (the settle), the row shows the glyph at rest: it must draw what the live one drew.
          ctx.expect(touchID.current?.isWaiting != true, "still settling: the glyph at rest")
          let resting = try ctx.unwrap(ListTouchIDProbe.glyphDrawing(in: w), "the resting glyph's drawing")
          ctx.expect(resting.matches(live), "the glyph at rest draws what the live one drew", "\(resting) vs \(live)")
          try await waiting(row: 1, after: started)
          // The new wait's view starts empty and paints a moment later, as macOS's does: the glyph doesn't blink out.
          let starting = try ctx.unwrap(ListTouchIDProbe.glyphDrawing(in: w), "the glyph as its wait starts")
          ctx.expect(starting.matches(live), "as the wait starts, the glyph still draws what the live one drew", "\(starting) vs \(live)")
          // Until the live view has painted, its copy stands in for it; then the live view alone: never both at once
          // (two translucent glyphs read redder).
          var samples = 0
          let sawBoth = await ctx.poll(timeout: 0.8, interval: 0.02) {
            samples += 1
            return ListTouchIDProbe.glyphView(in: w)?.showsTwoPictures == true
          }
          ctx.expect(!sawBoth, "never the copy and the live glyph at once (\(samples) looks)")
          touchID.touch(recognized: true)
          let bob = await filled("e2e-bob")
          ctx.expect(bob, "bob's login filled")
          ctx.expect(touchID.sheetReasons.isEmpty, "no sheet", "\(touchID.sheetReasons)")
          try await ctx.waitUntil("the list goes", timeout: 5) { passwords.controller.suggestions[tab]?.visible != true }
        }

        try await ctx.step("a name longer than the row: it's cut short clear of the glyph, which keeps 10 pt above and below") {
          try await open()
          let started = touchID.started
          passwords.controller.highlight(tabID: tab, index: 2)
          try await waiting(row: 2, after: started)
          try ListTouchIDProbe.checkFits(ctx, in: w)
          try await E2EWindowHelpers.captureBothAppearances(ctx, w, "list-touchid-login-long", always: true)
          passwords.controller.hide(tabID: tab)
        }

        try await ctx.step("Esc: the list goes and its wait ends; nothing filled") {
          let started = touchID.started
          try await open()
          try await waiting(row: 0, after: started)
          let wait = try ctx.unwrap(touchID.current, "the wait")
          passwords.controller.hide(tabID: tab)
          try await ctx.waitUntil("the wait ended", timeout: 3) { !wait.isWaiting }
          touchID.touch(recognized: true)
          _ = await ctx.poll(timeout: 0.5) {
            (try? await ctx.js(browser, "document.getElementById('u').value + document.getElementById('p').value").string) != ""
          }
          let empty = try await ctx.js(browser, "document.getElementById('u').value + document.getElementById('p').value")
          ctx.expectEqual(empty.string, "", "a touch after Esc fills nothing")
        }

        try await ctx.step("⏎ on a login: Dew's card over the page, its strip waits; a touch fills it, no macOS prompt") {
          let started = touchID.started
          try await open()
          try await waiting(row: 0, after: started)
          let sheets = touchID.sheetReasons.count, listWaits = touchID.started
          passwords.controller.selectRow(tabID: tab, index: 0)
          try await cardWaits(after: listWaits)
          ctx.expect(passwords.controller.suggestions[tab]?.visible != true, "the list went")
          let unfilled = try await ctx.js(browser, "document.getElementById('u').value + document.getElementById('p').value")
          ctx.expectEqual(unfilled.string, "", "nothing filled before the touch")
          try await waitCardPainted(ctx, touchID, in: w, "fill-card-login")
          try await E2EWindowHelpers.captureBothAppearances(ctx, w, "fill-card-login", always: true)
          touchID.touch(recognized: true)
          let ann = await filled("e2e-ann")
          ctx.expect(ann, "ann's login filled")
          ctx.expectEqual(touchID.sheetReasons.count, sheets, "no macOS prompt")
          try await ctx.waitUntil("the card goes", timeout: 5) { app.cards.top == nil }
        }

        try await ctx.step("Use Password on the card: macOS's prompt, and its yes fills") {
          try await open()
          let sheets = touchID.sheetReasons.count, started = touchID.started
          passwords.controller.selectRow(tabID: tab, index: 1)
          try await cardWaits(after: started)
          let way = try await ctx.visibleControl("modal.fill.usePassword", in: w, "Use Password")
          await E2EInput.click(at: NSPoint(x: way.midX, y: way.midY), in: w)
          let bob = await filled("e2e-bob")
          ctx.expect(bob, "bob's login filled")
          ctx.expectEqual(touchID.sheetReasons.count, sheets + 1, "macOS's prompt asked once")
          try await ctx.waitUntil("the card goes", timeout: 5) { app.cards.top == nil }
        }

        try await ctx.step("Esc on the card: no fill and no prompt; a touch after it fills nothing") {
          try await open()
          let sheets = touchID.sheetReasons.count, started = touchID.started
          passwords.controller.selectRow(tabID: tab, index: 0)
          try await cardWaits(after: started)
          let wait = try ctx.unwrap(touchID.current, "the card's wait")
          app.cards.topList.dismiss()
          try await ctx.waitUntil("the card and its wait went", timeout: 5) { app.cards.top == nil && !wait.isWaiting }
          touchID.touch(recognized: true)
          _ = await ctx.poll(timeout: 0.6) {
            if touchID.sheetReasons.count != sheets { return true }
            return (try? await ctx.js(browser, "document.getElementById('u').value + document.getElementById('p').value").string) != ""
          }
          let empty = try await ctx.js(browser, "document.getElementById('u').value + document.getElementById('p').value")
          ctx.expectEqual(empty.string, "", "nothing filled")
          ctx.expectEqual(touchID.sheetReasons.count, sheets, "no prompt")
        }

        // Dew going to the back blurs the field (its list closes); coming back focuses it again with no click of the
        // person's, and the list opens anew on the same field: theirs still, so it waits for Touch ID again.
        try await ctx.step("the list open again on the person's field with no click (Dew back in front): the glyph waits again, and a touch fills") {
          let started = touchID.started
          try await open()
          try await waiting(row: 0, after: started)
          // What the page sees as Dew goes to the back (the field's focus leaves the window: no other element takes it)
          // and comes back (the same field's focus again): a background run's app is never in front, so the two focus
          // events are sent to the field as the window would.
          _ = try await ctx.js(browser, "(document.getElementById('p').dispatchEvent(new FocusEvent('focusout', {relatedTarget: null})), true)")
          try await ctx.waitUntil("the list closes with the field's focus", timeout: 3) { passwords.controller.suggestions[tab]?.visible != true }
          try await UISuites().windowAtRest(ctx, "list closed after focusout", in: w)
          let again = touchID.started
          _ = try await ctx.js(browser, "(document.getElementById('p').dispatchEvent(new FocusEvent('focusin', {bubbles: true})), true)")
          try await ctx.waitUntil("the list opens again, no click", timeout: 5) { passwords.controller.suggestions[tab]?.visible == true }
          try await waiting(row: 0, after: again)
          touchID.touch(recognized: true)
          let ann = await filled("e2e-ann")
          ctx.expect(ann, "ann's login filled from the list opened again")
        }

        try await ctx.step("⏎ on a login, then the page reloads: the card goes with it, answered no, and nothing fills") {
          try await open()
          let started = touchID.started
          passwords.controller.selectRow(tabID: tab, index: 0)
          try await cardWaits(after: started)
          browser.reload(ignoringCache: false)
          try await ctx.waitUntil("the card goes with its page", timeout: 5) { !fillCardShows() }
          try await ctx.waitForJS(browser, "window.__ready === true", timeout: 15)
          touchID.touch(recognized: true)
          _ = await ctx.poll(timeout: 0.6) {
            (try? await ctx.js(browser, "document.getElementById('u').value + document.getElementById('p').value").string) != ""
          }
          let empty = try await ctx.js(browser, "document.getElementById('u').value + document.getElementById('p').value")
          ctx.expectEqual(empty.string, "", "nothing filled on the new page")
        }

        try await ctx.step("the person clicks one field and the page moves focus to another: no wait there") {
          let started = touchID.started
          try await open()
          try await waiting(row: 0, after: started)
          // Real-timer wait past PasswordsController.focusInputWindow (1 s) so the earlier click no longer counts.
          await ctx.sleep(1.3)
          let moved = touchID.started
          // A background run's page isn't focused, so a script's focus() fires no focus event: send the one it would.
          _ = try await ctx.js(browser, "(function(){ var u = document.getElementById('u'); u.focus(); u.dispatchEvent(new FocusEvent('focusin', {bubbles: true})); return true; })()")
          try await ctx.waitUntil("the list on the field the page focused", timeout: 5) {
            passwords.controller.suggestions[tab]?.visible == true && passwords.controller.suggestions[tab]?.field == .username
          }
          _ = await ctx.poll(timeout: 1.0) {
            ListTouchIDProbe.glyphRow(in: w) != nil || (touchID.started > moved && touchID.current?.isWaiting == true)
          }
          ctx.expect(ListTouchIDProbe.glyphRow(in: w) == nil, "⏎, no glyph")
          ctx.expect(touchID.started == moved || touchID.current?.isWaiting != true, "no wait for it")
          passwords.controller.hide(tabID: tab)
        }

        try await ctx.step("on a new page the page focuses a field itself, then the person clicks another: that one waits") {
          // A new page: no field of it is the person's yet.
          _ = try await ctx.js(browser, "(window.__beforeReload = true)")
          browser.reload(ignoringCache: false)
          try await ctx.waitForJS(browser, "!window.__beforeReload && window.__ready === true", timeout: 15)
          try await ctx.waitUntil("login fields", timeout: 10) { passwords.controller.tabsWithLoginFields.contains(tab) }
          // Real-timer wait past PasswordsController.focusInputWindow (1 s) so the previous step's click no longer counts.
          await ctx.sleep(1.3)
          // A background run's page isn't focused, so a script's focus() fires no focus event: send the one it would.
          // The password field, autofocused: its list hangs under it, clear of the username field the person then clicks.
          _ = try await ctx.js(browser, "(function(){ var p = document.getElementById('p'); p.focus(); p.dispatchEvent(new FocusEvent('focusin', {bubbles: true})); return true; })()")
          try await ctx.waitUntil("the list on the autofocused field", timeout: 5) { passwords.controller.suggestions[tab]?.visible == true }
          _ = await ctx.poll(timeout: 0.9) { ListTouchIDProbe.glyphRow(in: w) != nil }
          ctx.expect(ListTouchIDProbe.glyphRow(in: w) == nil, "autofocus: no glyph")
          let started = touchID.started
          try await clickInPage(ctx, browser, w, "document.getElementById('u')")
          try await ctx.waitUntil("the list on the field the person clicked", timeout: 5) {
            passwords.controller.suggestions[tab]?.visible == true && passwords.controller.suggestions[tab]?.field == .username
          }
          try await waiting(row: 0, after: started)
          touchID.touch(recognized: true)
          let ann = await filled("e2e-ann")
          ctx.expect(ann, "the person's field: a touch fills")
        }

        try await ctx.step("no Touch ID in Dew: ⏎ asks with macOS's prompt, as before, and no card") {
          // Without Touch ID a fill shares the lists' unlock, which is for the app's run: one an earlier test opened (the
          // cards test's Settings) would still be open, and the fill would ask nothing. This fill's yes opens it in turn.
          passwords.managerUnlock.lock()
          touchID.available = false
          defer { touchID.available = true; passwords.managerUnlock.lock() }
          try await open()
          let sheets = touchID.sheetReasons.count
          passwords.controller.selectRow(tabID: tab, index: 0)
          let ann = await filled("e2e-ann")
          ctx.expect(ann, "ann's login filled")
          ctx.expectEqual(touchID.sheetReasons.count, sheets + 1, "macOS's prompt asked once")
          ctx.expect(!fillCardShows(), "no card")
        }

        try await ctx.step("a one-time code's card says what it fills") {
          let login = try ctx.unwrap(passwords.controller.allCredentials().first { $0.username == "e2e-ann" }, "ann's login")
          let started = touchID.started
          let ask = FillAsk.code(login, reason: "fill your one-time code")
          ctx.expect(passwords.presentFillAsk(ask, tab), "shown over the page")
          try await cardWaits(after: started)
          try await waitCardPainted(ctx, touchID, in: w, "fill-card-code")
          try await E2EWindowHelpers.captureBothAppearances(ctx, w, "fill-card-code", always: true)
          app.cards.topList.dismiss()
          let answer = await ask.answer()
          ctx.expect(!answer, "Esc is no")
        }

        try await ctx.step("More Passwords keeps ⏎ and no wait; Touch ID giving up brings ⏎ back on a login") {
          let started = touchID.started
          try await open()
          try await waiting(row: 0, after: started)
          passwords.controller.highlight(tabID: tab, index: 3)
          try await ctx.waitUntil("no glyph on More Passwords", timeout: 2) { ListTouchIDProbe.glyphRow(in: w) == nil }
          try await ctx.waitUntil("no wait", timeout: 2) { touchID.current?.isWaiting != true }
          let again = touchID.started
          passwords.controller.highlight(tabID: tab, index: 0)
          try await waiting(row: 0, after: again)
          touchID.touch(recognized: false)
          try await ctx.waitUntil("⏎ back: no glyph", timeout: 3) { ListTouchIDProbe.glyphRow(in: w) == nil }
          passwords.controller.highlight(tabID: tab, index: 1)
          _ = await ctx.poll(timeout: 0.9) { ListTouchIDProbe.glyphRow(in: w) != nil || touchID.current?.isWaiting == true }
          ctx.expect(ListTouchIDProbe.glyphRow(in: w) == nil && touchID.current?.isWaiting != true, "not again in this list")
          let empty = try await ctx.js(browser, "document.getElementById('u').value + document.getElementById('p').value")
          ctx.expectEqual(empty.string, "", "nothing filled")
          passwords.controller.hide(tabID: tab)
        }

        try await ctx.step("a card: nothing highlighted as the list opens; highlighted, the glyph and its wait; a touch fills it with no sheet") {
          let card = SavedCard(number: "4242424242424242", nickname: "Personal", expMonth: 4, expYear: 2028)
          try autofill.controller.store.saveCard(card, secret: CardSecret(number: "4242424242424242", nameOnCard: "Jane Appleseed"))
          autofill.controller.storeDidChange()
          let payURL = try ctx.fixture("/autofill/e2e-payment.html")
          let payID = await d.e2eCreateTab(url: payURL, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
          let pay = try ctx.unwrap(UUID(uuidString: payID), "tab id")
          ctx.onCleanup { await d.e2eCloseTab(id: payID) }
          try await ctx.waitUntil("payment page displayed", timeout: 10) { ctx.isDisplayed(d, w, payID) }
          let page = try ctx.unwrap(d.e2eBrowser(tabID: payID), "page browser")
          try await ctx.waitForJS(page, "window.__ready === true && !!window.__dewAutofill", timeout: 15)
          try await UISuites().windowAtRest(ctx, "payment page at rest", in: w)
          // A cards' list opened anew (Touch ID is read once per list).
          @MainActor func openCards() async throws {
            _ = try await ctx.js(page, "(document.getElementById('num').blur(), true)")
            try await ctx.waitUntil("cards list hidden", timeout: 3) { autofill.controller.suggestions[pay]?.visible != true }
            var shown = false
            for attempt in 1...2 where !shown {
              try await clickInPage(ctx, page, w, "document.getElementById('num')")
              shown = await ctx.poll(timeout: 5) { autofill.controller.suggestions[pay]?.visible == true }
              ctx.log("click \(attempt) on #num: list \(shown)")
            }
            try await ctx.waitUntil("the cards' list", timeout: 5) { autofill.controller.suggestions[pay]?.visible == true }
          }
          // As before (no Touch ID in Dew): ⏎ on the highlighted card.
          touchID.available = false
          try await openCards()
          _ = await ctx.poll(timeout: 0.9) { ListTouchIDProbe.glyphRow(in: w) != nil }
          ctx.expect(ListTouchIDProbe.glyphRow(in: w) == nil, "nothing highlighted: no glyph")
          try await E2EWindowHelpers.captureBothAppearances(ctx, w, "list-touchid-card-before", always: true) {
            autofill.controller.highlight(tabID: pay, index: 0)
            try await UISuites().windowAtRest(ctx, "highlighted card at rest", in: w)
          }
          autofill.controller.hide(tabID: pay)
          touchID.available = true
          try await openCards()
          try await UISuites().windowAtRest(ctx, "cards list at rest", in: w)
          let started = touchID.started
          autofill.controller.highlight(tabID: pay, index: 0)
          try await waiting(row: 0, after: started)
          try ListTouchIDProbe.checkFits(ctx, in: w)
          try await E2EWindowHelpers.captureBothAppearances(ctx, w, "list-touchid-card-after", always: true)
          let sheets = touchID.sheetReasons.count
          touchID.touch(recognized: true)
          let done = try await ctx.waitForJS(page, """
            (function () { var v = function (id) { return document.getElementById(id).value; };
              return v('num') === '4242424242424242' && v('holder') === 'Jane Appleseed' && v('cvc') === ''; })()
            """, timeout: 10)
          ctx.expect(done.truthy, "the card filled, security code empty")
          ctx.expectEqual(touchID.sheetReasons.count, sheets, "no sheet")

          // ⏎ on the card: Dew's card asks; a touch fills it, no macOS prompt.
          _ = try await ctx.js(page, "(function(){ ['num', 'holder', 'cvc'].forEach(function (id) { var f = document.getElementById(id); f.value = ''; f.blur(); }); return true; })()")
          try await ctx.waitUntil("cards list hidden", timeout: 3) { autofill.controller.suggestions[pay]?.visible != true }
          var again = false
          for _ in 1...2 where !again {
            try await clickInPage(ctx, page, w, "document.getElementById('num')")
            again = await ctx.poll(timeout: 5) { autofill.controller.suggestions[pay]?.visible == true }
          }
          try await ctx.waitUntil("the cards' list again", timeout: 5) { autofill.controller.suggestions[pay]?.visible == true }
          autofill.controller.highlight(tabID: pay, index: 0)
          try await ctx.waitUntil("card highlighted", timeout: 3) { autofill.controller.suggestions[pay]?.selectedIndex == 0 }
          try await waitUntilAutofillAccepts(ctx, autofill, tab: pay)
          let picked = touchID.started
          autofill.controller.selectRow(tabID: pay, index: 0)
          try await cardWaits(after: picked)
          try await waitCardPainted(ctx, touchID, in: w, "fill-card-card")
          try await E2EWindowHelpers.captureBothAppearances(ctx, w, "fill-card-card", always: true)
          touchID.touch(recognized: true)
          let refilled = try await ctx.waitForJS(page, "document.getElementById('num').value === '4242424242424242'", timeout: 10)
          ctx.expect(refilled.truthy, "the card filled from Dew's card")
          ctx.expectEqual(touchID.sheetReasons.count, sheets, "still no macOS prompt")
          try await ctx.waitUntil("the card goes", timeout: 5) { app.cards.top == nil }
        }
        // Every glyph touched sat on screen at the size macOS draws its own Touch ID view at (it cancels at any other).
        ctx.expect(ScriptedTouchIDAuthenticator.systemSize(.small).width > 0, "macOS's view has a size to check against")
        ctx.expect(touchID.sizeMismatches.isEmpty, "every touched glyph at macOS's own size", "\(touchID.sizeMismatches)")
        // A finger macOS doesn't know: its view's shake is Dew's damped one, not macOS's linear ±10 pt sweep (made the way
        // the app makes the view; never asked, so no prompt).
        let shakeWindow = NSWindow(contentRect: CGRect(x: -4000, y: -4000, width: 120, height: 120), styleMask: [.borderless],
                                   backing: .buffered, defer: false)
        let systemView = SystemEmbeddedTouchID.systemView(context: LAContext(), controlSize: .small)
        systemView.wantsLayer = true
        systemView.frame = CGRect(x: 40, y: 40, width: 32, height: 32)
        shakeWindow.contentView?.addSubview(systemView)
        let reduceMotion = Motion.reduceMotionOverride, animationsAllowed = Motion.animationsAllowed
        defer { Motion.reduceMotionOverride = reduceMotion; Motion.animationsAllowed = animationsAllowed }
        Motion.reduceMotionOverride = true
        systemView.layer?.add(CAKeyframeAnimation(keyPath: "position.x"), forKey: "shake")
        ctx.expectEqual((systemView.layer?.animation(forKey: "shake") as? CAKeyframeAnimation)?.keyPath, "opacity",
                        "under Reduce Motion, a dip in opacity, no move")
        systemView.layer?.removeAllAnimations()
        Motion.reduceMotionOverride = false
        Motion.animationsAllowed = false
        systemView.layer?.add(CAKeyframeAnimation(keyPath: "position.x"), forKey: "shake")
        ctx.expectEqual((systemView.layer?.animation(forKey: "shake") as? CAKeyframeAnimation)?.keyPath, "opacity",
                        "with Allow Animations off, a dip in opacity, no move")
        systemView.layer?.removeAllAnimations()
        Motion.animationsAllowed = true
        let macOSShake = CAKeyframeAnimation(keyPath: "position.x")
        macOSShake.values = [0, 10, -10, 10, 0]
        macOSShake.isAdditive = true
        macOSShake.duration = 0.35
        systemView.layer?.add(macOSShake, forKey: "shake")
        ListTouchIDProbe.checkShake(ctx, systemView.layer?.animation(forKey: "shake"), "as macOS adds it")
        // macOS's own trigger, where this macOS has it (not public: the check alone calls it).
        let trigger = NSSelectorFromString("_shakeAuthenticationView")
        if systemView.responds(to: trigger) {
          systemView.layer?.removeAllAnimations()
          systemView.perform(trigger)
          ListTouchIDProbe.checkShake(ctx, systemView.layer?.animation(forKey: "shake"), "macOS's own shake")
        } else {
          ctx.log("this macOS's Touch ID view has no _shakeAuthenticationView: checked as it adds the shake only")
        }
        // macOS's live view isn't clipped (its failure animation moves past its circle); Dew's own picture is, round.
        let systemGlyph = TouchIDGlyph(content: LAAuthenticationView(context: LAContext(), controlSize: .small), size: 32)
        ctx.expect(systemGlyph.layer?.masksToBounds == false, "macOS's live glyph isn't clipped")
        ctx.expect(TouchIDGlyph.resting(size: 32).layer?.masksToBounds == true, "Dew's own glyph is, round")
      }

      // ⏎ typed in the field (the app in front), as the person does: the list goes as Dew's card shows and stays gone, so
      // one Touch ID glyph waits, the card's. A finger Touch ID doesn't know shakes the glyph that waits: the list's
      // alone, then the card's; the one that makes Touch ID give up still shakes before the card moves on.
      s.test("list touch: ⏎ typed on a highlighted login closes the list for good, the card's glyph alone waits, a wrong finger shakes the glyph that waits, Use Password once Touch ID gives up",
             timeout: 90, requires: web) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let passwords = try ctx.unwrap(system.passwords, "PasswordsSystem wired")
        try ctx.require(PasswordsSystem.usesTestStore, "E2E uses the in-memory store (never the Keychain)")
        if let extensions = system.extensions, extensions.currentPasswordManager != ExtensionDefaults.builtIn {
          extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
        }
        try await ctx.waitUntil("Dew is the default password manager", timeout: 3) { passwords.controller.isActive }
        let touchID = ScriptedTouchIDAuthenticator()
        let original = passwords.authenticator
        passwords.authenticator = touchID
        let reduceMotion = Motion.reduceMotionOverride, animationsAllowed = Motion.animationsAllowed
        Motion.reduceMotionOverride = false
        Motion.animationsAllowed = true
        let url = try ctx.fixture("/passwords/login.html")
        let host = try ctx.unwrap(url.host, "the page's host")
        for user in ["e2e-ann", "e2e-bob"] {
          try passwords.controller.store.save(host: host, username: user, password: "e2e-pass-\(user.dropFirst(4))", label: "")
        }
        passwords.controller.storeDidChange()
        ctx.onCleanup {
          passwords.authenticator = original
          Motion.reduceMotionOverride = reduceMotion
          Motion.animationsAllowed = animationsAllowed
          for user in ["e2e-ann", "e2e-bob"] { try? passwords.controller.store.delete(host: host, username: user) }
          passwords.controller.storeDidChange()
          passwords.managerUnlock.lock()
        }
        @MainActor func fillCardShows() -> Bool { if case .fillAsk? = app.cards.top { return true } else { return false } }
        @MainActor func shakes(_ layer: CALayer?) -> Bool {
          (layer?.animation(forKey: DewShake.key) as? CAKeyframeAnimation)?.keyPath == "position.x"
        }
        let tabID = await d.e2eCreateTab(url: url, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
        let tab = try ctx.unwrap(UUID(uuidString: tabID), "tab id")
        ctx.onCleanup { await d.e2eCloseTab(id: tabID) }
        try await ctx.waitUntil("login page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
        let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "page browser")
        try await ctx.waitForJS(browser, "window.__ready === true", timeout: 15)
        try await ctx.waitUntil("login fields", timeout: 10) { passwords.controller.tabsWithLoginFields.contains(tab) }

        try await clickInPage(ctx, browser, w, "document.getElementById('u')")
        try await ctx.waitUntil("the logins' list", timeout: 10) { passwords.controller.suggestions[tab]?.visible == true }
        try await ctx.waitUntil("the glyph on the first login, its wait going", timeout: 5) {
          ListTouchIDProbe.glyphRow(in: w) == 0 && touchID.current?.isWaiting == true
        }

        try await ctx.step("the list alone: a wrong finger shakes its glyph (Dew's shake), and it keeps waiting") {
          let wait = try ctx.unwrap(touchID.current, "the list's wait")
          touchID.wrongFinger()
          ctx.expect(shakes(wait.liveLayer), "Dew's shake on the list's glyph")
          ctx.expect(wait.isWaiting && ListTouchIDProbe.glyphRow(in: w) == 0, "still waiting")
        }

        try await ctx.step("⏎ typed: the list goes as the card shows and stays gone; only the card's glyph waits") {
          _ = try await ctx.js(browser, """
            (window.__ev = [], ['focusin', 'focusout'].forEach(function (t) { document.addEventListener(t, function (e) {
              window.__ev.push(t + ':' + ((e.target && e.target.id) || '?') + '@' + Math.round(performance.now())); }, true); }),
             ['focus', 'blur'].forEach(function (t) { window.addEventListener(t, function () {
              window.__ev.push('window-' + t + '@' + Math.round(performance.now())); }); }), true)
            """)
          let listWait = try ctx.unwrap(touchID.current, "the list's wait")
          let listWaits = touchID.started
          await E2EInput.press(.returnKey, in: w)
          var samples: [String] = []
          var together: [String] = []
          _ = await ctx.poll(timeout: 2.0, interval: 0.05) {
            let list = passwords.controller.suggestions[tab]?.visible == true
            let listGlyph = ListTouchIDProbe.glyphRow(in: w) != nil
            let card = fillCardShows()
            let line = "\(samples.count * 50) ms: list \(list), list glyph \(listGlyph), card \(card), waits \(touchID.started)"
            samples.append(line)
            if card && (list || listGlyph) {
              together.append(line)
              return true
            }
            return false
          }
          ctx.log(samples.joined(separator: "\n"))
          ctx.log("page: " + ((try? await ctx.js(browser, "window.__ev.join(' ')").string) ?? "?"))
          ctx.expect(fillCardShows(), "Dew's card shows")
          ctx.expect(together.isEmpty, "never the list beside the card", together.joined(separator: "; "))
          ctx.expect(!listWait.isWaiting, "the list's wait ended")
          try await ctx.waitUntil("the card's wait going", timeout: 5) { touchID.started > listWaits && touchID.current?.isWaiting == true }
          ctx.expectEqual(touchID.started, listWaits + 1, "one more wait: the card's alone")
        }

        // Dew going to the back and coming back (another app, macOS's prompt) with the card up: the field's focus leaves
        // and comes back with no click, which opens the person's list again on its own; not under a card.
        try await ctx.step("with the card up, the field's focus leaves and comes back (Dew back in front): the list stays closed") {
          let waits = touchID.started
          _ = try await ctx.js(browser, "(document.getElementById('u').dispatchEvent(new FocusEvent('focusout', {relatedTarget: null})), true)")
          try await UISuites().windowAtRest(ctx, "after focusout under card", in: w)
          _ = try await ctx.js(browser, "(document.getElementById('u').dispatchEvent(new FocusEvent('focusin', {bubbles: true})), true)")
          let opened = await ctx.poll(timeout: 1.5) {
            passwords.controller.suggestions[tab]?.visible == true || ListTouchIDProbe.glyphRow(in: w) != nil
          }
          ctx.expect(!opened, "no list beside the card")
          ctx.expect(fillCardShows(), "the card still up")
          try await ctx.waitUntil("the card's wait going", timeout: 5) { touchID.current?.isWaiting == true }
          ctx.log("waits since: \(touchID.started - waits)")
          // A focus change under the card makes its fill stale (checked again when filling): a fresh pick for the next step.
          app.cards.topList.dismiss()
          try await ctx.waitUntil("the card gone", timeout: 5) { app.cards.top == nil }
          try await clickInPage(ctx, browser, w, "document.getElementById('u')")
          try await ctx.waitUntil("the logins' list", timeout: 10) { passwords.controller.suggestions[tab]?.visible == true }
          try await ctx.waitUntil("its glyph waiting", timeout: 5) { ListTouchIDProbe.glyphRow(in: w) == 0 && touchID.current?.isWaiting == true }
          let listWaits = touchID.started
          await E2EInput.press(.returnKey, in: w)
          try await ctx.waitUntil("a new card waiting", timeout: 5) {
            fillCardShows() && touchID.started > listWaits && touchID.current?.isWaiting == true
          }
        }

        try await ctx.step("the card: a wrong finger shakes its glyph; the one that makes Touch ID give up shakes too before macOS's prompt") {
          let wait = try ctx.unwrap(touchID.current, "the card's wait")
          touchID.wrongFinger()
          ctx.expect(shakes(wait.liveLayer), "Dew's shake on the card's glyph")
          ctx.expect(wait.isWaiting, "still waiting")
          let sheets = touchID.sheetReasons.count
          touchID.wrongFinger()
          touchID.touch(recognized: false)
          // Mid-shake check (DewShake runs ~0.35 s): verify the glyph stays mounted through its shake.
          await ctx.sleep(0.15)
          ctx.expect(wait.view.window != nil && shakes(wait.liveLayer), "the glyph stays through its shake")
          // Then the strip is one "Use Password" row, no glyph; nothing opens until the person picks it (⏎).
          try await ctx.waitUntil("the Use Password row", timeout: 5) { ScriptedTouchIDAuthenticator.showsPasswordRow(in: w) }
          _ = await ctx.poll(timeout: 0.6) { touchID.sheetReasons.count != sheets }
          ctx.expectEqual(touchID.sheetReasons.count, sheets, "nothing opens by itself")
          try await E2EWindowHelpers.captureBothAppearances(ctx, w, "fill-card-gave-up", always: true)
          await E2EInput.press(.returnKey, in: w)
          let filled = await ctx.poll(timeout: 10) {
            (try? await ctx.js(browser, "document.getElementById('u').value").string) == "e2e-ann"
          }
          ctx.expect(filled, "macOS's prompt's yes filled")
          ctx.expectEqual(touchID.sheetReasons.count, sheets + 1, "then macOS's prompt, once")
        }
      }

      // The lists' own picks ask in Dew's card too (the list has closed by then): a fill from Search credentials or the
      // cards list over the page it fills, a copy of a password or card number over the window's page, read only after
      // the yes and copied concealed. Use Password and no Touch ID in Dew ask with macOS's prompt, as before.
      s.test("lists ask in Dew's card: a pick in Search credentials or the cards list fills from it, a copy of a password or card number copies on a touch, Esc copies nothing, Use Password and no Touch ID ask with macOS's prompt",
             timeout: 150, requires: web) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let passwords = try ctx.unwrap(system.passwords, "PasswordsSystem wired")
        let autofill = try ctx.unwrap(passwords.autofill, "AutofillSystem wired")
        try ctx.require(PasswordsSystem.usesTestStore && autofill.controller.store is InMemoryAutofillStore,
                        "E2E uses the in-memory stores (never the Keychain)")
        if let extensions = system.extensions, extensions.currentPasswordManager != ExtensionDefaults.builtIn {
          extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
        }
        try await ctx.waitUntil("Dew is the default password manager", timeout: 3) { passwords.controller.isActive && autofill.controller.isActive }
        let touchID = ScriptedTouchIDAuthenticator()
        let original = passwords.authenticator
        passwords.authenticator = touchID
        let url = try ctx.fixture("/passwords/login.html")
        let host = try ctx.unwrap(url.host, "the page's host")
        for user in ["e2e-ann", "e2e-bob"] {
          try passwords.controller.store.save(host: host, username: user, password: "e2e-pass-\(user.dropFirst(4))", label: "")
        }
        passwords.controller.storeDidChange()
        for card in autofill.controller.allCards() { autofill.delete(card) }
        let card = SavedCard(number: "4242424242424242", nickname: "Personal", expMonth: 4, expYear: 2028)
        try autofill.controller.store.saveCard(card, secret: CardSecret(number: "4242424242424242", nameOnCard: "Jane Appleseed"))
        autofill.controller.storeDidChange()
        ctx.onCleanup {
          passwords.authenticator = original
          for user in ["e2e-ann", "e2e-bob"] { try? passwords.controller.store.delete(host: host, username: user) }
          passwords.controller.storeDidChange()
          for card in autofill.controller.allCards() { autofill.delete(card) }
          NSPasteboard.general.clearContents()
          system.env.modals.dismiss()
          // Without Touch ID in Dew a copy opens the lists' shared unlock: it mustn't answer a later test's prompt.
          passwords.managerUnlock.lock()
        }
        @MainActor func cardShows() -> FillAsk? { if case .fillAsk(let ask)? = app.cards.top { return ask } else { return nil } }
        @MainActor func cardWaits(after started: Int) async throws -> FillAsk {
          try await ctx.waitUntil("Dew's card over the page, its strip waiting", timeout: 5) {
            cardShows() != nil && touchID.started > started && touchID.current?.isWaiting == true
          }
          return try ctx.unwrap(cardShows(), "the card")
        }
        /// The list modal's top row, clicked as the person's pick (it closes the list, then acts).
        @MainActor func pickTop(_ modal: Modal?) async throws {
          if let modal { system.env.modals.present(modal, keyboardShortcut: false) }
          @MainActor func list() -> ModalSearchList? {
            func find(_ view: NSView) -> ModalSearchList? {
              if let list = view as? ModalSearchList { return list }
              return view.subviews.lazy.compactMap(find).first
            }
            return w.contentView.flatMap(find)
          }
          try await ctx.waitUntil("the list placed", timeout: 5) { (list()?.frame.height ?? 0) > 0 }
          try await UISuites().windowAtRest(ctx, "list modal at rest", in: w)
          func rows(_ view: NSView) -> [ModalSearchList.Row] {
            (view as? ModalSearchList.Row).map { [$0] } ?? view.subviews.flatMap(rows)
          }
          let shown = rows(try ctx.unwrap(list(), "the list")).filter { !$0.isHiddenOrHasHiddenAncestor }
          let top = try ctx.unwrap(shown.max { $0.convert($0.bounds, to: nil).midY < $1.convert($1.bounds, to: nil).midY }, "a row")
          let frame = top.convert(top.bounds, to: nil)
          await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.midY), in: w)
          try await ctx.waitUntil("the list closed", timeout: 5) { list() == nil }
        }
        @MainActor func copied() -> String? { NSPasteboard.general.string(forType: .string) }

        let tabID = await d.e2eCreateTab(url: url, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
        let tab = try ctx.unwrap(UUID(uuidString: tabID), "tab id")
        ctx.onCleanup { await d.e2eCloseTab(id: tabID) }
        try await ctx.waitUntil("login page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
        let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "page browser")
        try await ctx.waitForJS(browser, "window.__ready === true", timeout: 15)
        try await ctx.waitUntil("login fields", timeout: 10) { passwords.controller.tabsWithLoginFields.contains(tab) }
        @MainActor func filled(_ user: String) async -> Bool {
          await ctx.poll(timeout: 10) {
            (try? await ctx.js(browser, "document.getElementById('u').value + '|' + document.getElementById('p').value").string) == "\(user)|e2e-pass-\(user.dropFirst(4))"
          }
        }
        @MainActor func clearLogin() async throws {
          _ = try await ctx.js(browser, "(function(){ ['u', 'p'].forEach(function (id) { var f = document.getElementById(id); f.value = ''; f.blur(); }); return true; })()")
          try await ctx.waitUntil("logins list hidden", timeout: 3) {
            passwords.controller.suggestions[tab]?.visible != true && !browser.state.isEditableFocused
          }
          try await UISuites().windowAtRest(ctx, "login page at rest", in: w)
        }

        try await ctx.step("More Passwords' pick: Dew's card over the page, no fill before the touch; a touch fills, no macOS prompt") {
          try await clearLogin()
          try await clickInPage(ctx, browser, w, "document.getElementById('p')")
          try await ctx.waitUntil("the logins' list", timeout: 10) { passwords.controller.suggestions[tab]?.visible == true }
          let list = try ctx.unwrap(passwords.controller.suggestions[tab], "the list")
          let more = list.firstCredentialRow + list.credentials.count
          passwords.controller.selectRow(tabID: tab, index: more)
          try await ctx.waitUntil("Search credentials", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "viewCredentials" }
          let sheets = touchID.sheetReasons.count, started = touchID.started
          try await pickTop(nil)
          let ask = try await cardWaits(after: started)
          ctx.expectEqual(ask.title, "Fill your login on \(host)", "the fill card")
          let unfilled = try await ctx.js(browser, "document.getElementById('u').value + document.getElementById('p').value")
          ctx.expectEqual(unfilled.string, "", "nothing filled before the touch")
          touchID.touch(recognized: true)
          let ann = await filled("e2e-ann")
          ctx.expect(ann, "ann's login filled")
          ctx.expectEqual(touchID.sheetReasons.count, sheets, "no macOS prompt")
          try await ctx.waitUntil("the card goes", timeout: 5) { app.cards.top == nil }
        }

        try await ctx.step("Copy a password: Dew's card names it, nothing copied before the touch; a touch copies it concealed") {
          NSPasteboard.general.clearContents()
          let sheets = touchID.sheetReasons.count, started = touchID.started
          try await pickTop(.viewCredentials(host: "", username: nil, action: .copy))
          let ask = try await cardWaits(after: started)
          ctx.expect(ask.copies && ask.title == "Copy your password for \(host)" && ask.line == "As e2e-ann.", "the copy card", "\(ask.title) / \(ask.line)")
          ctx.expectEqual(copied(), nil, "nothing on the clipboard yet")
          try await waitCardPainted(ctx, touchID, in: w, "copy-card-password")
          try await E2EWindowHelpers.captureBothAppearances(ctx, w, "copy-card-password", always: true)
          touchID.touch(recognized: true)
          try await ctx.waitUntil("the password copied", timeout: 5) { copied() == "e2e-pass-ann" }
          let types = NSPasteboard.general.types ?? []
          ctx.expect(types.contains(.init("org.nspasteboard.ConcealedType")), "concealed", types.map(\.rawValue).joined(separator: ", "))
          ctx.expectEqual(touchID.sheetReasons.count, sheets, "no macOS prompt")
          try await ctx.waitUntil("the card goes", timeout: 5) { app.cards.top == nil }
        }

        try await ctx.step("Esc on a copy's card: nothing copied, no prompt, no toast") {
          NSPasteboard.general.clearContents()
          let sheets = touchID.sheetReasons.count, started = touchID.started
          try await pickTop(.viewCredentials(host: "", username: nil, action: .copy))
          _ = try await cardWaits(after: started)
          let wait = try ctx.unwrap(touchID.current, "the card's wait")
          app.cards.topList.dismiss()
          try await ctx.waitUntil("the card and its wait went", timeout: 5) { app.cards.top == nil && !wait.isWaiting }
          touchID.touch(recognized: true)
          _ = await ctx.poll(timeout: 0.6) { copied() != nil || touchID.sheetReasons.count != sheets }
          ctx.expectEqual(copied(), nil, "nothing copied")
          ctx.expectEqual(touchID.sheetReasons.count, sheets, "no prompt")
        }

        try await ctx.step("Touch ID gives up on a copy's card: the Use Password row; another page and back keeps it with no new wait; picked, macOS's prompt, its yes copies") {
          NSPasteboard.general.clearContents()
          let sheets = touchID.sheetReasons.count, started = touchID.started
          try await pickTop(.viewCredentials(host: "", username: nil, action: .copy))
          _ = try await cardWaits(after: started)
          touchID.touch(recognized: false)
          try await ctx.waitUntil("the Use Password row", timeout: 5) { ScriptedTouchIDAuthenticator.showsPasswordRow(in: w) }
          let other = await d.e2eCreateTab(url: url, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
          ctx.onCleanup { await d.e2eCloseTab(id: other) }
          try await ctx.waitUntil("the other page", timeout: 10) { ctx.isDisplayed(d, w, other) }
          let waits = touchID.started
          await d.e2eSelectTab(id: tabID)
          try await ctx.waitUntil("back: the row still", timeout: 10) {
            ctx.isDisplayed(d, w, tabID) && ScriptedTouchIDAuthenticator.showsPasswordRow(in: w)
          }
          _ = await ctx.poll(timeout: 0.6) {
            touchID.started != waits || touchID.current?.isWaiting == true || touchID.sheetReasons.count != sheets
          }
          ctx.expectEqual(touchID.started, waits, "no new wait under the row")
          ctx.expect(touchID.current?.isWaiting != true, "nothing waiting")
          ctx.expectEqual(touchID.sheetReasons.count, sheets, "nothing opened by itself")
          let row = try await ctx.visibleControl("modal.fill.usePassword", in: w, "the Use Password row")
          await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: w)
          try await ctx.waitUntil("copied after macOS's prompt", timeout: 5) { copied() == "e2e-pass-ann" }
          ctx.expectEqual(touchID.sheetReasons.count, sheets + 1, "macOS's prompt, once")
          try await ctx.waitUntil("the card goes", timeout: 5) { app.cards.top == nil }
          await d.e2eCloseTab(id: other)
        }

        try await ctx.step("the key button's list: a fill asks in Dew's card; Use Password asks with macOS's prompt, and its yes fills") {
          try await clearLogin()
          try await clickInPage(ctx, browser, w, "document.getElementById('p')")
          try await ctx.waitUntil("the logins' list", timeout: 10) { passwords.controller.suggestions[tab]?.visible == true }
          passwords.controller.hide(tabID: tab)
          let sheets = touchID.sheetReasons.count, started = touchID.started
          try await pickTop(.viewCredentials(host: host, username: "e2e-bob", action: .fillPrimary))
          _ = try await cardWaits(after: started)
          let way = try await ctx.visibleControl("modal.fill.usePassword", in: w, "Use Password")
          await E2EInput.click(at: NSPoint(x: way.midX, y: way.midY), in: w)
          let bob = await filled("e2e-bob")
          ctx.expect(bob, "bob's login filled")
          ctx.expectEqual(touchID.sheetReasons.count, sheets + 1, "macOS's prompt asked once")
          try await ctx.waitUntil("the card goes", timeout: 5) { app.cards.top == nil }
        }

        try await ctx.step("no Touch ID in Dew: a copy asks with macOS's prompt, as before, and no card") {
          NSPasteboard.general.clearContents()
          passwords.managerUnlock.lock()
          touchID.available = false
          defer { touchID.available = true; passwords.managerUnlock.lock() }
          let sheets = touchID.sheetReasons.count
          try await pickTop(.viewCredentials(host: "", username: nil, action: .copy))
          try await ctx.waitUntil("copied after macOS's prompt", timeout: 5) { copied() == "e2e-pass-ann" }
          ctx.expectEqual(touchID.sheetReasons.count, sheets + 1, "macOS's prompt asked once")
          ctx.expect(cardShows() == nil, "no card")
        }

        try await ctx.step("the cards list: Copy asks in Dew's card and a touch copies the number; Fill asks in it and a touch fills") {
          let payURL = try ctx.fixture("/autofill/e2e-payment.html")
          let payID = await d.e2eCreateTab(url: payURL, workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
          let pay = try ctx.unwrap(UUID(uuidString: payID), "tab id")
          ctx.onCleanup { await d.e2eCloseTab(id: payID) }
          try await ctx.waitUntil("payment page displayed", timeout: 10) { ctx.isDisplayed(d, w, payID) }
          let page = try ctx.unwrap(d.e2eBrowser(tabID: payID), "page browser")
          try await ctx.waitForJS(page, "window.__ready === true && !!window.__dewAutofill", timeout: 15)
          try await UISuites().windowAtRest(ctx, "payment page at rest", in: w)
          NSPasteboard.general.clearContents()
          let sheets = touchID.sheetReasons.count
          var started = touchID.started
          try await pickTop(.viewCardCredentials(action: .copy))
          let ask = try await cardWaits(after: started)
          ctx.expect(ask.copies && ask.title == "Copy your card number", "the copy card", ask.title)
          ctx.expectEqual(copied(), nil, "nothing on the clipboard yet")
          try await waitCardPainted(ctx, touchID, in: w, "copy-card-number")
          try await E2EWindowHelpers.captureBothAppearances(ctx, w, "copy-card-number", always: true)
          touchID.touch(recognized: true)
          try await ctx.waitUntil("the number copied", timeout: 5) { copied() == "4242424242424242" }
          try await ctx.waitUntil("the card goes", timeout: 5) { app.cards.top == nil }

          var shown = false
          for _ in 1...2 where !shown {
            try await clickInPage(ctx, page, w, "document.getElementById('num')")
            shown = await ctx.poll(timeout: 5) { autofill.controller.suggestions[pay]?.visible == true }
          }
          autofill.controller.hide(tabID: pay)
          started = touchID.started
          try await pickTop(.viewCardCredentials(action: .fillPrimary))
          let fill = try await cardWaits(after: started)
          ctx.expectEqual(fill.title, "Fill your card", "the fill card")
          touchID.touch(recognized: true)
          let done = try await ctx.waitForJS(page, "document.getElementById('num').value === '4242424242424242'", timeout: 10)
          ctx.expect(done.truthy, "the card filled from Dew's card")
          ctx.expectEqual(touchID.sheetReasons.count, sheets, "no macOS prompt")
          try await ctx.waitUntil("the card goes", timeout: 5) { app.cards.top == nil }
        }
      }
    }]
  }
}

/// The login fixture's password field: its center and its bottom middle, in CSS px.
private let loginFieldCenter = "(function(){ var r = document.getElementById('p').getBoundingClientRect(); return {x: r.left + r.width / 2, y: r.top + r.height / 2}; })()"
private let loginFieldBottom = "(function(){ var r = document.getElementById('p').getBoundingClientRect(); return {x: r.left + r.width / 2, y: r.bottom}; })()"

/// The page point (CSS px) `expression` gives, in window points: CSS px × the page's zoom now (its devicePixelRatio over its
/// window's scale, which counts the zoom level and the width fit), read from the page rather than from what it sent Dew.
@MainActor
private func pageToWindow(_ ctx: E2EContext, _ browser: any BrowserHandle, _ window: NSWindow, _ expression: String) async throws -> NSPoint {
  let at = try await ctx.js(browser, "(function(){ var p = \(expression); return {x: p.x, y: p.y, dpr: devicePixelRatio}; })()")
  guard let x = at["x"].double, let y = at["y"].double, let dpr = at["dpr"].double else {
    throw E2EFailure(description: "no point in the page for \(expression)")
  }
  let zoom = dpr / max(window.backingScaleFactor, 1)
  let view = browser.view
  return view.convert(NSPoint(x: x * zoom, y: view.isFlipped ? y * zoom : view.bounds.height - y * zoom), to: nil)
}

/// The suggestions list showing in `window` (not one fading out), if any.
@MainActor
private func shownSuggestionList(in window: NSWindow) -> SuggestionList? {
  func find(_ view: NSView?) -> SuggestionList? {
    guard let view else { return nil }
    if let list = view as? SuggestionList, view.window != nil, (view.layer?.opacity ?? 1) > 0 { return list }
    for sub in view.subviews { if let found = find(sub) { return found } }
    return nil
  }
  return find(window.contentView?.superview)
}

/// Every look at the list for `seconds` (every 5 ms) hangs it 2 pt under `fieldBottom` (window points), and it shows by the
/// end. A list just made and not placed yet (an empty frame until its overlay's next layout, before anything is drawn)
/// isn't a look.
@MainActor
private func expectListUnderField(_ ctx: E2EContext, _ window: NSWindow, fieldBottom: CGFloat, _ when: String, seconds: TimeInterval) async {
  func gap() -> CGFloat? {
    guard let list = shownSuggestionList(in: window), !list.frame.isEmpty else { return nil }
    return fieldBottom - list.convert(list.bounds, to: nil).maxY
  }
  var seen: [CGFloat] = []
  let end = ProcessInfo.processInfo.systemUptime + seconds
  while ProcessInfo.processInfo.systemUptime < end {
    if let g = gap() { seen.append(g) }
    await ctx.sleep(0.005)
  }
  let worst = seen.max { abs($0 - 2) < abs($1 - 2) }
  ctx.expect(!seen.isEmpty && abs(worst! - 2) <= 3 && gap().map { abs($0 - 2) <= 3 } == true,
             "\(when): the list hangs under its field each time it shows",
             String(format: "%d looks, the farthest %.1f pt (2 expected), at the end %@; window %@", seen.count, worst ?? .nan,
                    gap().map { String(format: "%.1f pt", $0) } ?? "no list", PixelScreen.describe(window)))
}

/// A posted click (as the person's) at the center of the page element `element` (a JS expression), or at the page point
/// `point` gives (`{x, y}`, CSS px).
@MainActor
func clickInPage(_ ctx: E2EContext, _ browser: any BrowserHandle, _ window: NSWindow, _ element: String? = nil, point: String? = nil) async throws {
  let expression = point ?? "(function(){ var r = (\(element ?? "null")).getBoundingClientRect(); return {x: r.left + r.width / 2, y: r.top + r.height / 2}; })()"
  let at = try await ctx.js(browser, expression)
  guard let x = at["x"].double, let y = at["y"].double else { throw E2EFailure(description: "no point in the page for \(element ?? point ?? "")") }
  let zoom = pow(1.2, browser.state.zoomLevel)
  let view = browser.view
  let p = view.convert(NSPoint(x: x * zoom, y: view.isFlipped ? y * zoom : view.bounds.height - y * zoom), to: nil)
  await E2EInput.click(at: p, in: window)
}

/// Waits past `AutofillController.acceptDelay` (Chromium's 500 ms early-click guard) so a row pick is accepted.
@MainActor
private func waitUntilAutofillAccepts(_ ctx: E2EContext, _ autofill: AutofillSystem, tab: UUID) async throws {
  try await ctx.waitUntil("autofill list past acceptDelay", timeout: 5) {
    guard let suggestion = autofill.controller.suggestions[tab], suggestion.visible else { return false }
    return autofill.controller.now().timeIntervalSince(suggestion.shownAt) >= autofill.controller.acceptDelay
  }
}

/// Waits until the scripted Touch ID card glyph has painted its image and the window has settled.
@MainActor
private func waitCardPainted(_ ctx: E2EContext, _ touchID: ScriptedTouchIDAuthenticator, in window: NSWindow, _ label: String) async throws {
  try await ctx.waitUntil("\(label) glyph painted", timeout: 3) {
    touchID.current.map { UISuites.firstDescendant(of: NSImageView.self, in: $0.view)?.image != nil } == true
  }
  try await UISuites().windowAtRest(ctx, "\(label) at rest", in: window)
}

/// Allows, and counts the prompts (the cards test checks every card fill asks).
@MainActor
final class CountingAuthenticator: PasswordsAuthenticating {
  private(set) var count = 0
  func authenticate(reason: String) async -> Bool {
    count += 1
    return true
  }
}

/// Which row of the field's list on screen shows the Touch ID glyph (`ListTouchID`), counting from the first; nil when none
/// does (⏎, or no list).
@MainActor
enum ListTouchIDProbe {
  static func glyphRow(in window: NSWindow) -> Int? {
    guard let root = window.contentView?.superview ?? window.contentView else { return nil }
    var rows: [SuggestionList.RowView] = []
    func walk(_ view: NSView) {
      if let row = view as? SuggestionList.RowView { rows.append(row); return }
      if let list = view as? SuggestionList, list.window == nil || (list.layer?.opacity ?? 1) == 0 { return }
      view.subviews.forEach(walk)
    }
    walk(root)
    return rows.firstIndex { row in row.subviews.contains { $0 is TouchIDGlyph && !$0.isHidden } }
  }

  /// What the glyph on a row draws: its ink's bounds in the glyph (pixels, alpha over 0.1) and how many pixels.
  struct Drawing: CustomStringConvertible {
    var bounds: CGRect
    var ink: Int
    func matches(_ other: Drawing) -> Bool {
      abs(bounds.minX - other.bounds.minX) <= 1 && abs(bounds.minY - other.bounds.minY) <= 1
        && abs(bounds.width - other.bounds.width) <= 1 && abs(bounds.height - other.bounds.height) <= 1
        && abs(ink - other.ink) <= max(4, other.ink / 20)
    }
    var description: String { "ink \(ink) px in \(bounds)" }
  }

  static func glyphDrawing(in window: NSWindow) -> Drawing? {
    guard let root = window.contentView?.superview ?? window.contentView else { return nil }
    var glyph: NSView?
    func walk(_ view: NSView) {
      if glyph != nil { return }
      if view is SuggestionList.RowView, let found = view.subviews.first(where: { $0 is TouchIDGlyph && !$0.isHidden }) {
        glyph = found
        return
      }
      view.subviews.forEach(walk)
    }
    walk(root)
    guard let glyph, let rep = glyph.bitmapImageRepForCachingDisplay(in: glyph.bounds) else { return nil }
    glyph.cacheDisplay(in: glyph.bounds, to: rep)
    var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1, ink = 0
    for y in 0..<rep.pixelsHigh {
      for x in 0..<rep.pixelsWide where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.1 {
        ink += 1
        minX = min(minX, x); minY = min(minY, y); maxX = max(maxX, x); maxY = max(maxY, y)
      }
    }
    guard ink > 0 else { return Drawing(bounds: .zero, ink: 0) }
    return Drawing(bounds: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1), ink: ink)
  }

  /// The Touch ID glyph view on the highlighted row.
  static func glyphView(in window: NSWindow) -> TouchIDGlyph? {
    guard let root = window.contentView?.superview ?? window.contentView else { return nil }
    var found: TouchIDGlyph?
    func walk(_ view: NSView) {
      if found != nil { return }
      if view is SuggestionList.RowView, let glyph = view.subviews.first(where: { $0 is TouchIDGlyph }) as? TouchIDGlyph {
        found = glyph
        return
      }
      view.subviews.forEach(walk)
    }
    walk(root)
    return found
  }

  /// The highlighted row's slot draws something: ⏎ while nothing of the glyph shows, else a glyph with ink in it.
  static func slotDrawsSomething(in window: NSWindow) -> Bool {
    guard let glyph = glyphView(in: window), let row = glyph.superview as? SuggestionList.RowView else { return false }
    if glyph.showsNothing { return row.showsReturnKey }
    return (glyphDrawing(in: window)?.ink ?? 0) > 0
  }

  /// A Touch ID view's shake: Dew's damped swings, at most 4 pt and dying away, never macOS's linear ±10 pt sweep.
  static func checkShake(_ ctx: E2EContext, _ animation: CAAnimation?, _ what: String) {
    guard let shake = animation as? CAKeyframeAnimation, let values = shake.values?.compactMap({ ($0 as? NSNumber)?.doubleValue }),
          values.count > 2 else {
      ctx.expect(false, "\(what): a shake", String(describing: animation))
      return
    }
    let peak = values.map(abs).max() ?? 0
    let tail = values.suffix(values.count / 3).map(abs).max() ?? 0
    ctx.expect(peak <= 4.5 && peak > 1, "\(what): Dew's shake swings at most 4 pt", "peak \(peak), \(values.count) steps")
    ctx.expect(tail < peak / 3, "\(what): and dies away", "last third up to \(tail)")
  }

  /// The glyph on the highlighted row: at macOS's own size on screen, 10 pt above and below it, and the row's words
  /// ending clear of it (their labels may reach 2 pt past their ink).
  static func checkFits(_ ctx: E2EContext, in window: NSWindow) throws {
    guard let root = window.contentView?.superview ?? window.contentView else { throw E2EFailure(description: "no window content") }
    var found: (row: NSView, glyph: NSView)?
    func walk(_ view: NSView) {
      if found != nil { return }
      if view is SuggestionList.RowView, let glyph = view.subviews.first(where: { $0 is TouchIDGlyph && !$0.isHidden }) {
        found = (view, glyph)
        return
      }
      view.subviews.forEach(walk)
    }
    walk(root)
    guard let found else { throw E2EFailure(description: "no glyph on a row") }
    let row = found.row, glyph = found.glyph
    let onScreen = glyph.convert(glyph.bounds, to: nil).size
    let system = ScriptedTouchIDAuthenticator.systemSize(.small)
    ctx.expect(abs(onScreen.width - system.width) < 0.5 && abs(onScreen.height - system.height) < 0.5,
               "the glyph at macOS's own size", "\(onScreen) vs \(system)")
    ctx.expect(glyph.frame.minY >= 10 - 0.5 && row.bounds.height - glyph.frame.maxY >= 10 - 0.5, "10 pt above and below",
               "\(glyph.frame) in \(row.bounds)")
    let words = row.subviews.compactMap { $0 as? NSTextField }.map(\.frame.maxX).max() ?? 0
    ctx.expect(words <= glyph.frame.minX - ListTouchID.glyphGap + 2 + 0.5, "the words end clear of the glyph",
               "words to \(words), glyph from \(glyph.frame.minX)")
  }
}
