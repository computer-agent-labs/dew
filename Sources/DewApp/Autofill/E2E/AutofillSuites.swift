import AppKit
import DewCore

/// Address and card autofill end to end in the real app with the real engine (`scripts/run-e2e.sh "autofill*"`): fixture
/// checkout and payment pages, the "Save address?" / "Save card?" prompts, the suggestions under a field, the fills
/// (a card's after an authentication), "Update address?", the cards modal, Settings › Passwords & AutoFill ›
/// Addresses and Cards, and the gating on the default password manager. Runs in background mode: the field is focused
/// from the page, and the list's keys are key-down events handed to the page's engine delegate (the path a real press
/// takes after the engine; a key the page posts itself picks nothing); card rows are chosen through the call a click
/// makes. Screens are attached as PNGs.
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
          _ = try await ctx.js(browser, "(function(){ var n = document.getElementById('name'); n.focus(); n.dispatchEvent(new PointerEvent('pointerdown', {bubbles: true})); return true; })()")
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
          system.env.modals.dismiss()
          system.env.autofillSection = .passwords
          try await ctx.waitUntil("Settings closed", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == nil }
        }

        try await ctx.step("an extension password manager turns address autofill off") {
          let extensions = try ctx.unwrap(system.extensions, "extensions")
          extensions.model.setDefaultPasswordManager(ExtensionDefaults.off)
          try await ctx.waitUntil("address autofill off", timeout: 5) { !autofill.controller.isActive }
          ctx.expect(!passwords.userScripts.contains { $0.name == AutofillPageScript.scriptName }, "the address script isn't registered")
          _ = try await ctx.js(browser, "(function(){ var n = document.getElementById('name'); n.value = ''; n.blur(); n.focus(); n.dispatchEvent(new PointerEvent('pointerdown', {bubbles: true})); return true; })()")
          await ctx.sleep(0.8)
          ctx.expect(autofill.controller.suggestions[tab]?.visible != true, "no suggestions")
          extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
          try await ctx.waitUntil("back on", timeout: 5) { autofill.controller.isActive }
        }
        for address in autofill.controller.allAddresses() { autofill.delete(address) }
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
          _ = try await ctx.js(browser, "(function(){ var n = document.getElementById('num'); n.focus(); n.dispatchEvent(new PointerEvent('pointerdown', {bubbles: true})); return true; })()")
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

        try await ctx.step("View cards modal, Add a card, Settings › Cards") {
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

          let before = authenticator.count
          system.env.autofillSection = .cards
          system.env.modals.present(.accountPreferences(.passwordManager), keyboardShortcut: false)
          try await ctx.waitUntil("Settings open", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "accountPreferences" }
          try await ctx.waitUntil("Cards unlocked after Touch ID", timeout: 5) { authenticator.count > before }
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
          _ = try await ctx.js(browser, "window.__ask('provider', 'focus')")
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

/// Allows, and counts the prompts (the cards test checks every card fill asks).
@MainActor
final class CountingAuthenticator: PasswordsAuthenticating {
  private(set) var count = 0
  func authenticate(reason: String) async -> Bool {
    count += 1
    return true
  }
}
