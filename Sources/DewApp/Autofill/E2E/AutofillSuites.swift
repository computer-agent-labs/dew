import AppKit
import DewCore

/// Address autofill end to end in the real app with the real engine (`scripts/run-e2e.sh "autofill*"`): a fixture
/// checkout page, the "Save address?" prompt, the suggestions under a field, the fill, "Update address?", Settings ›
/// Passwords & AutoFill › Addresses, and the gating on the default password manager. Runs in background mode: the
/// field is focused and the rows chosen through the same calls a click makes (no real key presses). Screens are attached
/// as PNGs.
final class AutofillSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("autofill") { s in
      s.summary = "Addresses: save prompt, suggestions, fill, update prompt, Settings tab, off with an extension password manager (captures)."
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

        try await ctx.step("choose the suggestion → the whole form is filled") {
          autofill.controller.selectRow(tabID: tab, index: 0)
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
    }]
  }
}
