#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// Dew's own passkey store (Chromium patch 0067, docs/passkeys-dew-store.md): a site on localhost (the fixture relying
/// party) creates a passkey in Dew, signs in with it from Dew's card and from Dew's list under its field, and checks
/// every answer itself with WebCrypto. E2E runs keep passkeys in memory and say yes for Touch ID.
extension UISuites {
  func addPasskeyStoreTests(_ s: E2ESuite) {
    // Every screen of Dew's own passkeys, from stand-ins (no patch 0067 needed, so on any engine): the save
    // card, the sign-in card (one passkey, then several with other ways), the list under a sign-in field, and
    // Settings › Passwords with a passkey's card. Shots for review.
    s.test("prompts: Dew's own passkey store's screens: save, sign in, the field's list, Settings (stand-ins)",
           timeout: 120, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      // At 2x on the host's Retina screen when the run asks for it (`DEW_E2E_PIXEL_2X=1`, design rule P1); nothing
      // otherwise.
      try await PixelScreen.moveToTwoX(w, ctx)
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let passwords = try ctx.unwrap(app.passwords, "the password manager")
      for passkey in passwords.allPasskeys() { passwords.deletePasskey(passkey) }
      ctx.onCleanup {
        while app.cards.top != nil { app.cards.topList.dismiss() }
        passwords.selectedPasskeyID = nil
        for passkey in passwords.allPasskeys() { passwords.deletePasskey(passkey) }
      }
      var page = URLComponents(url: try ctx.fixture("/dialogs/passkey-rp.html"), resolvingAgainstBaseURL: false)!
      page.host = "localhost"
      let tree = try await ctx.workspace(d, "Passkey screens", tree: [("p", [])], urls: [try ctx.unwrap(page.url, "localhost URL")])
      try await ctx.clickRow(d, w, tree["p"])
      let b = try await ctx.readyBrowser(d, w, tree["p"])
      let tabID = try ctx.unwrap(app.activeTabID, "the page's tab")
      let site = "localhost"
      let octocat = PasskeyState.Mechanism(kind: .credential, name: "octocat@example.com", displayName: "The Octocat", source: "dew")
      let work = PasskeyState.Mechanism(kind: .credential, name: "octocat-work@example.com", displayName: "", source: "dew")
      let states: [(String, PasskeyState)] = [
        ("save", PasskeyState(step: .chromeProfileCreatePasskey, isCreate: true, rpID: site,
                              mechanisms: [.init(kind: .internal), .init(kind: .hybrid), .init(kind: .usb)],
                              user: .init(name: "octocat@example.com", displayName: "The Octocat"))),
        ("signin-one", PasskeyState(step: .selectPriorityMechanism, rpID: site, mechanisms: [octocat, .init(kind: .hybrid)], priorityMechanism: 0)),
        ("signin-list", PasskeyState(step: .mechanismSelection, rpID: site, mechanisms: [octocat, work, .init(kind: .hybrid), .init(kind: .usb)])),
        // A create's ways in Chromium's order: Dew's listed first.
        ("save-where", PasskeyState(step: .mechanismSelection, isCreate: true, rpID: site,
                                    mechanisms: [.init(kind: .hybrid), .init(kind: .usb), .init(kind: .internal)])),
        ("qr", PasskeyState(step: .cableV2QRCode, isCreate: true, rpID: site, qr: StandInPasskey.qr, securityKeyOnQR: true,
                            mechanisms: [.init(kind: .internal), .init(kind: .hybrid), .init(kind: .usb)])),
        ("usb", PasskeyState(step: .usbInsertAndActivate, isCreate: true, rpID: site,
                             mechanisms: [.init(kind: .internal), .init(kind: .hybrid), .init(kind: .usb)])),
        // The two outcomes only Dew's store tells apart, as it answered this page's request (`PasskeyService.recentStatus`).
        ("excluded", PasskeyState(step: .keyAlreadyRegistered, isCreate: true, rpID: site)),
        ("touchid-canceled", PasskeyState(step: .errorInternalUnrecognized, rpID: site)),
      ]
      let request = StandInPasskey()
      app.modals.present(.passkey(request), for: tabID)
      for (name, state) in states {
        try await ctx.step("the card: \(name)") {
          if name == "excluded" || name == "touchid-canceled" { await StoreAnswers.record(name == "excluded" ? .excluded : .denied, rpID: site) }
          request.state = state
          request.onChange?()
          try await ctx.waitUntil("the card shows \(state.step.rawValue)", timeout: 3) {
            E2EViewFrames.frame("modal.passkey.step.\(state.step.rawValue)", in: w) != nil
          }
          await ctx.sleep(0.3)
          ctx.capture(w, "passkey-store-screen-\(name)")
          try await E2EWindowHelpers.captureBothAppearances(ctx, w, "passkey-store-card-\(name)", always: true)
        }
      }
      request.perform(.cancel)
      while app.cards.top != nil { app.cards.topList.dismiss() }

      // Another page card read from the left, for its icon and title beside the passkey cards'.
      try await ctx.step("another page card: Open an app?") {
        let questions = PageCards.presenter(for: tabID)
        let opens = ModalPresenter.Modal.externalProtocol(StandInProtocol())
        questions.present(opens, for: tabID)
        try await ctx.waitUntil("the card shows", timeout: 5) { E2EViewFrames.frame("promptModal.button.Cancel", in: w) != nil }
        await ctx.sleep(0.3)
        try await E2EWindowHelpers.captureBothAppearances(ctx, w, "passkey-store-card-open-app", always: true)
        questions.remove(id: opens.id)
      }

      try await ctx.step("the list under the sign-in field: the page's passkey first") {
        passwords.controller.setPasskeyRequest(tabID: tabID, passkeys: [
          .init(credentialID: Data([1]), rpID: site, userName: "octocat@example.com", displayName: "The Octocat"),
        ], otherDevice: true)
        try await clickInPage(ctx, b, w, "document.getElementById('username')")
        try await ctx.waitUntil("the list shows the passkey", timeout: 5) {
          passwords.controller.suggestions[tabID]?.visible == true && passwords.controller.suggestions[tabID]?.passkeys.count == 1
        }
        await ctx.sleep(0.4)
        ctx.capture(w, "passkey-store-screen-autofill")
        passwords.controller.endPasskeyRequest(tabID: tabID)
        passwords.controller.hide(tabID: tabID)
      }

      try await ctx.step("Settings › Passwords: Passkeys beside the logins, and a passkey's card") {
        let key = Data([UInt8](repeating: 7, count: 32))
        try passwords.passkeyStore.save(Passkey(credentialID: Data([2, 2]), rpID: "github.com", userHandle: Data([9]),
                                                userName: "octocat", displayName: "The Octocat"), privateKey: key)
        try passwords.passkeyStore.save(Passkey(credentialID: Data([3, 3]), rpID: "accounts.example.org", userHandle: Data([8]),
                                                userName: "octocat@example.org"), privateKey: key)
        passwords.passkeysDidChange()
        passwords.env.modals.present(.accountPreferences(.passwordManager), keyboardShortcut: false)
        try await ctx.waitUntil("Settings open", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "accountPreferences" }
        try await ctx.waitUntil("the passkeys listed", timeout: 5) { E2EViewFrames.frame("passwords.passkey.github.com", in: w) != nil }
        await ctx.sleep(0.8)
        ctx.capture(w, "passkey-store-screen-settings")
        passwords.selectedPasskeyID = Data([2, 2])
        try await ctx.waitUntil("the passkey's card", timeout: 5) { E2EViewFrames.frame("passwords.passkey.detail", in: w) != nil }
        await ctx.sleep(0.8)
        ctx.capture(w, "passkey-store-screen-settings-detail")
        passwords.selectedPasskeyID = nil
        passwords.env.modals.dismiss()
      }
    }

    // Touch ID in Dew's passkey card (docs/passkeys-dew-store.md, "UI"). First step: Dew's save card and the sign-in
    // card for one of Dew's passkeys show the glyph instead of Save / Continue; a touch is that yes, approved for this
    // request alone (`PasskeyPreApprovals`): the store's question for it takes the touch once, any other question gets
    // the sheet. A pick among several of Dew's passkeys asks in the card when the store's question comes. A sign-in no
    // card showed (a pick in the field's list, a request naming a passkey) asks in Dew's card of its own over its page;
    // a page Dew doesn't show, or no Touch ID, gets the sheet. Stand-ins for
    // Chromium's request and the store's question (any engine); E2E has no sensor, so the scripted authenticator answers
    // each wait (`ScriptedTouchIDAuthenticator`) and stands in for the store's sheet (`ScriptedPasskeySheet`).
    s.test("prompts: Dew's passkey card asks for Touch ID in itself: on the first step, a touch approves its own request once; a pick, Use password, a failed touch, Cancel, and a sign-in no card showed (stand-ins)",
           timeout: 210, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let passwords = try ctx.unwrap(app.passwords, "the password manager")
      let touchID = ScriptedTouchIDAuthenticator()
      let original = passwords.authenticator
      let originalVerifier = passwords.passkeyService.verifier
      let wasActive = passwords.passkeyStoreActive
      let scheme = app.colorScheme
      passwords.authenticator = touchID
      // The store's sheet, scripted: Use password and Touch ID giving up ask it (`CardPasskeyVerifier.sheet`).
      let sheet = ScriptedPasskeySheet(touchID: touchID)
      let verifier = CardPasskeyVerifier(sheet: sheet, cards: passwords.passkeyCards)
      passwords.passkeyService.verifier = verifier
      passwords.passkeyStoreActive = true
      app.colorScheme = .light
      // The pre-approvals' clock, moved by the test (no real waits for an expiry).
      var clock = Date()
      passwords.passkeyCards.approvals.now = { clock }
      ctx.onCleanup {
        while app.cards.top != nil { app.cards.topList.dismiss() }
        passwords.authenticator = original
        passwords.passkeyService.verifier = originalVerifier
        passwords.passkeyStoreActive = wasActive
        passwords.passkeyCards.approvals.now = Date.init
        app.colorScheme = scheme
      }
      var page = URLComponents(url: try ctx.fixture("/dialogs/passkey-rp.html"), resolvingAgainstBaseURL: false)!
      page.host = "localhost"
      let tree = try await ctx.workspace(d, "Passkey Touch ID", tree: [("p", [])], urls: [try ctx.unwrap(page.url, "localhost URL")])
      try await ctx.clickRow(d, w, tree["p"])
      _ = try await ctx.readyBrowser(d, w, tree["p"])
      let tabID = try ctx.unwrap(app.activeTabID, "the page's tab")
      let site = "localhost", browser = BrowserID(4242), octocat = "octocat@example.com"
      let mine = PasskeyState.Mechanism(kind: .credential, name: octocat, displayName: "The Octocat", source: "dew")
      let work = PasskeyState.Mechanism(kind: .credential, name: "octocat-work@example.com", displayName: "", source: "dew")
      let save = PasskeyState(step: .chromeProfileCreatePasskey, isCreate: true, rpID: site,
                              mechanisms: [.init(kind: .internal), .init(kind: .hybrid), .init(kind: .usb)],
                              user: .init(name: octocat, displayName: "The Octocat"))
      let signInOne = PasskeyState(step: .selectPriorityMechanism, rpID: site, mechanisms: [mine, .init(kind: .hybrid)], priorityMechanism: 0)
      let signInList = PasskeyState(step: .mechanismSelection, rpID: site, mechanisms: [mine, work, .init(kind: .hybrid)])
      @MainActor func shown(_ id: String) -> Bool { E2EViewFrames.frame(id, in: w) != nil }
      @MainActor func present(_ state: PasskeyState) async throws -> StandInPasskey {
        let request = StandInPasskey()
        request.state = state
        request.browser = browser
        app.modals.present(.passkey(request), for: tabID)
        try await ctx.waitUntil("the card shows \(state.step.rawValue)", timeout: 3) { shown("modal.passkey.step.\(state.step.rawValue)") }
        return request
      }
      @MainActor func press(_ id: String) async throws {
        let f = try await ctx.visibleControl(id, in: w, id)
        await E2EInput.click(at: NSPoint(x: f.midX, y: f.midY), in: w)
      }
      /// The store's question, as the engine's call makes it after Chromium hands the request on (its dialog closes).
      @MainActor func store(_ request: StandInPasskey?, create: Bool, account: String? = octocat, from page: BrowserID? = nil) -> Task<Bool, Never> {
        request?.close(succeeded: false)
        let reason = create ? "save a passkey for localhost" : "sign in to localhost as \(account ?? "")"
        let ask = PasskeyVerification(reason: reason, rpID: site, browser: page ?? browser, isCreate: create, account: account)
        return Task { @MainActor in await verifier.verify(ask) }
      }
      @MainActor func firstStepWaits(_ waits: Int) async throws {
        try await ctx.waitUntil("the glyph waits on the first step", timeout: 5) { touchID.started == waits && touchID.current?.isWaiting == true }
        ctx.expect(shown("modal.passkey.touchID") && shown("modal.passkey.usePassword"), "the glyph and Use password")
      }

      try await ctx.step("save: the glyph is the first step, no Save button, no sheet; a touch saves, and the store asks nothing more") {
        let request = try await present(save)
        try await firstStepWaits(1)
        ctx.expect(!shown("modal.passkey.button.Save"), "no Save: the touch is the Save")
        ctx.expect(shown("modal.passkey.button.Other Ways") && shown("modal.passkey.button.Cancel"), "Other Ways and Cancel stay")
        ctx.expect(touchID.sheetReasons.isEmpty, "no sheet", "\(touchID.sheetReasons)")
        await ctx.sleep(0.5)
        ctx.capture(w, "passkey-card-first-step-save")
        touchID.touch(recognised: true)
        try await ctx.waitUntil("Save went to Chromium", timeout: 3) { request.actions == [.createPasskeyAccept] }
        let ok = await store(request, create: true).value
        ctx.expect(ok, "the touch is this request's yes (UV)")
        ctx.expectEqual(touchID.started, 1, "no second wait")
        ctx.expect(touchID.sheetReasons.isEmpty, "no sheet", "\(touchID.sheetReasons)")
        passwords.passkeyCards.answered(rpID: site, browser: browser, status: .ok)
        try await ctx.waitUntil("Passkey saved", timeout: 3) { shown("modal.passkey.done") }
        try await ctx.waitUntil("the card goes", timeout: 5) { app.cards.top == nil }
        ctx.expect(passwords.passkeyCards.approvals.isEmpty, "nothing left approved")
      }

      try await ctx.step("the touch answers its own request once: another page, another account and a second question get the sheet") {
        let request = try await present(save)
        try await firstStepWaits(2)
        touchID.touch(recognised: true)
        try await ctx.waitUntil("Save went to Chromium", timeout: 3) { request.actions == [.createPasskeyAccept] }
        let otherPage = await store(request, create: true, from: BrowserID(9999)).value
        let otherAccount = await store(nil, create: true, account: "hubot@example.com").value
        let signIn = await store(nil, create: false).value
        ctx.expect(otherPage && otherAccount && signIn, "the scripted sheet answered each")
        ctx.expectEqual(touchID.sheetReasons.count, 3, "each mismatch asked with the sheet")
        let own = await store(nil, create: true).value
        ctx.expect(own, "its own request took the touch")
        ctx.expectEqual(touchID.sheetReasons.count, 3, "with no sheet")
        let again = await store(nil, create: true).value
        ctx.expect(again, "the scripted sheet answered the second")
        ctx.expectEqual(touchID.sheetReasons.count, 4, "a second question can't reuse the touch")
        passwords.passkeyCards.answered(rpID: site, browser: browser, status: .ok)
        try await ctx.waitUntil("the card goes", timeout: 5) { app.cards.top == nil }
      }

      try await ctx.step("a touch whose request never reaches the store approves nothing; Esc drops a touch") {
        let request = try await present(save)
        try await firstStepWaits(3)
        touchID.touch(recognised: true)
        try await ctx.waitUntil("Save went to Chromium", timeout: 3) { request.actions == [.createPasskeyAccept] }
        clock = clock.addingTimeInterval(PasskeyPreApprovals.lifetime)
        _ = await store(request, create: true).value
        ctx.expectEqual(touchID.sheetReasons.count, 5, "expired: the sheet asked")
        while app.cards.top != nil { app.cards.topList.dismiss() }
        try await ctx.waitUntil("the card goes", timeout: 5) { app.cards.top == nil && !PasskeyModal.holdsAny }

        let canceled = try await present(save)
        try await firstStepWaits(4)
        touchID.touch(recognised: true)
        try await ctx.waitUntil("Save went to Chromium", timeout: 3) { canceled.actions == [.createPasskeyAccept] }
        app.cards.topList.dismiss()
        try await ctx.waitUntil("the card goes and holds nothing", timeout: 5) { app.cards.top == nil && !PasskeyModal.holdsAny }
        ctx.expect(passwords.passkeyCards.approvals.isEmpty, "its touch dropped")
        _ = await store(canceled, create: true).value
        ctx.expectEqual(touchID.sheetReasons.count, 6, "the sheet asked")
        touchID.available = false
        let later = try await present(save)
        later.close(succeeded: true)
        try await ctx.waitUntil("a later card goes with Chromium's close", timeout: 3) { app.cards.top == nil }
        touchID.available = true
      }

      try await ctx.step("sign in with one of Dew's passkeys: the glyph is the first step; Use password asks with the store's sheet, its yes signs in") {
        let request = try await present(signInOne)
        try await firstStepWaits(5)
        ctx.expect(!shown("modal.passkey.button.Continue"), "no Continue: the touch is the Continue")
        await ctx.sleep(0.5)
        ctx.capture(w, "passkey-card-first-step-signin")
        try await press("modal.passkey.usePassword")
        try await ctx.waitUntil("Continue went to Chromium", timeout: 3) { request.actions == [.priorityConfirm] }
        ctx.expectEqual(touchID.sheetReasons.last, "sign in to localhost as \(octocat)", "the sheet asked with the store's words")
        ctx.expectEqual(touchID.sheetReasons.count, 7, "once")
        let ok = await store(request, create: false).value
        ctx.expect(ok, "the sheet's yes is this request's")
        ctx.expectEqual(touchID.sheetReasons.count, 7, "no second sheet")
        passwords.passkeyCards.answered(rpID: site, browser: browser, status: .ok)
        try await ctx.waitUntil("Signed in, then the card goes", timeout: 5) { app.cards.top == nil }
      }

      try await ctx.step("a failed touch on the first step: the strip becomes Use Password, no glyph, nothing opens; picked, the sheet asks; its no cancels the request") {
        touchID.passwordAnswer = false
        let request = try await present(save)
        try await firstStepWaits(6)
        touchID.touch(recognised: false)
        try await ctx.waitUntil("the Use Password row", timeout: 5) { ScriptedTouchIDAuthenticator.showsPasswordRow(in: w) }
        await ctx.sleep(0.6)
        ctx.expectEqual(touchID.sheetReasons.count, 7, "nothing opens by itself")
        ctx.expect(request.actions.isEmpty, "nothing answered yet")
        try await E2EWindowHelpers.captureBothAppearances(ctx, w, "passkey-store-card-gave-up", always: true)
        try await press("modal.passkey.usePassword")
        try await ctx.waitUntil("the request canceled", timeout: 5) { request.actions == [.cancel] }
        ctx.expectEqual(touchID.sheetReasons.count, 8, "the sheet asked once, picked")
        try await ctx.waitUntil("the card goes", timeout: 5) { app.cards.top == nil }
        ctx.expect(passwords.passkeyCards.approvals.isEmpty, "nothing approved")
        touchID.passwordAnswer = true
      }

      try await ctx.step("Other Ways and Cancel on the first step: the glyph's wait ends, nothing approved") {
        let request = try await present(save)
        try await firstStepWaits(7)
        let wait = try ctx.unwrap(touchID.current, "the wait")
        try await press("modal.passkey.button.Cancel")
        try await ctx.waitUntil("the wait ended and the card went", timeout: 5) { !wait.isWaiting && app.cards.top == nil }
        ctx.expectEqual(request.actions, [.cancel], "Cancel only")
        ctx.expect(passwords.passkeyCards.approvals.isEmpty, "nothing approved")
      }

      try await ctx.step("a pick among several of Dew's passkeys: the card asks when the store does; Touch ID gone by then leaves the Use Password row, and picked, the sheet asks") {
        let request = try await present(signInList)
        ctx.expect(!shown("modal.passkey.touchID"), "no glyph on the list")
        try await press("modal.passkey.mechanism.0")
        try await ctx.waitUntil("the card's Touch ID step", timeout: 3) { shown("modal.passkey.step.touchID") }
        let asked = store(request, create: false)
        try await ctx.waitUntil("a Touch ID wait in the card", timeout: 5) { touchID.started == 8 && touchID.current?.isWaiting == true }
        touchID.touch(recognised: true)
        let ok = await asked.value
        ctx.expect(ok, "the touch")
        passwords.passkeyCards.answered(rpID: site, browser: browser, status: .ok)
        try await ctx.waitUntil("the card goes", timeout: 5) { app.cards.top == nil }

        let again = try await present(signInList)
        try await press("modal.passkey.mechanism.0")
        try await ctx.waitUntil("the card's Touch ID step", timeout: 3) { shown("modal.passkey.step.touchID") }
        touchID.available = false
        let asking = store(again, create: false)
        try await ctx.waitUntil("the Use Password row", timeout: 5) { ScriptedTouchIDAuthenticator.showsPasswordRow(in: w) }
        await ctx.sleep(0.4)
        ctx.expectEqual(touchID.sheetReasons.count, 8, "nothing opens by itself")
        try await press("modal.passkey.usePassword")
        let gone = await asking.value
        ctx.expect(gone, "the sheet's yes")
        ctx.expectEqual(touchID.sheetReasons.count, 9, "the sheet asked once, picked")
        passwords.passkeyCards.answered(rpID: site, browser: browser, status: .ok)
        try await ctx.waitUntil("the card goes", timeout: 5) { app.cards.top == nil }
      }

      try await ctx.step("a Mac without Touch ID: Save as before, the card goes with Chromium and the sheet asks") {
        let request = try await present(save)
        ctx.expect(shown("modal.passkey.button.Save") && !shown("modal.passkey.touchID"), "Save, no glyph")
        try await press("modal.passkey.button.Save")
        let asked = store(request, create: true)
        try await ctx.waitUntil("the card goes with Chromium's close", timeout: 5) { app.cards.top == nil }
        let ok = await asked.value
        ctx.expect(ok, "the sheet answered")
        ctx.expectEqual(touchID.sheetReasons.count, 10, "with the sheet")
        ctx.expectEqual(touchID.started, 8, "no wait")
      }

      try await ctx.step("Use password's sheet up on the first step, then Cancel: the sheet goes, nothing approved") {
        touchID.available = true
        sheet.holds = true
        let request = try await present(save)
        try await firstStepWaits(9)
        try await press("modal.passkey.usePassword")
        try await ctx.waitUntil("the store's sheet is up", timeout: 3) { sheet.isUp }
        try await press("modal.passkey.button.Cancel")
        try await ctx.waitUntil("the sheet taken down, the card gone", timeout: 5) { sheet.takenDown == 1 && !sheet.isUp && app.cards.top == nil }
        ctx.expectEqual(request.actions, [.cancel], "Cancel only")
        ctx.expect(passwords.passkeyCards.approvals.isEmpty, "nothing approved")
        sheet.holds = false
      }

      // A sign-in no card of Chromium's showed (a pick in the list under the field, a request naming a passkey on this
      // Mac): the store's question comes from the page's own browser and asks in Dew's card over the page, not with the
      // sheet. A question from a browser Dew shows no page for (4242 above) still gets the sheet.
      let asking = try ctx.unwrap(app.runtime.browser(forTabID: tabID)?.id, "the page's browser")
      @MainActor func storeQuestionWaits() async throws -> Int {
        try await ctx.waitUntil("the card over the page", timeout: 3) { shown("modal.passkey.step.selectPriorityMechanism") }
        try await ctx.waitUntil("the glyph waits", timeout: 5) { touchID.current?.isWaiting == true }
        ctx.expect(shown("modal.passkey.touchID") && shown("modal.passkey.usePassword"), "the glyph and Use password")
        ctx.expect(!shown("modal.passkey.button.Continue") && !shown("modal.passkey.button.Other Ways"),
                   "no Continue (the touch is it) and no other way")
        ctx.expect(shown("modal.passkey.button.Cancel"), "Cancel")
        return touchID.started
      }

      try await ctx.step("a pick in the field's list: Dew's card asks over the page, a touch signs in with no sheet") {
        let sheets = touchID.sheetReasons.count
        passwords.controller.setPasskeyRequest(tabID: tabID, passkeys: [
          .init(credentialID: Data([1]), rpID: site, userName: octocat, displayName: "The Octocat"),
        ], otherDevice: true)
        let b = try await ctx.readyBrowser(d, w, tree["p"])
        try await clickInPage(ctx, b, w, "document.getElementById('username')")
        try await ctx.waitUntil("the list shows the passkey", timeout: 5) { passwords.controller.suggestions[tabID]?.visible == true }
        await ctx.sleep(0.4)
        try await E2EWindowHelpers.captureBothAppearances(ctx, w, "passkey-store-question-list", always: true)
        // The pick: the list goes, Chromium hands the request to the store, which asks.
        passwords.controller.endPasskeyRequest(tabID: tabID)
        passwords.controller.hide(tabID: tabID)
        let asked = store(nil, create: false, from: asking)
        _ = try await storeQuestionWaits()
        await ctx.sleep(0.5)
        try await E2EWindowHelpers.captureBothAppearances(ctx, w, "passkey-store-question-card", always: true)
        touchID.touch(recognised: true)
        let ok = await asked.value
        ctx.expect(ok, "the touch is the sign-in's yes (UV)")
        ctx.expectEqual(touchID.sheetReasons.count, sheets, "no sheet")
        passwords.passkeyCards.answered(rpID: site, browser: asking, status: .ok)
        try await ctx.waitUntil("Signed in", timeout: 3) { shown("modal.passkey.done") }
        try await ctx.waitUntil("the card goes", timeout: 5) { app.cards.top == nil }
      }

      try await ctx.step("the store's card: Use password's sheet answers; Cancel and the store giving up answer no; no Touch ID asks with the sheet and no card") {
        let sheets = touchID.sheetReasons.count
        let password = store(nil, create: false, from: asking)
        _ = try await storeQuestionWaits()
        try await press("modal.passkey.usePassword")
        let viaSheet = await password.value
        ctx.expect(viaSheet, "the sheet's yes")
        ctx.expectEqual(touchID.sheetReasons.last, "sign in to localhost as \(octocat)", "the sheet asked with the store's words")
        ctx.expectEqual(touchID.sheetReasons.count, sheets + 1, "once")
        passwords.passkeyCards.answered(rpID: site, browser: asking, status: .ok)
        try await ctx.waitUntil("the card goes", timeout: 5) { app.cards.top == nil }

        // Several of Dew's passkeys could answer (no account): the same card.
        let canceled = store(nil, create: false, account: nil, from: asking)
        _ = try await storeQuestionWaits()
        let wait = try ctx.unwrap(touchID.current, "the wait")
        try await press("modal.passkey.button.Cancel")
        let no = await canceled.value
        ctx.expect(!no, "Cancel is no")
        try await ctx.waitUntil("the wait ended and the card went", timeout: 5) { !wait.isWaiting && app.cards.top == nil }

        let abandoned = store(nil, create: false, from: asking)
        _ = try await storeQuestionWaits()
        abandoned.cancel()
        let gaveUp = await abandoned.value
        ctx.expect(!gaveUp, "the store stopped waiting: no")
        try await ctx.waitUntil("the card goes with it", timeout: 5) { app.cards.top == nil && !PasskeyModal.holdsAny }
        ctx.expectEqual(touchID.sheetReasons.count, sheets + 1, "no sheet for either")

        touchID.available = false
        let noTouchID = await store(nil, create: false, from: asking).value
        ctx.expect(noTouchID, "the sheet's yes")
        ctx.expectEqual(touchID.sheetReasons.count, sheets + 2, "the sheet asked")
        ctx.expect(app.cards.top == nil, "no card")
        touchID.available = true
      }
      // Every glyph touched sat on screen at the size macOS draws its own Touch ID view at (it cancels at any other).
      ctx.expect(ScriptedTouchIDAuthenticator.systemSize(.small).width > 0, "macOS's view has a size to check against")
      ctx.expect(touchID.sizeMismatches.isEmpty, "every touched glyph at macOS's own size", "\(touchID.sizeMismatches)")
    }

    s.test("prompts: Dew's own passkey store: a site creates a passkey, signs in from the card and the field's list, and checks each (patch 0067)",
           timeout: 150, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      if DewEngineBootstrap.diagnostics(ctx.engine)["passkeyStore"] as? Bool != true {
        try ctx.envBlocked("this engine has no Chromium patch 0067 (Dew's own passkey store)")
      }
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let passwords = try ctx.unwrap(app.passwords, "the password manager")
      for passkey in passwords.allPasskeys() { passwords.deletePasskey(passkey) }
      ctx.onCleanup {
        while app.cards.top != nil { app.cards.topList.dismiss() }
        for passkey in passwords.allPasskeys() { passwords.deletePasskey(passkey) }
      }
      // localhost: an IP address can't be a passkey's site.
      var page = URLComponents(url: try ctx.fixture("/dialogs/passkey-rp.html"), resolvingAgainstBaseURL: false)!
      page.host = "localhost"
      let tree = try await ctx.workspace(d, "Passkey store", tree: [("p", [])], urls: [try ctx.unwrap(page.url, "localhost URL")])
      try await ctx.clickRow(d, w, tree["p"])
      let b = try await ctx.readyBrowser(d, w, tree["p"])
      let tabID = try ctx.unwrap(app.activeTabID, "the page's tab")
      @MainActor func shown() -> (any PasskeyRequest)? {
        if case .passkey(let r)? = app.cards.top { return r } else { return nil }
      }
      let chromiumWindows = Set(NSApp.windows.filter { $0.className.contains("NativeWidget") }.map(ObjectIdentifier.init))
      @MainActor func chromiumOpened() -> [String] {
        NSApp.windows.filter {
          $0.isVisible && $0.className.contains("NativeWidget") && !chromiumWindows.contains(ObjectIdentifier($0))
            && $0.frame.width > 200 && $0.frame.height > 100
        }.map { "\($0.className) \(NSStringFromRect($0.frame))" }
      }
      /// Answers Dew's card as the person would until the page has `key`: Save, Continue, or Dew's row in the list.
      /// `capture`: the first card of each step is saved as `<capture>-<step>`.
      @MainActor func answerCard(until key: String, capture: String) async throws -> JSONValue {
        var captured: Set<String> = []
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
          let result = try await ctx.js(b, "window.__result['\(key)'] || null")
          if !result.isNull { return result }
          if let request = shown(), !request.isClosed {
            let state = request.state
            if !captured.contains(state.step.rawValue) {
              captured.insert(state.step.rawValue)
              try? await ctx.waitUntil("the card shows \(state.step.rawValue)", timeout: 2) {
                E2EViewFrames.frame("modal.passkey.step.\(state.step.rawValue)", in: w) != nil
              }
              await ctx.sleep(0.3)
              ctx.capture(w, "\(capture)-\(state.step.rawValue)")
            }
            switch state.step {
            case .chromeProfileCreatePasskey:
              let save = try await ctx.visibleControl("modal.passkey.button.Save", in: w, "Save")
              await E2EInput.click(at: NSPoint(x: save.midX, y: save.midY), in: w)
            case .selectPriorityMechanism:
              let go = try await ctx.visibleControl("modal.passkey.button.Continue", in: w, "Continue")
              await E2EInput.click(at: NSPoint(x: go.midX, y: go.midY), in: w)
            case .mechanismSelection:
              let index = state.mechanisms.firstIndex { $0.isDewPasskey } ?? state.mechanisms.firstIndex { $0.kind == .internal }
              request.perform(.mechanism(try ctx.unwrap(index, "Dew in the list of ways: \(state.mechanisms)")))
            default:
              break
            }
          }
          await ctx.sleep(0.4)
        }
        throw E2EFailure(description: "the page never got '\(key)'")
      }

      try await ctx.step("the page sees a platform authenticator that verifies the person, and passkey autofill") {
        let available = try await ctx.waitForJS(b, "window.__result.available", timeout: 10)
        ctx.expect(available["uvpaa"].bool == true, "isUserVerifyingPlatformAuthenticatorAvailable", available.brief())
        ctx.expect(available["conditional"].bool == true, "isConditionalMediationAvailable", available.brief())
        let caps = available["capabilities"]
        ctx.expect(caps["passkeyPlatformAuthenticator"].bool == true && caps["userVerifyingPlatformAuthenticator"].bool == true
                     && caps["conditionalGet"].bool == true, "getClientCapabilities", caps.brief())
        ctx.expect(caps["immediateGet"].bool != true, "immediate sign-ins stay off", caps.brief())
      }

      try await ctx.step("create: Dew's save card, Save, and the site checks a \"none\" attestation with an ES256 key") {
        // On a Mac set up for iCloud Keychain passkeys, with the capability, a create opens macOS's passkey sheet
        // first (0067's update), which this step can't answer.
        if macSetUpForSystemPasskeys() {
          try ctx.envBlocked("this Mac is set up for iCloud Keychain passkeys, so a create opens macOS's passkey sheet first")
        }
        // Where it isn't set up, Chromium still defaults a create to iCloud Keychain for google.com or when its pref
        // says so; the pref stands in for both. The card still opens on Dew's Save, not on a phone's QR code.
        ctx.expect(DewEngineBootstrap.setChromiumPreference(ctx.engine, "webauthn.create_in_icloud_keychain", true, profile: .shared,
                                                            exempt: false), "Chromium's create-in-iCloud-Keychain default on")
        ctx.onCleanup {
          DewEngineBootstrap.setChromiumPreference(ctx.engine, "webauthn.create_in_icloud_keychain", false, profile: .shared, exempt: false)
        }
        _ = try await ctx.js(b, "(document.getElementById('create').click(), true)", userGesture: true)
        try await ctx.waitUntil("Dew's passkey card shows", timeout: 10) { shown() != nil }
        try await ctx.waitUntil("the card's first step", timeout: 5) { shown().map { $0.state.step != .notStarted } ?? false }
        let first = shown()?.state.step
        ctx.expect(first == .chromeProfileCreatePasskey, "the create opens on Dew's Save card", "\(String(describing: first))")
        let r = try await answerCard(until: "create", capture: "passkey-store-create")
        ctx.expect(r["ok"].bool == true, "created", r.brief())
        ctx.expect(r["fmt"].string == "none" && r["attStmtEmpty"].bool == true, "attestation none", r.brief())
        ctx.expect(r["rpIdHash"].bool == true && r["idMatches"].bool == true && r["trailing"].int == 0, "authenticatorData", r.brief())
        ctx.expect(r["up"].bool == true && r["uv"].bool == true && r["be"].bool == true && r["at"].bool == true && r["ed"].bool == false,
                   "flags UP UV BE AT", r.brief())
        ctx.expect(r["bs"].bool == false, "BS 0: E2E's store doesn't sync", r.brief())
        ctx.expect(r["signCount"].int == 0, "sign count 0", r.brief())
        ctx.expect(r["kty"].int == 2 && r["alg"].int == -7 && r["crv"].int == 1 && r["algorithm"].int == -7, "an ES256 COSE key", r.brief())
        // The site left attestation out ("none"): Chromium may keep Dew's AAGUID or zero it; both are valid.
        let dewAAGUID = withUnsafeBytes(of: PasskeyAuthenticator.aaguid.uuid) { Data($0) }.base64URLEncoded
        let zeros = Data(count: 16).base64URLEncoded
        ctx.expect(r["aaguid"].string == dewAAGUID || r["aaguid"].string == zeros, "Dew's AAGUID or zeros", r.brief())
        ctx.log("attestation left out: the AAGUID is \(r["aaguid"].string == dewAAGUID ? "Dew's" : "zeros")")
        ctx.expect(r["transports"].array?.compactMap(\.string) == ["internal"], "transports: this Mac only", r["transports"].brief())
        ctx.expect(r["attachment"].string == "platform" && r["credProps"].bool == true, "a platform, discoverable credential", r.brief())
        let client = r["client"]
        ctx.expect(client["type"].bool == true && client["challenge"].bool == true && client["origin"].bool == true
                     && client["crossOrigin"].bool != true, "clientDataJSON", client.brief())
        let saved = passwords.allPasskeys()
        ctx.expect(saved.count == 1 && saved.first?.rpID == "localhost" && saved.first?.userName == "octocat@example.com",
                   "Dew keeps it", "\(saved.map { "\($0.rpID) \($0.userName)" })")
        ctx.expect(chromiumOpened().isEmpty, "Chromium opened no dialog of its own", chromiumOpened().description)
        try await ctx.waitUntil("the card goes", timeout: 5) { shown() == nil }
      }

      try await ctx.step("sign in from Dew's card: the site verifies the signature with the key it got") {
        _ = try await ctx.js(b, "(document.getElementById('get').click(), true)", userGesture: true)
        try await ctx.waitUntil("Dew's passkey card shows", timeout: 10) { shown() != nil }
        let r = try await answerCard(until: "get", capture: "passkey-store-signin")
        ctx.expect(r["ok"].bool == true && r["verified"].bool == true && r["sameCredential"].bool == true, "signed in and verified", r.brief())
        ctx.expect(r["userHandle"].bool == true && r["rpIdHash"].bool == true, "the account and the site", r.brief())
        ctx.expect(r["up"].bool == true && r["uv"].bool == true && r["be"].bool == true && r["at"].bool == false && r["signCount"].int == 0,
                   "flags", r.brief())
        let client = r["client"]
        ctx.expect(client["type"].bool == true && client["challenge"].bool == true && client["origin"].bool == true, "clientDataJSON",
                   client.brief())
        try await ctx.waitUntil("the card goes", timeout: 5) { shown() == nil }
      }

      try await ctx.step("creating it again with the passkey excluded: \"Already saved in Dew\", and the site gets InvalidStateError") {
        _ = try await ctx.js(b, "(document.getElementById('again').click(), true)", userGesture: true)
        let r = try await answerCard(until: "again", capture: "passkey-store-excluded")
        ctx.expect(r["ok"].bool == false && r["error"].string == "InvalidStateError", "refused as already there", r.brief())
        ctx.expectEqual(passwords.allPasskeys().count, 1, "still one passkey")
        while app.cards.top != nil { app.cards.topList.dismiss() }
      }

      try await ctx.step("autofill: Dew's list under the field offers the passkey; picking it signs in") {
        _ = try await ctx.js(b, "(document.getElementById('conditional').click(), true)", userGesture: true)
        try await ctx.waitUntil("the page's autofill request reaches Dew", timeout: 10) {
          passwords.controller.passkeyRequests[tabID]?.passkeys.count == 1
        }
        try await clickInPage(ctx, b, w, "document.getElementById('username')")
        try await ctx.waitUntil("the list shows the passkey", timeout: 5) {
          passwords.controller.suggestions[tabID]?.visible == true && passwords.controller.suggestions[tabID]?.passkeys.count == 1
        }
        await ctx.sleep(0.4)
        ctx.capture(w, "passkey-store-autofill")
        ctx.expect(chromiumOpened().isEmpty, "no Chromium dropdown", chromiumOpened().description)
        passwords.controller.selectRow(tabID: tabID, index: 0)
        let r = try await ctx.waitForJS(b, "window.__result.conditional", timeout: 15)
        ctx.expect(r["ok"].bool == true && r["verified"].bool == true && r["sameCredential"].bool == true, "signed in from the list", r.brief())
      }

      try await ctx.step("Settings › Passwords lists the passkey beside the logins, and deletes it") {
        passwords.env.modals.present(.accountPreferences(.passwordManager), keyboardShortcut: false)
        try await ctx.waitUntil("Settings open", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "accountPreferences" }
        await ctx.sleep(1.2)
        ctx.capture(w, "passkey-store-settings")

        let passkey = try ctx.unwrap(passwords.allPasskeys().first, "the passkey")
        ctx.expect(passwords.deletePasskey(passkey), "deleted")
        ctx.expect(passwords.allPasskeys().isEmpty, "none left")
        passwords.env.modals.dismiss()
      }
    }

    // The same with Chromium's own request (patch 0067): the glyph on Dew's save card, a touch, then Chromium closes its
    // dialog and the store takes the touch for that request: saved with UV, and the card goes; signing in, Use password
    // asks with the store's sheet: signed in with UV. A pick in the list under the field has no card of Chromium's: the
    // store's question finds the page by the engine's own browser id and asks in Dew's card over it; a touch signs in.
    s.test("prompts: Dew's passkey card asks for Touch ID in itself with Chromium's request; a touch saves, Use password signs in, and a pick in the field's list asks in Dew's card, all verified (patch 0067)",
           timeout: 150, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      if DewEngineBootstrap.diagnostics(ctx.engine)["passkeyStore"] as? Bool != true {
        try ctx.envBlocked("this engine has no Chromium patch 0067 (Dew's own passkey store)")
      }
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let passwords = try ctx.unwrap(app.passwords, "the password manager")
      let touchID = ScriptedTouchIDAuthenticator()
      let original = passwords.authenticator
      let originalVerifier = passwords.passkeyService.verifier
      passwords.authenticator = touchID
      passwords.passkeyService.verifier = CardPasskeyVerifier(sheet: ScriptedPasskeySheet(touchID: touchID), cards: passwords.passkeyCards)
      for passkey in passwords.allPasskeys() { passwords.deletePasskey(passkey) }
      ctx.onCleanup {
        while app.cards.top != nil { app.cards.topList.dismiss() }
        passwords.authenticator = original
        passwords.passkeyService.verifier = originalVerifier
        for passkey in passwords.allPasskeys() { passwords.deletePasskey(passkey) }
      }
      var page = URLComponents(url: try ctx.fixture("/dialogs/passkey-rp.html"), resolvingAgainstBaseURL: false)!
      page.host = "localhost"
      let tree = try await ctx.workspace(d, "Passkey Touch ID engine", tree: [("p", [])], urls: [try ctx.unwrap(page.url, "localhost URL")])
      try await ctx.clickRow(d, w, tree["p"])
      let b = try await ctx.readyBrowser(d, w, tree["p"])
      let tabID = try ctx.unwrap(app.activeTabID, "the page's tab")
      @MainActor func shown(_ id: String) -> Bool { E2EViewFrames.frame(id, in: w) != nil }
      @MainActor func press(_ id: String) async throws {
        let f = try await ctx.visibleControl(id, in: w, id)
        await E2EInput.click(at: NSPoint(x: f.midX, y: f.midY), in: w)
      }

      try await ctx.step("create: the glyph on Dew's save card, a touch saves with UV once Chromium hands the request to the store") {
        _ = try await ctx.js(b, "(document.getElementById('create').click(), true)", userGesture: true)
        try await ctx.waitUntil("Dew's save card", timeout: 10) { shown("modal.passkey.step.chromeProfileCreatePasskey") }
        try await ctx.waitUntil("a Touch ID wait on the first step", timeout: 10) { touchID.current?.isWaiting == true }
        ctx.expect(shown("modal.passkey.touchID") && !shown("modal.passkey.button.Save"), "the glyph, no Save")
        await ctx.sleep(0.5)
        ctx.expectEqual(touchID.started, 1, "one wait for the card, however Chromium updates it (no glyph made twice)")
        ctx.expect(touchID.sheetReasons.isEmpty, "no sheet", "\(touchID.sheetReasons)")
        touchID.touch(recognised: true)
        let r = try await ctx.waitForJS(b, "window.__result.create", timeout: 15)
        ctx.expect(r["ok"].bool == true && r["uv"].bool == true, "created, verified", r.brief())
        ctx.expectEqual(passwords.allPasskeys().count, 1, "Dew keeps it")
        try await ctx.waitUntil("the card goes", timeout: 5) { app.cards.top == nil }
        ctx.expect(touchID.sheetReasons.isEmpty, "still no sheet", "\(touchID.sheetReasons)")
      }

      try await ctx.step("sign in: Use password on the card asks with the store's sheet; its yes signs in with UV") {
        let before = touchID.started
        _ = try await ctx.js(b, "(document.getElementById('get').click(), true)", userGesture: true)
        try await ctx.waitUntil("Dew's sign-in card", timeout: 10) {
          shown("modal.passkey.step.selectPriorityMechanism") || shown("modal.passkey.step.mechanismSelection")
        }
        // One of Dew's passkeys: the glyph on the first step; several: a pick, then the card asks.
        if !shown("modal.passkey.step.selectPriorityMechanism") { try await press("modal.passkey.mechanism.0") }
        try await ctx.waitUntil("a Touch ID wait in the card", timeout: 10) { touchID.started > before && touchID.current?.isWaiting == true }
        await ctx.sleep(0.5)
        ctx.expectEqual(touchID.started, before + 1, "one wait for the card (no glyph made twice)")
        try await press("modal.passkey.usePassword")
        let r = try await ctx.waitForJS(b, "window.__result.get", timeout: 15)
        ctx.expect(r["ok"].bool == true && r["uv"].bool == true, "signed in, verified", r.brief())
        ctx.expectEqual(touchID.sheetReasons, ["sign in to localhost as octocat@example.com"], "the sheet asked once")
        try await ctx.waitUntil("the card goes", timeout: 5) { app.cards.top == nil }
      }

      try await ctx.step("a pick in the field's list: Dew's card over the page waits for Touch ID; a touch signs in with UV, no sheet") {
        let before = touchID.started, sheets = touchID.sheetReasons.count
        _ = try await ctx.js(b, "(document.getElementById('conditional').click(), true)", userGesture: true)
        try await ctx.waitUntil("the page's autofill request reaches Dew", timeout: 10) {
          passwords.controller.passkeyRequests[tabID]?.passkeys.count == 1
        }
        try await clickInPage(ctx, b, w, "document.getElementById('username')")
        try await ctx.waitUntil("the list shows the passkey", timeout: 5) {
          passwords.controller.suggestions[tabID]?.visible == true && passwords.controller.suggestions[tabID]?.passkeys.count == 1
        }
        passwords.controller.selectRow(tabID: tabID, index: 0)
        try await ctx.waitUntil("Dew's card for the store's question", timeout: 10) { shown("modal.passkey.step.selectPriorityMechanism") }
        try await ctx.waitUntil("a Touch ID wait in the card", timeout: 10) { touchID.started > before && touchID.current?.isWaiting == true }
        ctx.expect(touchID.sheetReasons.count == sheets, "no sheet while the card asks", "\(touchID.sheetReasons)")
        touchID.touch(recognised: true)
        let r = try await ctx.waitForJS(b, "window.__result.conditional", timeout: 15)
        ctx.expect(r["ok"].bool == true && r["uv"].bool == true && r["sameCredential"].bool == true && r["verified"].bool == true,
                   "signed in from the list, verified", r.brief())
        ctx.expectEqual(touchID.sheetReasons.count, sheets, "still no sheet")
        try await ctx.waitUntil("the card goes", timeout: 5) { app.cards.top == nil }
      }

      try await ctx.step("a touch on the passkey in the field's list signs in with UV: no card, no sheet") {
        let before = touchID.started, sheets = touchID.sheetReasons.count
        _ = try await ctx.js(b, "(delete window.__result.conditional, document.getElementById('conditional').click(), true)", userGesture: true)
        try await ctx.waitUntil("the page's autofill request reaches Dew", timeout: 10) {
          passwords.controller.passkeyRequests[tabID]?.passkeys.count == 1
        }
        try await clickInPage(ctx, b, w, "document.getElementById('username')")
        try await ctx.waitUntil("the list shows the passkey", timeout: 5) {
          passwords.controller.suggestions[tabID]?.visible == true && passwords.controller.suggestions[tabID]?.passkeys.count == 1
        }
        try await ctx.waitUntil("the list's Touch ID wait on the highlighted passkey", timeout: 5) {
          touchID.started > before && touchID.current?.isWaiting == true && ListTouchIDProbe.glyphRow(in: w) == 0
        }
        ctx.expect(app.cards.top == nil, "no card: the list asks itself")
        touchID.touch(recognised: true)
        let r = try await ctx.waitForJS(b, "window.__result.conditional", timeout: 15)
        ctx.expect(r["ok"].bool == true && r["uv"].bool == true && r["sameCredential"].bool == true && r["verified"].bool == true,
                   "signed in from the list's touch, verified", r.brief())
        ctx.expectEqual(touchID.sheetReasons.count, sheets, "no sheet")
        ctx.expect(!shown("modal.passkey.step.selectPriorityMechanism") && app.cards.top == nil, "and no card")
      }
      // Every glyph touched sat on screen at the size macOS draws its own Touch ID view at (it cancels at any other).
      ctx.expect(ScriptedTouchIDAuthenticator.systemSize(.small).width > 0, "macOS's view has a size to check against")
      ctx.expect(touchID.sizeMismatches.isEmpty, "every touched glyph at macOS's own size", "\(touchID.sizeMismatches)")
    }
  }
}

/// The store's last answer to a page, made the way the engine's calls make it: a store of its own answers a create
/// with the passkey excluded (after its yes), or a sign-in with its Touch ID turned down (`PasskeyCard`'s Dew outcomes).
@MainActor
enum StoreAnswers {
  final class Verifier: PasskeyVerifying {
    var answer = true
    var canVerify: Bool { true }
    func verify(reason: String) async -> Bool { answer }
  }

  static func record(_ status: PasskeyService.Status, rpID: String) async {
    let store = InMemoryPasskeyStore()
    let verifier = Verifier()
    let service = PasskeyService(authenticator: PasskeyAuthenticator(store: store), verifier: verifier)
    let hash = Data(repeating: 1, count: 32).base64URLEncoded
    let user: [String: Any] = ["id": Data([9]).base64URLEncoded, "name": "octocat@example.com", "displayName": "The Octocat"]
    let make: [String: Any] = ["rpId": rpID, "clientDataHash": hash, "algorithms": [-7], "user": user]
    let made = (try? JSONSerialization.jsonObject(with: await service.handle(kind: "make", json: (try? JSONSerialization.data(withJSONObject: make)) ?? Data()))) as? [String: Any]
    let id = made?["credentialId"] as? String ?? ""
    if status == .excluded {
      var again = make
      again["exclude"] = [id]
      _ = await service.handle(kind: "make", json: (try? JSONSerialization.data(withJSONObject: again)) ?? Data())
    } else {
      verifier.answer = false
      let get: [String: Any] = ["rpId": rpID, "clientDataHash": hash, "allow": [id]]
      _ = await service.handle(kind: "get", json: (try? JSONSerialization.data(withJSONObject: get)) ?? Data())
    }
  }
}

/// The store's sheet in E2E, scripted by the Touch ID stand-in: what it was asked, and its answer
/// (`ScriptedTouchIDAuthenticator.passwordAnswer`). Unlike E2E's own verifier, which says yes unasked. With `holds`, it
/// stays up until taken down (its task canceled, as macOS's sheet goes with `LocalPasskeyVerifier`'s): `isUp`,
/// `takenDown`.
@MainActor
final class ScriptedPasskeySheet: PasskeyVerifying {
  let touchID: ScriptedTouchIDAuthenticator
  var holds = false
  private(set) var takenDown = 0
  private var up: CheckedContinuation<Bool, Never>?
  var isUp: Bool { up != nil }
  init(touchID: ScriptedTouchIDAuthenticator) { self.touchID = touchID }
  var canVerify: Bool { true }

  func verify(reason: String) async -> Bool {
    let answer = await touchID.authenticate(reason: reason)
    guard holds else { return answer }
    return await withTaskCancellationHandler {
      await withCheckedContinuation { up = $0 }
    } onCancel: {
      Task { @MainActor in self.takeDown() }
    }
  }

  private func takeDown() {
    guard let up else { return }
    self.up = nil
    takenDown += 1
    up.resume(returning: false)
  }
}
