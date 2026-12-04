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
        // As on a Mac with iCloud Keychain set up, where Chromium defaults a create to it (a way Dew doesn't list): the
        // card still opens on Dew's Save, not on a phone's QR code. The hosts have no iCloud Keychain, so the pref stands in.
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
