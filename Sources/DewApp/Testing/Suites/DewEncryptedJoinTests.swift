#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Encrypted sync's "Approve on another Mac" against the mock server, the
/// test playing the other device with `SyncJoin`: the account switched on from the server; this Mac approving a new
/// one on its Needs you card (no answer before Show numbers, the card's digits, Show numbers and Allow refused to agents,
/// `dew ui click` and `dew press` refused while the card shows, the person's Allow, Don't allow, a request that runs
/// out); then this Mac as the new one (its own card, the page's digits, nobody answered and Ask again, the key from
/// another Mac's Allow). Light and dark captures of both Macs' screens. Never in a private run.
final class DewEncryptedJoinSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("encrypted-join") { s in
      s.summary = "Encrypted sync: approving another Mac with six digits, and this Mac approved — mock server"
      s.test("the server's switch seals; Allow (refused to agents), Don't allow and expiry on the card; the new Mac's page and its key",
             timeout: 240, requires: [.fixtures, .shellDriver, .realEngine, .captures]) { ctx in
        try DewSyncSuites.refusePrivateRun(ctx)
        try await E2EDew.resetMock(ctx)
        let (_, w) = try await ctx.shell()
        // A 2x run (`DEW_E2E_PIXEL_2X=1`): the window on the host's Retina screen for the captures.
        try await PixelScreen.moveToTwoX(w, ctx)
        let app = try ctx.unwrap(E2EDew.app, "app")
        let backend = try E2EDew.backend(ctx)
        let sync = try ctx.unwrap(backend.sync, "cloud sync")
        let live = try ctx.unwrap(app.liveSync, "live sync")
        let email = "encrypted-join@example.com"
        try await E2EDew.signIn(ctx, email: email)
        let savedAutoSync = sync.autoSync
        // The hour's join requests and answers are counted across launches: each test starts from none.
        LiveKeyRequests.forgetCounts(in: app.defaults)
        ctx.onCleanup { LiveKeyRequests.forgetCounts(in: app.defaults) }
        let previousScheme = app.colorScheme
        ctx.onCleanup {
          sync.setAutoSync(savedAutoSync, showNotification: false)
          app.colorScheme = previousScheme
          RecoveryCodeNudge.forget(live: live, defaults: app.defaults)
          for tab in app.library.allTabs where tab.isRecoveryCodePage { app.actions.removeTab(tab, userInitiated: false, canUndo: false) }
        }
        @MainActor func click(_ id: String) async throws {
          let f = try await ctx.visibleControl(id, in: w, id)
          await E2EInput.click(at: NSPoint(x: f.midX, y: f.midY), in: w)
        }
        /// A Needs you card's button: after the card's guard (no answer in the double-click interval after it came up or
        /// changed, `NeedsYou.inGuard`).
        @MainActor func cardClick(_ id: String) async throws {
          _ = try await ctx.visibleControl(id, in: w, id)
          await ctx.sleep(0.7)
          try await click(id)
        }
        @MainActor func shoot(_ name: String) async {
          await ctx.sleep(0.4)
          ctx.capture(w, name)
          app.colorScheme = .dark
          await ctx.sleep(0.8)
          ctx.capture(w, name + "-dark")
          app.colorScheme = previousScheme
          await ctx.sleep(0.5)
        }
        @MainActor func row(_ id: String) async throws -> JSONValue? {
          (try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["records"].array ?? [])
            .first { $0["collection"].string == SyncJoin.collection && $0["id"].string == id }
        }
        /// A push as another device.
        @MainActor func push(_ device: String, _ change: [String: Any]) async throws {
          let answer = try await E2EDew.mock(ctx, "POST", "/__mock/records", body: ["email": email, "deviceId": device, "changes": [change]])
          ctx.expect((answer["rejected"].array ?? []).isEmpty, "\(device)'s change was taken", "\(answer["rejected"])")
        }
        let now = { Date().timeIntervalSince1970 * 1000 }
        func set(_ id: String, _ fields: [String: Any], create: Bool = false) -> [String: Any] {
          var change: [String: Any] = ["collection": SyncJoin.collection, "id": id, "set": fields.mapValues { [$0, now()] as [Any] }]
          if create { change["create"] = true }
          return change
        }
        /// Another device asks; the card shows, and this Mac answers only once the person presses Show numbers.
        @MainActor func ask(_ asker: SyncJoin.Asker, as device: String, shot: String? = nil) async throws -> String {
          try await push(device, set(device, ["name": "MacBook Air", "commit": asker.commit, "made": now()], create: true))
          try await ctx.waitUntil("the card for \(device)", timeout: 30, poll: 0.3) {
            await live.syncNow()
            return app.keyRequestShown?.id == device && app.keyRequestShown?.stage == .asking
          }
          ctx.expect(try await row(device)?["fields"]["answer"].string == nil, "no answer before Show numbers")
          if let shot { await shoot(shot) }
          await ctx.sleep(0.5)
          ctx.expect(app.keyRequestShown?.id == device && E2EViewFrames.frame("needsYou.keyRequest.show", in: w) != nil,
                     "the card still asks for \(device)", "\(live.keyRequests.approvals) ask \(live.keyRequests.ask) needs \(live.needsHistoryKey)")
          try await cardClick("needsYou.keyRequest.show")
          var answer: String?
          try await ctx.waitUntil("this Mac answered \(device)", timeout: 30, poll: 0.3) {
            await live.syncNow()
            answer = try await row(device)?["fields"]["answer"].string
            return answer != nil
          }
          return try ctx.unwrap(answer, "the answer")
        }

        // 1. The server switches the account on: this Mac makes the key and seals, with sync.encryptedHistory off.
        try await E2EDew.mock(ctx, "POST", "/__mock/encrypted-sync", body: ["email": email, "on": true])
        sync.setAutoSync([.session], showNotification: false)
        try await ctx.waitUntil("the account's key made here", timeout: 30, poll: 0.3) {
          await live.syncNow()
          return live.serverSeals && live.hasHistoryKey && live.canMakeRecoveryCode
        }
        let account = try ctx.unwrap(sync.currentAccountID, "the account").uuidString
        let key = try ctx.unwrap(try live.keyStore?.load(account: account), "the key kept here")

        // 2. A new Mac asks: the card shows the digits it shows.
        let asker = SyncJoin.Asker()
        let answer = try await ask(asker, as: "e2e-new-mac", shot: "encrypted-join-ask")
        // The request goes to a notification exactly when its card can't show (`NeedsYou.notifies`), from the app's own
        // watch, not a window's. A background run counts as Dew in front with a window for the card, so it isn't
        // notified there.
        let shown = try ctx.unwrap(app.keyRequestShown, "the request")
        let needsYou = app.services.needsYou
        try await ctx.waitUntil("the request's notification decided", timeout: 5, poll: 0.1) {
          needsYou.gateLog.contains { $0.id == NeedsYou.keyRequestID(shown) }
        }
        let gate = needsYou.gateLog.last { $0.id == NeedsYou.keyRequestID(shown) }
        ctx.expectEqual(KeyRequestNotification.wasPosted(shown), gate?.posts, "notified exactly when its card can't show")
        try await push("e2e-new-mac", set("e2e-new-mac", ["pub": asker.pub, "nonce": asker.nonce]))
        try await ctx.waitUntil("the card's digits", timeout: 30, poll: 0.3) {
          await live.syncNow()
          return app.keyRequestShown?.digits != nil
        }
        ctx.expectEqual(app.keyRequestShown?.digits, asker.digits(answer: answer, account: account), "the same digits as the new Mac")
        ctx.expectEqual(app.keyRequestShown?.name, "MacBook Air", "named by its model")
        let approveCard = NeedsYou.keyRequestID(try ctx.unwrap(app.keyRequestShown, "the request"))
        _ = try await ctx.visibleControl("needsYou.keyLine.\(approveCard)", in: w, "the card's digits")
        await shoot("encrypted-join-approve")

        // 3. Allow is the person's: an agent's is refused, and so is any dew ui input or dew press while the card shows.
        let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
        let dew = try await UISuites().agentDew(ctx, delegate)
        let allowButton = try await ctx.visibleControl("needsYou.keyRequest.allow", in: w, "Allow")
        let clicked = await dew(["ui", "click", "\(Int(allowButton.midX)),\(Int(w.frame.height - allowButton.midY))"], [:])
        ctx.expectEqual(clicked.status, DewCommands.AgentExit.asking, "dew ui click on Allow is refused")
        ctx.expectEqual(await dew(["press", "return"], [:]).status, DewCommands.AgentExit.asking, "and dew press")
        ctx.expectEqual(await dew(["ui", "state"], [:]).status, 0, "dew ui state still answers")
        await AgentInput.during { app.allowKeyRequest("e2e-new-mac") }
        ctx.expect(AgentInput.refused?.contains("Only you") == true, "an agent's Allow is refused", AgentInput.refused ?? "")
        AgentInput.refused = nil
        await ctx.sleep(0.5)
        await live.syncNow()
        ctx.expect(try await row("e2e-new-mac")?["fields"]["sealed"].string == nil, "nothing sealed to it")
        ctx.expect(app.keyRequestShown != nil, "the card stays")

        // 4. The person's Allow: the key, sealed to the new Mac, opens there.
        try await cardClick("needsYou.keyRequest.allow")
        var sealed: String?
        try await ctx.waitUntil("sealed to the new Mac", timeout: 15, poll: 0.3) {
          sealed = try await row("e2e-new-mac")?["fields"]["sealed"].string
          return sealed != nil
        }
        ctx.expectEqual(asker.open(try ctx.unwrap(sealed, "sealed"), answer: answer, account: account, device: "e2e-new-mac", keyID: key.id), key,
                        "the new Mac opens the account's key")
        try await ctx.waitUntil("the card went", timeout: 5) {
          app.keyRequestShown == nil && E2EViewFrames.frame("needsYou.card.\(approveCard)", in: w) == nil
        }
        try await push("e2e-new-mac", ["collection": SyncJoin.collection, "id": "e2e-new-mac", "delete": now()])

        // 5. Don't allow.
        let refused = SyncJoin.Asker()
        _ = try await ask(refused, as: "e2e-new-mac")
        try await push("e2e-new-mac", set("e2e-new-mac", ["pub": refused.pub, "nonce": refused.nonce]))
        try await ctx.waitUntil("the second card's digits", timeout: 30, poll: 0.3) {
          await live.syncNow()
          return app.keyRequestShown?.digits != nil
        }
        try await cardClick("needsYou.keyRequest.refuse")
        try await ctx.waitUntil("refused", timeout: 15, poll: 0.3) { try await row("e2e-new-mac")?["fields"]["refused"].double != nil }
        ctx.expect(try await row("e2e-new-mac")?["fields"]["sealed"].string == nil, "nothing sealed")
        try await ctx.waitUntil("the card went", timeout: 5) { app.keyRequestShown == nil }
        try await push("e2e-new-mac", ["collection": SyncJoin.collection, "id": "e2e-new-mac", "delete": now()])

        // 6. A request that runs out: its card goes. Show numbers is the person's too.
        try await push("e2e-other-mac", set("e2e-other-mac", ["name": "MacBook Air", "commit": SyncJoin.Asker().commit, "made": now()], create: true))
        try await ctx.waitUntil("a card for it", timeout: 30, poll: 0.3) {
          await live.syncNow()
          return app.keyRequestShown?.id == "e2e-other-mac"
        }
        await AgentInput.during { app.showKeyRequestNumbers("e2e-other-mac") }
        ctx.expect(AgentInput.refused?.contains("Only you") == true, "an agent's Show numbers is refused", AgentInput.refused ?? "")
        AgentInput.refused = nil
        await ctx.sleep(0.5)
        await live.syncNow()
        ctx.expect(try await row("e2e-other-mac")?["fields"]["answer"].string == nil, "not answered")
        // Closed with ✕: it answers nothing, and dew ui takes input again (nothing on screen asks).
        ctx.expectEqual(await dew(["ui", "key", "escape"], [:]).status, DewCommands.AgentExit.asking, "refused while the card shows")
        let otherCard = NeedsYou.keyRequestID(try ctx.unwrap(app.keyRequestShown, "the other request"))
        try await cardClick("needsYou.dismiss.\(otherCard)")
        try await ctx.waitUntil("the card closed", timeout: 5) {
          E2EViewFrames.frame("needsYou.card.\(otherCard)", in: w) == nil
        }
        ctx.expect(live.keyRequests.approvals.contains { $0.id == "e2e-other-mac" }, "the request still waits")
        ctx.expect(app.keyRequestShown == nil, "and no card shows it")
        ctx.expectEqual(await dew(["ui", "key", "escape"], [:]).status, 0, "dew ui takes keys again")
        await live.syncNow()
        ctx.expect(try await row("e2e-other-mac")?["fields"]["refused"].double == nil, "and nothing was answered")
        try await E2EDew.mock(ctx, "POST", "/__mock/keyjoin/expire", body: ["email": email, "id": "e2e-other-mac"])
        try await ctx.waitUntil("the expired request went", timeout: 30, poll: 0.3) {
          await live.syncNow()
          return live.keyRequests.approvals.isEmpty
        }

        // 7. This Mac as the new one (its key let go): it asks by itself; the page and the card.
        live.keyStore?.delete(account: account)
        sync.setAutoSync([], showNotification: false)
        sync.setAutoSync([.session], showNotification: false)
        try await ctx.waitUntil("waiting for the key", timeout: 30, poll: 0.3) { live.needsHistoryKey }
        try await ctx.waitUntil("this Mac asked by itself", timeout: 30, poll: 0.3) {
          await live.syncNow()
          return try await row(backend.config.deviceID)?["fields"]["commit"].string != nil
        }
        let me = backend.config.deviceID
        // The page that lets it in opened by itself, in front, once (led by the approve step), and Settings › Account ›
        // Sync says what it waits for.
        let accountUUID = try ctx.unwrap(sync.currentAccountID, "the account")
        ctx.onCleanup { app.defaults.removeObject(forKey: AppServices.joinPageOpenedKey(accountUUID)) }
        try await ctx.waitUntil("the page opened by itself", timeout: 10) { DewCommands.showsRecoveryCode(app) }
        _ = try await ctx.visibleControl("recovery.joinLine", in: w, "the approve step leads")
        await shoot("encrypted-join-new-mac-opened")
        let modals = try ctx.unwrap(app.commandSystem?.env.modals, "modals")
        modals.present(.accountPreferences(.account))
        _ = try await ctx.visibleControl("preferences.button.sync.openJoin", in: w, "Open, in Sync now's place",
                                         scrollingIn: "preferences.account.list")
        await shoot("encrypted-join-new-mac-settings")
        modals.dismiss()
        for tab in app.library.allTabs where tab.isRecoveryCodePage { app.actions.removeTab(tab, userInitiated: false, canUndo: false) }
        try await ctx.waitUntil("the page closed", timeout: 3) { !DewCommands.showsRecoveryCode(app) }
        // Its Needs you card while no page says the same.
        _ = try await ctx.visibleControl("needsYou.card.\(NeedsYou.keyAskID(live.keyRequests.ask))", in: w, "this Mac's own card")
        await shoot("encrypted-join-new-mac-card")
        app.openRecoveryCodePage()
        _ = try await ctx.visibleControl("recovery.join", in: w, "the page's Allow section")
        _ = try await ctx.visibleControl("recovery.entry", in: w, "and the code below it")
        try await ctx.waitUntil("the card gives way to the page", timeout: 5) {
          E2EViewFrames.frame("needsYou.card.\(NeedsYou.keyAskID(live.keyRequests.ask))", in: w) == nil
        }
        await shoot("encrypted-join-new-mac-waiting")

        // 8. Nobody answered; Ask again.
        try await E2EDew.mock(ctx, "POST", "/__mock/keyjoin/expire", body: ["email": email, "id": me])
        try await ctx.waitUntil("nobody answered", timeout: 30, poll: 0.3) {
          await live.syncNow()
          return live.keyRequests.ask == .unanswered
        }
        _ = try await ctx.visibleControl("recovery.askAgain", in: w, "Ask again")
        await shoot("encrypted-join-new-mac-unanswered")
        try await click("recovery.askAgain")
        var commit: String?
        try await ctx.waitUntil("asked again", timeout: 15, poll: 0.3) {
          let r = try await row(me)
          commit = r?["deleted"].bool == false ? r?["fields"]["commit"].string : nil
          return commit != nil
        }

        // 9. The other Mac (the test, with the key) answers: both show the same digits.
        let answerer = SyncJoin.Answerer()
        try await push("e2e-old-mac", set(me, ["answer": answerer.answer, "by": "e2e-old-mac", "byName": "MacBook Pro"]))
        var pub: String?, nonce: String?
        try await ctx.waitUntil("this Mac revealed its key", timeout: 30, poll: 0.3) {
          await live.syncNow()
          let r = try await row(me)
          pub = r?["fields"]["pub"].string
          nonce = r?["fields"]["nonce"].string
          return pub != nil && nonce != nil
        }
        let digits = try ctx.unwrap(answerer.digits(commit: try ctx.unwrap(commit, "commit"), pub: try ctx.unwrap(pub, "pub"),
                                                    nonce: try ctx.unwrap(nonce, "nonce"), account: account), "its reveal matches its commitment")
        ctx.expectEqual(live.keyRequests.ask, .waiting(digits: digits), "the page shows the other Mac's digits")
        _ = try await ctx.visibleControl("recovery.joinDigits", in: w, "the digits")
        await shoot("encrypted-join-new-mac-digits")

        // 10. Allow on the other Mac: the key comes, and the request goes.
        let toMe = try ctx.unwrap(answerer.seal(key, commit: commit!, pub: pub!, nonce: nonce!, account: account, device: me), "sealed")
        try await push("e2e-old-mac", set(me, ["sealed": toMe]))
        try await ctx.waitUntil("the key came", timeout: 30, poll: 0.3) {
          await live.syncNow()
          return live.hasHistoryKey && !live.needsHistoryKey
        }
        ctx.expectEqual(try live.keyStore?.load(account: account), key, "the account's key, kept")
        try await ctx.waitUntil("the request went", timeout: 15, poll: 0.3) {
          await live.syncNow()
          return try await row(me)?["deleted"].bool == true
        }
        try await ctx.waitUntil("the page's Allow section went", timeout: 5) { E2EViewFrames.frame("recovery.join", in: w) == nil }
      }

      s.test("the new Mac's short setup waits for the key in a step after the default browser's: Skip for now turns sync off and takes the request back, Allow moves it on",
             timeout: 240, requires: [.fixtures, .shellDriver, .captures]) { ctx in
        try DewSyncSuites.refusePrivateRun(ctx)
        try await E2EDew.resetMock(ctx)
        let (_, w) = try await ctx.shell()
        try await PixelScreen.moveToTwoX(w, ctx)
        let app = try ctx.unwrap(E2EDew.app, "app")
        let backend = try E2EDew.backend(ctx)
        let sync = try ctx.unwrap(backend.sync, "cloud sync")
        let live = try ctx.unwrap(app.liveSync, "live sync")
        let email = "encrypted-join-setup@example.com"
        try await E2EDew.signIn(ctx, email: email)
        let me = backend.config.deviceID
        let restore = DewAccountSuites.SetupRestore(app: app)
        let previousScheme = app.colorScheme
        LiveKeyRequests.forgetCounts(in: app.defaults)
        ctx.onCleanup {
          app.onboarding = nil
          await restore.restore()
          app.colorScheme = previousScheme
          LiveKeyRequests.forgetCounts(in: app.defaults)
          for tab in app.library.allTabs where tab.isRecoveryCodePage { app.actions.removeTab(tab, userInitiated: false, canUndo: false) }
          app.commandSystem?.env.modals.dismiss()
          backend.account.logOut()
          await DewAccountSuites.waitForWindowToSettle(w, ctx)
        }
        @MainActor func click(_ id: String, _ what: String) async throws {
          let f = try await ctx.visibleControl(id, in: w, what)
          await E2EInput.click(at: NSPoint(x: f.midX, y: f.midY), in: w)
        }
        @MainActor func shoot(_ name: String) async {
          await ctx.sleep(0.6)
          ctx.capture(w, name)
          app.colorScheme = .dark
          await ctx.sleep(0.8)
          ctx.capture(w, name + "-dark")
          app.colorScheme = previousScheme
          await ctx.sleep(0.5)
        }
        @MainActor func row(_ id: String) async throws -> JSONValue? {
          (try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["records"].array ?? [])
            .first { $0["collection"].string == SyncJoin.collection && $0["id"].string == id }
        }
        let now = { Date().timeIntervalSince1970 * 1000 }
        @MainActor func push(_ device: String, _ fields: [String: Any]) async throws {
          let change: [String: Any] = ["collection": SyncJoin.collection, "id": me, "set": fields.mapValues { [$0, now()] as [Any] }]
          let answer = try await E2EDew.mock(ctx, "POST", "/__mock/records", body: ["email": email, "deviceId": device, "changes": [change]])
          ctx.expect((answer["rejected"].array ?? []).isEmpty, "\(device)'s change was taken", "\(answer["rejected"])")
        }
        /// This Mac's own open request's commitment, once it made one.
        @MainActor func asked() async throws -> String? {
          let r = try await row(me)
          return r?["deleted"].bool == false ? r?["fields"]["commit"].string : nil
        }

        // The account encrypted from another Mac (here, then the key let go): this Mac signs in to it as a new one.
        try await E2EDew.mock(ctx, "POST", "/__mock/encrypted-sync", body: ["email": email, "on": true])
        sync.setAutoSync([.session], showNotification: false)
        try await ctx.waitUntil("the account's key made", timeout: 30, poll: 0.3) {
          await live.syncNow()
          return live.serverSeals && live.hasHistoryKey && live.canMakeRecoveryCode
        }
        let account = try ctx.unwrap(sync.currentAccountID, "the account")
        ctx.onCleanup { app.defaults.removeObject(forKey: AppServices.joinPageOpenedKey(account)) }
        let key = try ctx.unwrap(try live.keyStore?.load(account: account.uuidString), "the key")
        // Its recovery code, kept on the server, for the step's code path (6).
        let recovery = RecoveryCode.generate()
        ctx.expect(await live.keepRecoveryCode(recovery), "a recovery code made")
        try await ctx.waitUntil("the recovery code kept", timeout: 30, poll: 0.3) {
          await live.syncNow()
          return live.recoveryMade != nil
        }
        live.keyStore?.delete(account: account.uuidString)
        sync.setAutoSync([], showNotification: false)
        // The other Mac syncs cookies (its record says so): this new Mac's Cookies comes on at its first join.
        let planted = try await E2EDew.mock(ctx, "POST", "/__mock/records", body: ["email": email, "deviceId": "e2e-old-mac", "changes": [[
          "collection": LiveSyncRecords.macSync, "id": "e2e-old-mac", "create": true,
          "set": ["cookies": [true, now()], "seen": [(now() / 1000).rounded(), now()]],
        ] as [String: Any]]])
        ctx.expect((planted["rejected"].array ?? []).isEmpty, "the other Mac's record was taken", "\(planted["rejected"])")
        let userID = try ctx.unwrap(backend.account.profile?.userID, "the account's id")
        ctx.onCleanup {
          app.defaults.removeObject(forKey: SyncService.Keys.cookiesFromOtherMacs)
          app.defaults.removeObject(forKey: SyncService.Keys.cookiesChosen)
        }
        var carries = true
        var firstShort = true

        /// The short setup in the window's card, on the default browser's page, with sync on as the account's routing
        /// turns it on (`syncLibraryOnNewMac`).
        @MainActor func shortSetup() async throws -> OnboardingSystem {
          let setup = try DewAccountSuites.makeSetup(app, dock: DewAccountSuites.RecordingDock(), keychain: E2EScriptedKeychain(answers: []), ctx)
          setup.defaultBrowserForSnapshots = URL(fileURLWithPath: "/Applications/Safari.app")
          setup.allowsDockChange = false
          app.onboarding = setup
          // The route an account set up on another Mac with a synced library takes (`reconcileAccountOnboarding`).
          setup.follow(.short)
          // As the account's routing marks a new Mac (`syncLibraryOnNewMac`), the first time.
          if carries { sync.carryCookiesOnJoin(userID: userID) }
          carries = false
          _ = try await ctx.visibleControl("setup.page.defaultBrowser", in: w, "the short setup's first page", timeout: 5)
          try await DewAccountSuites.waitForSetupCard(w, app, ctx)
          sync.setAutoSync([.session], showNotification: false)
          try await ctx.waitUntil("waiting for the key: its step after the default browser's", timeout: 30, poll: 0.3) {
            await live.syncNow()
            return live.needsHistoryKey && setup.model.path == [.defaultBrowser, .joinSync, .welcome]
          }
          // The short setup's first page, its three steps' dots, once.
          if firstShort {
            firstShort = false
            await shoot("encrypted-join-setup-default")
          }
          try await click("setup.notNow", "Not now")
          _ = try await ctx.visibleControl("setup.page.joinSync", in: w, "the wait's step")
          return setup
        }

        // 1. The step: what to do on the other Mac, the digits' place; this Mac asked by itself.
        let first = try await shortSetup()
        ctx.expectEqual(first.model.step, 2, "the second of three")
        ctx.expectEqual(first.model.stepCount, 3, "three steps")
        try await ctx.waitUntil("this Mac asked by itself", timeout: 30, poll: 0.3) {
          await live.syncNow()
          return try await asked() != nil
        }
        _ = try await ctx.visibleControl("setup.joinSync.box", in: w, "the digits' place")
        ctx.expectEqual(first.model.page, .joinSync, "it stays while it waits")
        try await ctx.waitUntil("the other Mac syncs cookies: this one's Cookies came on once the account's rows were in", timeout: 10, poll: 0.3) {
          await live.syncNow()
          return sync.autoSync.contains(.cookies)
        }
        await shoot("encrypted-join-setup-step")

        // 2. The other Mac answers: the step shows the digits both show.
        let commit = try ctx.unwrap(try await asked(), "the request")
        let answerer = SyncJoin.Answerer()
        try await push("e2e-old-mac", ["answer": answerer.answer, "by": "e2e-old-mac", "byName": "MacBook Pro"])
        try await ctx.waitUntil("the step's digits", timeout: 30, poll: 0.3) {
          await live.syncNow()
          if case .waiting(_?) = live.keyRequests.ask { return true } else { return false }
        }
        await shoot("encrypted-join-setup-digits")

        // 3. Skip for now: on to the welcome; sync off here (Cookies too, its carry due again), and the request taken
        // back (the other Mac's card goes).
        try await click("setup.joinSync.skip", "Skip for now")
        _ = try await ctx.visibleControl("setup.page.welcome", in: w, "on to the welcome")
        ctx.expect(sync.autoSync.isEmpty && !live.isActive, "sync is off on this Mac, Workspaces & Pages and Cookies")
        ctx.expect(app.defaults.string(forKey: SyncService.Keys.cookiesFromOtherMacs) != nil, "Cookies follows the other Macs again later")
        ctx.expectEqual(first.model.path, [.defaultBrowser, .welcome], "the step left the path")
        try await ctx.waitUntil("the request went", timeout: 10, poll: 0.3) { try await row(me)?["deleted"].bool == true }
        await shoot("encrypted-join-setup-skipped")
        first.startsWalkthroughOnCompletion = true
        ctx.expect(!first.walksOnCompletion, "no tour after the short setup")
        first.startsWalkthroughOnCompletion = false
        try await click("setup.primary", "Let's go")
        try await ctx.waitUntil("set up", timeout: 5) { app.onboarding == nil }
        await ctx.sleep(1)
        ctx.expect(!DewCommands.showsRecoveryCode(app), "no page opened by itself after it")
        let modals = try ctx.unwrap(app.commandSystem?.env.modals, "modals")
        modals.present(.accountPreferences(.account))
        _ = try await ctx.visibleControl("preferences.button.sync.syncNow", in: w, "Sync now, as sync is off", scrollingIn: "preferences.account.list")
        ctx.expect(E2EViewFrames.frame("preferences.button.sync.openJoin", in: w) == nil, "nothing waits while sync is off")
        await shoot("encrypted-join-setup-settings-off")

        // 4. On again (Settings › Account's Workspaces & Pages): the join starts again and asks by itself, though it asked
        // this hour. Cookies follows the other Mac again.
        sync.setAutoSync([.session], showNotification: false, chosen: true)
        try await ctx.waitUntil("Cookies came on again once the account's rows were in", timeout: 30, poll: 0.3) {
          await live.syncNow()
          return sync.autoSync == [.session, .cookies]
        }
        var commit1: String?
        try await ctx.waitUntil("asked again", timeout: 30, poll: 0.3) {
          await live.syncNow()
          commit1 = try await asked()
          return commit1.map { $0 != commit } ?? false
        }
        ctx.expectEqual(live.keyRequests.ask, .waiting(digits: nil), "waiting for the other Mac")
        _ = try await ctx.visibleControl("preferences.button.sync.openJoin", in: w, "Open, in Sync now's place",
                                         scrollingIn: "preferences.account.list")
        await shoot("encrypted-join-setup-settings-on")
        modals.dismiss()
        sync.setAutoSync([], showNotification: false)

        // 5. Another short setup: the other Mac's Allow moves the step on by itself.
        let second = try await shortSetup()
        var commit2: String?
        try await ctx.waitUntil("asked", timeout: 30, poll: 0.3) {
          await live.syncNow()
          commit2 = try await asked()
          return commit2.map { $0 != commit1 } ?? false
        }
        let answerer2 = SyncJoin.Answerer()
        try await push("e2e-old-mac", ["answer": answerer2.answer, "by": "e2e-old-mac", "byName": "MacBook Pro"])
        var pub: String?, nonce: String?
        try await ctx.waitUntil("this Mac revealed its key", timeout: 30, poll: 0.3) {
          await live.syncNow()
          let r = try await row(me)
          pub = r?["fields"]["pub"].string
          nonce = r?["fields"]["nonce"].string
          return pub != nil && nonce != nil
        }
        let sealed = try ctx.unwrap(answerer2.seal(key, commit: try ctx.unwrap(commit2, "commit"), pub: pub!, nonce: nonce!,
                                                   account: account.uuidString, device: me), "sealed")
        try await push("e2e-old-mac", ["sealed": sealed])
        try await ctx.waitUntil("the key came", timeout: 30, poll: 0.3) {
          await live.syncNow()
          return live.hasHistoryKey && !live.needsHistoryKey
        }
        _ = try await ctx.visibleControl("setup.page.welcome", in: w, "let in: on to the welcome by itself")
        ctx.expectEqual(second.model.path, [.defaultBrowser, .welcome], "the step left the path")
        ctx.expect(sync.autoSync.contains(.session), "sync stays on")
        await shoot("encrypted-join-setup-let-in")
        try await click("setup.primary", "Let's go")
        try await ctx.waitUntil("set up", timeout: 5) { app.onboarding == nil }

        // 6. Another, with the recovery code: its field in the digits' place; a wrong code says so and the step stays;
        // the line's Use it instead goes back; the right code moves the step on, as Allow does.
        live.keyStore?.delete(account: account.uuidString)
        sync.setAutoSync([], showNotification: false)
        LiveKeyRequests.forgetCounts(in: app.defaults)
        let third = try await shortSetup()
        try await ctx.waitUntil("asked", timeout: 30, poll: 0.3) {
          await live.syncNow()
          return try await asked() != nil
        }
        try await click("setup.joinSync.useCode", "Use recovery code")
        _ = try await ctx.visibleControl("setup.joinSync.useMac", in: w, "Use it instead, in its place")
        ctx.expect(third.joinUsesCode, "the code's field shows")
        await shoot("encrypted-join-setup-code")
        let entry = try ctx.unwrap(third.joinCode, "the code's model")
        entry.entry = RecoveryCode.generate().display
        try await ctx.waitUntil("Use code takes a whole code", timeout: 3) { E2EViewFrames.frame("setup.joinSync.primary", in: w) != nil && entry.canUse }
        try await click("setup.joinSync.primary", "Use code")
        _ = try await ctx.visibleControl("setup.joinSync.codeError", in: w, "the wrong code's line")
        ctx.expectEqual(entry.entryError, RecoveryCodePageModel.wrongCode, "the page's words")
        ctx.expectEqual(third.model.page, .joinSync, "a wrong code: the step stays")
        ctx.expect(live.needsHistoryKey, "still waiting")
        await shoot("encrypted-join-setup-code-wrong")
        try await click("setup.joinSync.useMac", "Use it instead")
        _ = try await ctx.visibleControl("setup.joinSync.useCode", in: w, "back to the numbers")
        ctx.expect(!third.joinUsesCode, "the digits again")
        try await click("setup.joinSync.useCode", "Use recovery code")
        entry.entry = recovery.display
        try await ctx.waitUntil("Use code takes it", timeout: 3) { entry.canUse }
        try await click("setup.joinSync.primary", "Use code")
        _ = try await ctx.visibleControl("setup.page.welcome", in: w, "the right code: on to the welcome by itself")
        ctx.expectEqual(try live.keyStore?.load(account: account.uuidString), key, "the account's key, kept")
        ctx.expectEqual(third.model.path, [.defaultBrowser, .welcome], "the step left the path")
        try await ctx.waitUntil("its request went", timeout: 15, poll: 0.3) {
          await live.syncNow()
          return try await row(me)?["deleted"].bool == true
        }
        await shoot("encrypted-join-setup-code-let-in")
        try await click("setup.primary", "Let's go")
        try await ctx.waitUntil("set up", timeout: 5) { app.onboarding == nil }
      }

      // Setup's code field and the recovery page's entry, as a new Mac on an encrypted account meets them: each left out
      // of captures (Dew's own and another process's) with the window kept in, however setup's step is left.
      s.test("the new Mac's code field in setup is left out of other apps' captures, the window kept in, however the step is left",
             timeout: 300, requires: [.fixtures, .shellDriver, .captures]) { ctx in
        try DewSyncSuites.refusePrivateRun(ctx)
        guard WindowCaptureHiding.masksLayers else { try ctx.skip("before macOS 26.6 the whole window is left out (recovery-code has the test for that)") }
        try await E2EDew.resetMock(ctx)
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let backend = try E2EDew.backend(ctx)
        let sync = try ctx.unwrap(backend.sync, "cloud sync")
        let live = try ctx.unwrap(app.liveSync, "live sync")
        let email = "join-captures@example.com"
        try await E2EDew.signIn(ctx, email: email)
        let me = backend.config.deviceID
        let restore = DewAccountSuites.SetupRestore(app: app)
        LiveKeyRequests.forgetCounts(in: app.defaults)
        WindowCaptureHiding.inAutomatedRuns = true
        ctx.onCleanup {
          WindowCaptureHiding.inAutomatedRuns = false
          app.onboarding = nil
          await restore.restore()
          LiveKeyRequests.forgetCounts(in: app.defaults)
          for tab in app.library.allTabs where tab.isRecoveryCodePage { app.actions.removeTab(tab, userInitiated: false, canUndo: false) }
          app.commandSystem?.env.modals.dismiss()
          backend.account.logOut()
          await DewAccountSuites.waitForWindowToSettle(w, ctx)
        }
        /// Once the step has settled: the window still in captures, and setup's code field, when it shows, left out of a
        /// capture of the window (none of `typed` read there) while the step's title is in.
        @MainActor func expectKept(_ what: String, typed: [String] = []) async throws {
          await E2ESecretCaptures.expectWindowKept(ctx, w, what)
          guard E2EViewFrames.frame("setup.joinSync.box", in: w) != nil, app.onboarding?.joinUsesCode == true else { return }
          try await E2ESecretCaptures.expectLeftOut(ctx, w, "setup.joinSync.box", what + ": the code field", secret: typed,
                                                    kept: SyncJoinColumn.title)
        }
        @MainActor func click(_ id: String, _ what: String) async throws {
          let f = try await ctx.visibleControl(id, in: w, what)
          await E2EInput.click(at: NSPoint(x: f.midX, y: f.midY), in: w)
        }
        @MainActor func row(_ id: String) async throws -> JSONValue? {
          (try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["records"].array ?? [])
            .first { $0["collection"].string == SyncJoin.collection && $0["id"].string == id }
        }
        let now = { Date().timeIntervalSince1970 * 1000 }
        @MainActor func push(_ device: String, _ fields: [String: Any]) async throws {
          let change: [String: Any] = ["collection": SyncJoin.collection, "id": me, "set": fields.mapValues { [$0, now()] as [Any] }]
          _ = try await E2EDew.mock(ctx, "POST", "/__mock/records", body: ["email": email, "deviceId": device, "changes": [change]])
        }
        @MainActor func asked() async throws -> String? {
          let r = try await row(me)
          return r?["deleted"].bool == false ? r?["fields"]["commit"].string : nil
        }
        try await E2EDew.mock(ctx, "POST", "/__mock/encrypted-sync", body: ["email": email, "on": true])
        sync.setAutoSync([.session], showNotification: false)
        try await ctx.waitUntil("the account's key made", timeout: 30, poll: 0.3) {
          await live.syncNow()
          return live.serverSeals && live.hasHistoryKey && live.canMakeRecoveryCode
        }
        let account = try ctx.unwrap(sync.currentAccountID, "the account")
        ctx.onCleanup { app.defaults.removeObject(forKey: AppServices.joinPageOpenedKey(account)) }
        let key = try ctx.unwrap(try live.keyStore?.load(account: account.uuidString), "the key")
        let recovery = RecoveryCode.generate()
        ctx.expect(await live.keepRecoveryCode(recovery), "a recovery code made")
        try await ctx.waitUntil("the recovery code kept", timeout: 30, poll: 0.3) {
          await live.syncNow()
          return live.recoveryMade != nil
        }
        @MainActor func dropKey() {
          live.keyStore?.delete(account: account.uuidString)
          sync.setAutoSync([], showNotification: false)
          LiveKeyRequests.forgetCounts(in: app.defaults)
          app.defaults.set(true, forKey: AppServices.joinPageOpenedKey(account))
        }
        @MainActor func shortSetup() async throws -> OnboardingSystem {
          let setup = try DewAccountSuites.makeSetup(app, dock: DewAccountSuites.RecordingDock(), keychain: E2EScriptedKeychain(answers: []), ctx)
          setup.defaultBrowserForSnapshots = URL(fileURLWithPath: "/Applications/Safari.app")
          setup.allowsDockChange = false
          app.onboarding = setup
          setup.follow(.short)
          _ = try await ctx.visibleControl("setup.page.defaultBrowser", in: w, "the short setup's first page", timeout: 5)
          try await DewAccountSuites.waitForSetupCard(w, app, ctx)
          sync.setAutoSync([.session], showNotification: false)
          try await ctx.waitUntil("waiting for the key", timeout: 30, poll: 0.3) {
            await live.syncNow()
            return live.needsHistoryKey && setup.model.path == [.defaultBrowser, .joinSync, .welcome]
          }
          try await click("setup.notNow", "Not now")
          _ = try await ctx.visibleControl("setup.page.joinSync", in: w, "the wait's step")
          return setup
        }

        // A. Setup's code field, left four ways.
        dropKey()
        _ = try await shortSetup()
        try await expectKept("the key wait's step, with the numbers")
        try await click("setup.joinSync.useCode", "Use recovery code")
        let madeUp = RecoveryCode.generate()   // typed, never used
        let field = try ctx.unwrap(E2ESecretCaptures.masked("setup.joinSync.box", in: w).first, "the masked field")
        w.makeFirstResponder(field)
        await E2EInput.type(madeUp.display, in: w)
        try await expectKept("the code field, a code typed", typed: madeUp.groups)
        try await E2ESecretCaptures.expectReadableUnmasked(ctx, w, field, "the code field", secret: madeUp.groups)
        try await click("setup.joinSync.skip", "Skip for now")
        _ = try await ctx.visibleControl("setup.page.welcome", in: w, "on to the welcome")
        try await expectKept("skipped with the field shown: the welcome")
        try await click("setup.primary", "Let's go")
        try await ctx.waitUntil("set up", timeout: 5) { app.onboarding == nil }
        try await expectKept("set up after a skip")

        dropKey()
        let s2 = try await shortSetup()
        try await click("setup.joinSync.useCode", "Use recovery code")
        try await expectKept("the code field again")
        try await click("setup.joinSync.useMac", "Use your other Mac")
        try await expectKept("back to the numbers")
        try await click("setup.joinSync.useCode", "Use recovery code")
        let entry = try ctx.unwrap(s2.joinCode, "the code's model")
        entry.entry = recovery.display
        try await ctx.waitUntil("Use code takes it", timeout: 3) { entry.canUse }
        try await expectKept("the right code in the field", typed: recovery.groups)
        try await click("setup.joinSync.primary", "Use code")
        _ = try await ctx.visibleControl("setup.page.welcome", in: w, "the right code: welcome")
        try await expectKept("the right code used: the welcome")
        try await click("setup.primary", "Let's go")
        try await ctx.waitUntil("set up", timeout: 5) { app.onboarding == nil }
        try await expectKept("set up by the code")

        dropKey()
        _ = try await shortSetup()
        var commit: String?
        try await ctx.waitUntil("asked", timeout: 30, poll: 0.3) {
          await live.syncNow()
          commit = try await asked()
          return commit != nil
        }
        try await click("setup.joinSync.useCode", "Use recovery code")
        try await expectKept("the code field, the other Mac asked")
        let answerer = SyncJoin.Answerer()
        try await push("e2e-old-mac", ["answer": answerer.answer, "by": "e2e-old-mac", "byName": "MacBook Pro"])
        var pub: String?, nonce: String?
        try await ctx.waitUntil("this Mac revealed its key", timeout: 30, poll: 0.3) {
          await live.syncNow()
          let r = try await row(me)
          pub = r?["fields"]["pub"].string
          nonce = r?["fields"]["nonce"].string
          return pub != nil && nonce != nil
        }
        try await expectKept("the other Mac answered, the field still shown")
        let sealed = try ctx.unwrap(answerer.seal(key, commit: try ctx.unwrap(commit, "commit"), pub: pub!, nonce: nonce!,
                                                  account: account.uuidString, device: me), "sealed")
        try await push("e2e-old-mac", ["sealed": sealed])
        try await ctx.waitUntil("the key came", timeout: 30, poll: 0.3) {
          await live.syncNow()
          return live.hasHistoryKey && !live.needsHistoryKey
        }
        await ctx.sleep(1)
        try await expectKept("the key came by the other Mac's Allow with the field shown")
        if app.onboarding != nil, E2EViewFrames.frame("setup.primary", in: w) != nil {
          try await click("setup.primary", "Let's go")
          try await ctx.waitUntil("set up", timeout: 5) { app.onboarding == nil }
        }
        try await expectKept("set up by Allow")

        dropKey()
        _ = try await shortSetup()
        try await click("setup.joinSync.useCode", "Use recovery code")
        try await expectKept("the code field once more")
        app.onboarding = nil
        await ctx.sleep(1)
        try await expectKept("setup ended another way with the field shown")
      }
    }]
  }
}
