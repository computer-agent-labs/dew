#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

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
          await ctx.sleep(0.5)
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
          await ctx.sleep(1.5)
          ctx.expect(autofill.controller.suggestions[tab]?.visible != true, "no list for a field the page focused itself")
          try await clickInPage(ctx, browser, w, "document.getElementById('name')")
          try await ctx.waitUntil("suggestions visible", timeout: 10) { autofill.controller.suggestions[tab]?.visible == true }
          let suggestion = try ctx.unwrap(autofill.controller.suggestions[tab], "suggestion")
          ctx.expectEqual(suggestion.field, "name", "the focused field")
          ctx.expectEqual(suggestion.addresses.map(\.fullName), ["Jane Appleseed"], "the saved address is offered")
          await ctx.sleep(0.5)
          ctx.capture(w, "autofill-suggestions")
        }

        try await ctx.step("a key the page posts picks nothing; the person's ↓ ⏎ → the whole form is filled") {
          _ = try await ctx.js(browser, """
            (window.dew.postMessage('dew.autofill', JSON.stringify({ type: 'key', token: 'forged0000', key: 'down' })),
             window.dew.postMessage('dew.autofill', JSON.stringify({ type: 'key', token: 'forged0000', key: 'enter' })), true)
            """)
          await ctx.sleep(0.6)
          let untouched = try await ctx.js(browser, "document.getElementById('name').value === ''")
          ctx.expect(untouched.truthy, "the page's own key messages fill nothing")
          ctx.expectEqual(autofill.controller.suggestions[tab]?.selectedIndex, -1, "nothing highlighted at first")
          // An agent's keys (`dew key down enter`: DevTools Input.dispatchKeyEvent, as `DewCommands.sendKey` sends them).
          for (key, code, keyCode, text) in [("ArrowDown", "ArrowDown", 40, nil as String?), ("Enter", "Enter", 13, "\r")] {
            var down: [String: any Sendable] = ["type": text == nil ? "rawKeyDown" : "keyDown", "modifiers": 0, "key": key, "code": code,
                                                "windowsVirtualKeyCode": keyCode, "nativeVirtualKeyCode": keyCode]
            if let text { down["text"] = text; down["unmodifiedText"] = text }
            _ = try await browser.devToolsMethod("Input.dispatchKeyEvent", params: down)
            _ = try await browser.devToolsMethod("Input.dispatchKeyEvent", params: ["type": "keyUp", "modifiers": 0, "key": key, "code": code,
                                                                                     "windowsVirtualKeyCode": keyCode, "nativeVirtualKeyCode": keyCode])
          }
          await ctx.sleep(0.6)
          let stillEmpty = try await ctx.js(browser, "document.getElementById('name').value === '' && document.getElementById('email').value === ''")
          ctx.expect(stillEmpty.truthy, "an agent's ↓ ⏎ (DevTools keys) fill nothing")
          ctx.expect(autofill.controller.suggestions[tab]?.selectedIndex ?? -1 < 0, "and highlight nothing")
          if autofill.controller.suggestions[tab]?.visible != true {
            // The page's own Enter may have submitted the form and taken the focus: the person clicks the field again.
            try await clickInPage(ctx, browser, w, "document.getElementById('name')")
            try await ctx.waitUntil("suggestions visible again", timeout: 10) { autofill.controller.suggestions[tab]?.visible == true }
            await ctx.sleep(0.6)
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
          ctx.expect(press(36, "\r"), "⏎ is the list's")
          let filled = try await ctx.waitForJS(browser, """
            (function () { var v = function (id) { return document.getElementById(id).value; };
              return v('name') === 'Jane Appleseed' && v('a1') === '12 Main St' && v('a2') === 'Apt 4' && v('city') === 'Springfield' &&
                v('state') === 'IL' && v('zip') === '62704' && v('country') === 'US' && v('email') === 'jane@example.com' && !!window.__result['input.zip']; })()
            """, timeout: 10)
          ctx.expect(filled.truthy, "every field filled, selects included; the page saw input events")
          try await ctx.waitUntil("list hidden after the fill", timeout: 5) { autofill.controller.suggestions[tab]?.visible != true }
          await ctx.sleep(0.3)
          ctx.capture(w, "autofill-filled")
        }

        try await ctx.step("submitting what was filled asks nothing; a new phone asks to update; Not now isn't asked again") {
          _ = try await ctx.js(browser, "(document.getElementById('ship').requestSubmit(), true)")
          await ctx.sleep(0.8)
          ctx.expect(E2EDrivers.commands?.e2ePresentedModalID == nil, "the saved address, unchanged: no prompt")
          _ = try await ctx.js(browser, "(document.getElementById('tel').value = '+1 217 555 0199', document.getElementById('ship').requestSubmit(), true)")
          try await ctx.waitUntil("Update address modal", timeout: 10) { E2EDrivers.commands?.e2ePresentedModalID == "saveAddress" }
          ctx.expect(autofill.controller.pendingSaves[tab]?.isUpdate == true, "an update of the saved one")
          await ctx.sleep(0.4)
          ctx.capture(w, "autofill-update-address")
          autofill.dismissSave(tabID: tab)
          system.env.modals.dismiss()
          try await ctx.waitUntil("modal closed", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == nil }
          _ = try await ctx.js(browser, "(document.getElementById('go').click(), true)")
          await ctx.sleep(0.8)
          ctx.expect(E2EDrivers.commands?.e2ePresentedModalID == nil, "declined in this tab: not asked again")
          ctx.expectEqual(autofill.controller.allAddresses().first?.phone, "+1 217 555 0100", "Not now changed nothing")
        }

        try await ctx.step("Settings › Passwords & AutoFill › Addresses") {
          system.env.autofillSection = .addresses
          system.env.modals.present(.accountPreferences(.passwordManager), keyboardShortcut: false)
          try await ctx.waitUntil("Settings open", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "accountPreferences" }
          await ctx.sleep(0.8)
          ctx.capture(w, "autofill-settings-addresses")
          let row = try await ctx.visibleControl("autofill.address.row.0", in: w, "the saved address's row")
          await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: w)
          try await ctx.waitUntil("the address's card", timeout: 5) { E2EViewFrames.frame("autofill.address.detail", in: w) != nil }
          await ctx.sleep(0.8)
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
          await ctx.sleep(0.8)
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
        await ctx.sleep(1.5)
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
          await ctx.sleep(0.6)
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
          await ctx.sleep(0.6)
          await E2EInput.press(.downArrow, in: w)
          try await ctx.waitUntil("↓ reached the list", timeout: 5) { autofill.controller.suggestions[tab]?.selectedIndex == 0 }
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
        await ctx.sleep(0.4)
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
        await ctx.sleep(0.4)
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
          await ctx.sleep(0.5)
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
          await ctx.sleep(0.6)
          ctx.capture(w, "autofill-card-suggestions")
        }

        try await ctx.step("choose it → Touch ID → number, name and expiry filled; the security code stays empty and focused") {
          autofill.controller.selectRow(tabID: tab, index: 0)
          let filled = try await ctx.waitForJS(browser, """
            (function () { var v = function (id) { return document.getElementById(id).value; };
              return v('num') === '4242424242424242' && v('holder') === 'Jane Appleseed' && v('mm') === '4' && v('yy') === '2028' && v('cvc') === ''; })()
            """, timeout: 10)
          ctx.expect(filled.truthy, "card filled, security code empty")
          ctx.expectEqual(authenticator.count, 1, "one Touch ID prompt for the fill")
          let active = try await ctx.js(browser, "document.activeElement && document.activeElement.id")
          ctx.expectEqual(active.string, "cvc", "the security code has the focus")
          await ctx.sleep(0.3)
          ctx.capture(w, "autofill-card-filled")
        }

        try await ctx.step("View cards modal, Add a card, Settings › Cards and Passwords on one unlock") {
          system.env.modals.present(.viewCardCredentials(action: .copy), keyboardShortcut: false)
          try await ctx.waitUntil("cards modal", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "viewCardCredentials" }
          await ctx.sleep(0.6)
          ctx.capture(w, "autofill-view-cards")
          system.env.modals.dismiss()
          try await ctx.waitUntil("closed", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == nil }

          system.env.modals.present(.addNewCreditCard, keyboardShortcut: false)
          try await ctx.waitUntil("add card modal", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "addNewCreditCard" }
          await ctx.sleep(0.6)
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
          await ctx.sleep(0.8)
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
          await ctx.sleep(0.6)
          ctx.capture(w, "autofill-card-frame-suggestions")
          autofill.controller.selectRow(tabID: tab, index: 0)
          try await ctx.waitForJS(browser, "document.getElementById('holder').value === 'Jane Appleseed' && document.getElementById('exp').value === '04/28'",
                                  timeout: 10)
          _ = try await ctx.js(browser, "(window.__frameValues = {}, window.__ask('provider', 'values'), window.__ask('third', 'values'))")
          try await ctx.waitForJS(browser, "!!window.__frameValues.provider && !!window.__frameValues.third", timeout: 5)
          let provider = try await ctx.js(browser, "window.__frameValues.provider.num + '|' + window.__frameValues.provider.cvc")
          let third = try await ctx.js(browser, "window.__frameValues.third.num + '|' + window.__frameValues.third.cvc")
          ctx.expectEqual(provider.string, "4242424242424242|", "the provider's frame: the number, no security code")
          ctx.expectEqual(third.string, "|", "the third origin's frame: nothing")
          await ctx.sleep(0.3)
          ctx.capture(w, "autofill-card-frame-filled")
        }
      }
    }]
  }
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

/// Allows, and counts the prompts (the cards test checks every card fill asks).
@MainActor
final class CountingAuthenticator: PasswordsAuthenticating {
  private(set) var count = 0
  func authenticate(reason: String) async -> Bool {
    count += 1
    return true
  }
}
