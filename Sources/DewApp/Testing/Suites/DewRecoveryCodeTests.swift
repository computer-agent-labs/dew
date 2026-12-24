#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// End-to-end encrypted history's recovery code against the mock server:
/// this Mac seals the account's history, the nudge, `dew://recovery-code` making and checking a code, the page kept out of
/// screenshots through `dew mcp`, and a Mac without the key typing the code. Light and dark captures. Never in a private
/// run.
final class DewRecoveryCodeSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("recovery-code") { s in
      s.summary = "Encrypted history: the recovery code nudge and page, a Mac without the key — mock server"
      s.test("the first Mac seals history; the nudge, making and checking a code; a Mac without the key types it",
             timeout: 120, requires: [.fixtures, .shellDriver]) { ctx in
        try DewSyncSuites.refusePrivateRun(ctx)
        try await E2EDew.resetMock(ctx)
        let (_, w) = try await ctx.shell()
        // A 2x run (`DEW_E2E_PIXEL_2X=1`): the window on the host's Retina screen for the captures.
        try await PixelScreen.moveToTwoX(w, ctx)
        let app = try ctx.unwrap(E2EDew.app, "app")
        let backend = try E2EDew.backend(ctx)
        let sync = try ctx.unwrap(backend.sync, "cloud sync")
        let live = try ctx.unwrap(app.liveSync, "live sync")
        let email = "recovery-code@example.com"
        try await E2EDew.signIn(ctx, email: email)
        let savedAutoSync = sync.autoSync
        // The hour's join requests and answers are counted across launches: each test starts from none.
        LiveKeyRequests.forgetCounts(in: app.defaults)
        ctx.onCleanup { LiveKeyRequests.forgetCounts(in: app.defaults) }
        let previousScheme = app.colorScheme
        ctx.onCleanup {
          live.sealsHistory = false
          sync.setAutoSync(savedAutoSync, showNotification: false)
          app.colorScheme = previousScheme
          RecoveryCodeNudge.forget(live: live, defaults: app.defaults)
          for tab in app.library.allTabs where tab.isRecoveryCodePage { app.actions.removeTab(tab, userInitiated: false, canUndo: false) }
        }
        @MainActor func click(_ id: String) async throws {
          let f = try await ctx.visibleControl(id, in: w, id)
          await E2EInput.click(at: NSPoint(x: f.midX, y: f.midY), in: w)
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
        _ = try await app.history.recordVisit(.init(url: try ctx.fixture("/nav/a.html"), title: "Read before", visitTime: Date().addingTimeInterval(-3_600)))
        // A page kept on Shelves: it goes up sealed too.
        let kept = app.library.saveToUnsorted(url: try ctx.fixture("/nav/b.html"), title: "Kept on Shelves")
        ctx.onCleanup { _ = app.library.removeShelfItems([kept.id]) }

        // 1. This Mac seals the account's history.
        live.sealsHistory = true
        sync.setAutoSync([.session], showNotification: false)
        try await ctx.waitUntil("the account's key made here", timeout: 30) { live.accountKeyID != nil && live.hasHistoryKey }
        func records(_ collection: String) async throws -> [JSONValue] {
          (try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["records"].array ?? []).filter { $0["collection"].string == collection }
        }
        try await ctx.waitUntil("the visit went up sealed", timeout: 30) {
          let visits = try await records("visit")
          return !visits.isEmpty && visits.allSatisfy { ($0["id"].string ?? "").hasPrefix("s/") && ($0["fields"]["url"].string ?? "").hasPrefix("e1.") }
        }
        try await ctx.waitUntil("the Shelves page went up sealed", timeout: 30) {
          guard let row = try await records("bookmark").first(where: { $0["id"].string == kept.id }) else { return false }
          return (row["fields"]["title"].string ?? "").hasPrefix("e1.") && (row["fields"]["url"].string ?? "").hasPrefix("e1.")
        }
        let account = try await records("synckey").first { $0["id"].string == "account" }
        ctx.expectEqual(account?["fields"]["keyId"].string, live.accountKeyID, "the server knows the key by its fingerprint")

        // 2. The nudge.
        _ = try await ctx.visibleControl("sidebar.recoveryNudge", in: w, "the nudge")
        await shoot("recovery-nudge")

        // 3. The page: ① make, ② check, ③ done.
        try await click("sidebar.recoveryNudge.make")
        _ = try await ctx.visibleControl("recovery.make", in: w, "the page's Make my code")
        ctx.expect(app.library.allTabs.contains { $0.isRecoveryCodePage && $0.title == DewPage.recoveryCode.title }, "a page of its own")
        await shoot("recovery-page")
        try await click("recovery.make")
        _ = try await ctx.visibleControl("recovery.code", in: w, "the code")
        let code = try ctx.unwrap(RecoveryCodeActions.shownForTests, "the code shown")
        await shoot("recovery-page-code")
        // Not in any screenshot of the window, through dew mcp or not, nor in dew ui state.
        let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
        let commands = DewCommands(appDelegate: delegate)
        ctx.expect(DewCommands.personsReading(in: app)?.contains("recovery code") == true, "no window screenshot through dew mcp")
        ctx.expect(DewCommands.showsRecoveryCode(app), "nor any other")
        do {
          try commands.refuseOverPersonsReading(w)
          ctx.expect(false, "a screenshot outside dew mcp is refused too")
        } catch {}
        try await click("recovery.check")
        await E2EInput.type(code.groups[2].lowercased(), in: w)
        let focus = commands.focus(in: w, app: app)
        ctx.expect(focus.value == nil && focus.secure == true, "dew ui state gives the check field no value", focus.value ?? "")
        // Copied for this Mac only, marked so clipboard managers don't keep it.
        try await click("recovery.copy")
        let types = NSPasteboard.general.types ?? []
        ctx.expect(NSPasteboard.general.string(forType: .string) == code.display, "copied")
        ctx.expect(NSPasteboard.general.pasteboardItems?.count == 1, "as one item, written after the this-Mac-only prepare")
        ctx.expect(types.contains(.init("org.nspasteboard.ConcealedType")) && types.contains(.init("org.nspasteboard.TransientType")),
                   "concealed and transient", types.map(\.rawValue).joined(separator: ", "))
        RecoveryClipboard.clearIfStill(NSPasteboard.general)
        ctx.expect(NSPasteboard.general.string(forType: .string) == nil, "and cleared")
        try await click("recovery.checkDone")
        try await ctx.waitUntil("kept", timeout: 15) { live.recoveryMade != nil }
        ctx.expect(RecoveryCodeActions.shownForTests == nil, "the shown code isn't kept once checked")
        _ = try await ctx.visibleControl("recovery.done", in: w, "③ Done")
        try await ctx.waitUntil("the wrap went up", timeout: 30) {
          try await records("synckey").contains { $0["id"].string == "recovery" && $0["fields"]["wrapped"].string != nil }
        }
        try await ctx.waitUntil("the nudge went", timeout: 3) { !app.showsRecoveryNudge && E2EViewFrames.frame("sidebar.recoveryNudge", in: w) == nil }
        await shoot("recovery-page-done")

        // Reset account's dialog on a Mac with the key: "Also make a new key" off, then on with what
        // it costs. Its Reset account is the person's: an agent's is refused, and nothing is reset.
        let modals = try ctx.unwrap(app.commandSystem?.env.modals, "modals")
        app.askResetAccount()
        _ = try await ctx.visibleControl("reset.newKey", in: w, "Also make a new key")
        await shoot("reset-dialog-with-key")
        try await click("reset.newKey")
        try await ctx.waitUntil("the switch on, with its cost", timeout: 5) {
          if case .sensitiveOperation(let op)? = modals.modal { return op.option?.isOn == true } else { return false }
        }
        await shoot("reset-dialog-new-key")
        modals.dismiss()
        let epoch = try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["epoch"].int
        await AgentInput.during {
          app.resetAccountOperation(newKey: false) { _ in }.buttons.first { $0.title == AlertCatalog.ResetCopy.confirm }?.action()
        }
        ctx.expect(AgentInput.refused?.contains("Only you") == true, "an agent's Reset account is refused", AgentInput.refused ?? "")
        AgentInput.refused = nil
        ctx.expectEqual(try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["epoch"].int, epoch, "nothing reset")

        // 4. A Mac without the key (this one, its key let go): the page takes the code.
        let accountID = try ctx.unwrap(sync.currentAccountID, "the account").uuidString
        live.keyStore?.delete(account: accountID)
        sync.setAutoSync([], showNotification: false)
        sync.setAutoSync([.session], showNotification: false)
        try await ctx.waitUntil("waiting for the key", timeout: 30) { live.needsHistoryKey }
        ctx.onCleanup { app.defaults.removeObject(forKey: AppServices.joinPageOpenedKey(UUID(uuidString: accountID)!)) }
        _ = try await ctx.visibleControl("recovery.entry", in: w, "Enter your recovery code")
        await shoot("recovery-page-entry")
        // On a Mac without the key: the page's Reset account, its switch on and locked, saying why.
        try await click("recovery.reset")
        _ = try await ctx.visibleControl("reset.newKey", in: w, "the locked switch")
        if case .sensitiveOperation(let op)? = modals.modal {
          ctx.expect(op.option?.isOn == true && op.option?.locked == true, "on and locked")
          ctx.expect(op.option?.lines.first == AlertCatalog.ResetCopy.noKeyHere, "and why")
        } else {
          ctx.expect(false, "Reset account's dialog")
        }
        await shoot("reset-dialog-without-key")
        modals.dismiss()
        let wrong = await live.useRecoveryCode(RecoveryCode.generate().display)
        ctx.expectEqual(wrong, .wrongCode, "another code doesn't open it")
        try await click("recovery.entry")
        await E2EInput.type(code.display, in: w)
        try await click("recovery.use")
        try await ctx.waitUntil("the key is here again", timeout: 30) { live.hasHistoryKey && !live.needsHistoryKey }
        _ = try await ctx.visibleControl("recovery.done", in: w, "back to Done")

        // 5. The page in a second window, the one in front: dew ui state gives its field no value there either.
        for tab in app.library.allTabs where tab.isRecoveryCodePage { app.actions.removeTab(tab, userInitiated: false, canUndo: false) }
        try await ctx.waitUntil("the page closed in the first window", timeout: 3) { !DewCommands.showsRecoveryCode(app) }
        let windows = try ctx.unwrap(app.services.windows, "windows")
        let space = app.actions.createWorkspace(title: "E2E Recovery Second", icon: "🔑", goTo: false)
        ctx.onCleanup { app.deleteWorkspace(space.id, undoable: false) }
        let second = windows.openWindow(showing: space, frame: NSRect(x: w.frame.minX + 80, y: w.frame.minY + 60, width: 900, height: 640))
        let secondWindow = try ctx.unwrap(second.window, "the second window")
        try await PixelScreen.moveToTwoX(secondWindow, ctx)
        ctx.onCleanup { if !second.isClosed { secondWindow.close() } }
        windows.activate(second)
        try await ctx.waitUntil("the second window in front", timeout: 5) { windows.active === second }
        second.actions.createTab(in: space, url: DewPage.recoveryCode.url, switchToTab: true, title: DewPage.recoveryCode.title)
        try await ctx.waitUntil("the page in the second window", timeout: 5) { DewCommands.showsRecoveryCode(second) }
        let makeNew = try await ctx.visibleControl("recovery.makeNew", in: secondWindow, "Make a new one, in the second window")
        await E2EInput.click(at: NSPoint(x: makeNew.midX, y: makeNew.midY), in: secondWindow)
        let check = try await ctx.visibleControl("recovery.check", in: secondWindow, "the check field, in the second window")
        await E2EInput.click(at: NSPoint(x: check.midX, y: check.midY), in: secondWindow)
        await E2EInput.type("abcd", in: secondWindow)
        ctx.expect(!DewCommands.showsRecoveryCode(app) && DewCommands.showsRecoveryCode(second), "the page is in the second window only")
        let secondFocus = commands.focus(in: secondWindow, app: app)
        ctx.expect(secondFocus.value == nil && secondFocus.secure, "dew ui state gives the field in the second window no value",
                   secondFocus.value ?? "")
        do {
          try commands.refuseOverPersonsReading(secondWindow)
          ctx.expect(false, "and no screenshot of the second window")
        } catch {}
        secondWindow.close()
      }

      // Reset account with a new key, start to end: the key is made here and named in the reset, so the server writes it
      // into the new epoch with it; this Mac's nudge then asks for the new key's code. Then another Mac's reset with a new
      // key: this Mac is asked in at once (the page, its card, Settings), not left waiting with nothing shown. Light only.
      s.test("Reset account with a new key: the key goes with the reset, the nudge for its code; another Mac's asks this one in",
             timeout: 150, requires: [.fixtures, .shellDriver]) { ctx in
        try DewSyncSuites.refusePrivateRun(ctx)
        try await E2EDew.resetMock(ctx)
        let (_, w) = try await ctx.shell()
        try await PixelScreen.moveToTwoX(w, ctx)
        let app = try ctx.unwrap(E2EDew.app, "app")
        let backend = try E2EDew.backend(ctx)
        let sync = try ctx.unwrap(backend.sync, "cloud sync")
        let live = try ctx.unwrap(app.liveSync, "live sync")
        let email = "reset-new-key@example.com"
        try await E2EDew.signIn(ctx, email: email)
        let savedAutoSync = sync.autoSync
        LiveKeyRequests.forgetCounts(in: app.defaults)
        RecoveryCodeNudge.forget(live: live, defaults: app.defaults)
        let modals = try ctx.unwrap(app.commandSystem?.env.modals, "modals")
        ctx.onCleanup {
          modals.dismiss()
          live.sealsHistory = false
          sync.setAutoSync(savedAutoSync, showNotification: false)
          LiveKeyRequests.forgetCounts(in: app.defaults)
          RecoveryCodeNudge.forget(live: live, defaults: app.defaults)
          for tab in app.library.allTabs where tab.isRecoveryCodePage { app.actions.removeTab(tab, userInitiated: false, canUndo: false) }
        }
        @MainActor func click(_ id: String) async throws {
          let f = try await ctx.visibleControl(id, in: w, id)
          await E2EInput.click(at: NSPoint(x: f.midX, y: f.midY), in: w)
        }
        @MainActor func shoot(_ name: String) async {
          await ctx.sleep(0.5)
          ctx.capture(w, "reset-new-key-" + name)
        }
        func accountKey() async throws -> JSONValue? {
          (try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["records"].array ?? [])
            .first { $0["collection"].string == "synckey" && $0["id"].string == "account" }
        }

        // An encrypted account, its recovery code made.
        live.sealsHistory = true
        sync.setAutoSync([.session], showNotification: false)
        try await ctx.waitUntil("the account's key, confirmed", timeout: 30) { live.hasHistoryKey && live.canMakeRecoveryCode }
        let oldKey = try ctx.unwrap(live.accountKeyID, "the key")
        let kept = await live.keepRecoveryCode(RecoveryCode.generate())
        ctx.expect(kept, "a recovery code for it")
        try await ctx.waitUntil("its code saved", timeout: 30) { live.recoveryMade != nil }
        let accountID = try ctx.unwrap(sync.currentAccountID, "the account")
        ctx.onCleanup { app.defaults.removeObject(forKey: AppServices.joinPageOpenedKey(accountID)) }
        // Two Not nows on the old key's card: they don't keep the new key's away.
        app.recoveryNudgeNotNow()
        app.recoveryNudgeNotNow()

        // 1. Settings › Account: Reset account.
        modals.present(.accountPreferences(.account))
        _ = try await ctx.visibleControl("account.reset", in: w, "Reset account", scrollingIn: "preferences.account.list")
        await shoot("1-settings")
        modals.dismiss()
        // 2. Its dialog, "Also make a new key" on.
        app.askResetAccount()
        try await click("reset.newKey")
        try await ctx.waitUntil("the switch on, with its cost", timeout: 5) {
          if case .sensitiveOperation(let op)? = modals.modal { return op.option?.isOn == true } else { return false }
        }
        await shoot("2-dialog")
        // 3. Reset account, as its button does (the dialog goes, then the reset).
        modals.dismiss()
        app.resetDewAccount(newKey: true)
        try await ctx.waitUntil("the new key went with the reset", timeout: 30) {
          guard let row = try await accountKey() else { return false }
          return row["fields"]["keyId"].string != oldKey && row["device"].string == "dew-reset"
        }
        await shoot("3-reset")
        try await ctx.waitUntil("this Mac seals with it", timeout: 30) {
          await live.syncNow()
          return live.accountKeyID != oldKey && live.hasHistoryKey && live.canMakeRecoveryCode
        }
        ctx.expect(live.recoveryMade == nil, "no code for the new key yet")
        // 4. The nudge for the new key's code (the old key's Not nows don't count for it), and Settings' row.
        _ = try await ctx.visibleControl("sidebar.recoveryNudge", in: w, "the nudge for the new key's code")
        await shoot("4-nudge")
        modals.present(.accountPreferences(.account))
        _ = try await ctx.visibleControl("preferences.sync.recoveryCode", in: w, "Recovery code: Not made yet",
                                         scrollingIn: "preferences.account.list")
        await shoot("5-settings-code-row")
        modals.dismiss()

        // 5. Another Mac's Reset account with a new key (named in its reset, as this one's was): this Mac is asked in.
        let token = try ctx.unwrap(backend.account.token, "the session")
        let theirs = SyncKey.random(account: accountID.uuidString)
        try await backend.api.clearSync(sealing: true, key: .new(keyID: theirs.id, made: Date().timeIntervalSince1970 * 1000), token: token)
        try await ctx.waitUntil("asked in", timeout: 30, poll: 0.3) {
          await live.syncNow()
          return live.needsHistoryKey && live.accountKeyID == theirs.id
        }
        try await ctx.waitUntil("the page opened by itself", timeout: 10) { DewCommands.showsRecoveryCode(app) }
        _ = try await ctx.visibleControl("recovery.joinLine", in: w, "the approve step leads")
        await shoot("6-other-mac-page")
        for tab in app.library.allTabs where tab.isRecoveryCodePage { app.actions.removeTab(tab, userInitiated: false, canUndo: false) }
        try await ctx.waitUntil("the page closed", timeout: 3) { !DewCommands.showsRecoveryCode(app) }
        // Its Needs you card (drawn with Dew in front).
        let card = "needsYou.card.\(NeedsYou.keyAskID(live.keyRequests.ask))"
        if (try? await ctx.visibleControl(card, in: w, "this Mac's own card")) != nil { await shoot("7-other-mac-card") }
        modals.present(.accountPreferences(.account))
        _ = try await ctx.visibleControl("preferences.button.sync.openJoin", in: w, "Waiting for your other Mac, with Open",
                                         scrollingIn: "preferences.account.list")
        await shoot("8-other-mac-settings")
        modals.dismiss()
      }

      // With the mask (macOS 26.6 on): the code, the check field and a Mac without the key's code field are left out of
      // captures, read back from Dew's own capture of the window and from another process's (`screencapture -l`, under
      // Dew's grant), while the rest of the window stays in, never left out whole, through the page's moves: panes, side
      // views, slides cut short, closed and opened again, workspaces, a mini-window, full screen, a second window, sign-out.
      s.test("the code and the fields it's typed in are left out of other apps' captures, the window kept in, through the page's moves",
             timeout: 420, requires: [.fixtures, .shellDriver, .captures]) { ctx in
        try DewSyncSuites.refusePrivateRun(ctx)
        guard WindowCaptureHiding.masksLayers else { try ctx.skip("before macOS 26.6 the whole window is left out (the test for that, below)") }
        try await E2EDew.resetMock(ctx)
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let backend = try E2EDew.backend(ctx)
        let sync = try ctx.unwrap(backend.sync, "cloud sync")
        let live = try ctx.unwrap(app.liveSync, "live sync")
        let email = "recovery-captures@example.com"
        try await E2EDew.signIn(ctx, email: email)
        let savedAutoSync = sync.autoSync
        LiveKeyRequests.forgetCounts(in: app.defaults)
        WindowCaptureHiding.inAutomatedRuns = true
        ctx.onCleanup {
          for tab in app.library.allTabs where tab.isRecoveryCodePage { app.actions.removeTab(tab, userInitiated: false, canUndo: false) }
          WindowCaptureHiding.inAutomatedRuns = false
          LiveKeyRequests.forgetCounts(in: app.defaults)
          live.sealsHistory = false
          sync.setAutoSync(savedAutoSync, showNotification: false)
          RecoveryCodeNudge.forget(live: live, defaults: app.defaults)
        }
        let panel = app.rightPanel
        let (wasType, wasShowing) = (panel.sideViewType, panel.showing)
        ctx.onCleanup { panel.showing = false; panel.sideViewType = wasType; if wasShowing { panel.showing = true } }
        @MainActor func click(_ id: String) async throws {
          let f = try await ctx.visibleControl(id, in: w, id)
          await E2EInput.click(at: NSPoint(x: f.midX, y: f.midY), in: w)
        }
        /// Clicks a sidebar row and waits for the main pane to show that page.
        @MainActor func show(_ id: String) async throws {
          try await ctx.clickRow(d, w, id)
          try await ctx.waitUntil("the main pane on the clicked page", timeout: 5) { app.library.currentWorkspace?.primaryTab?.id.uuidString == id }
        }
        /// Once a move has settled: the window still in captures, and in each of Dew's windows that shows the code field, the
        /// field left out of a capture of it (its bullets, not text) while the Use code button beside it is in.
        @MainActor func expectFieldOut(_ what: String) async throws {
          await E2ESecretCaptures.expectWindowKept(ctx, w, what)
          for win in NSApp.windows where win.isVisible && E2EViewFrames.tagged("recovery.entry", in: win) != nil {
            try await E2ESecretCaptures.expectLeftOut(ctx, win, "recovery.entry", what + " (\(type(of: win)))", secret: [],
                                                      kept: RecoveryCodePageModel.useCode)
          }
        }
        let t = try await ctx.workspace(d, "Recovery captures", tree: [("web", []), ("other", [])],
                                        urls: [try ctx.fixture("/engine/basic.html?web"), try ctx.fixture("/engine/basic.html?other")])
        live.sealsHistory = true
        sync.setAutoSync([.session], showNotification: false)
        try await ctx.waitUntil("the account's key made here", timeout: 30) { live.accountKeyID != nil && live.hasHistoryKey }

        // 1. A Mac with the key: the code shown, then its third group typed in the check field.
        app.openRecoveryCodePage()
        try await click("recovery.make")
        _ = try await ctx.visibleControl("recovery.code", in: w, "the code")
        let code = try ctx.unwrap(RecoveryCodeActions.shownForTests, "the code shown")
        await E2ESecretCaptures.expectWindowKept(ctx, w, "the code shown")
        let shown = try await E2ESecretCaptures.expectLeftOut(ctx, w, "recovery.code", "the code", secret: code.groups,
                                                               kept: RecoveryCodePageModel.typeGroup)
        try await E2ESecretCaptures.expectReadableUnmasked(ctx, w, shown, "the code", secret: code.groups)
        try await click("recovery.check")
        await E2EInput.type(code.groups[2].lowercased(), in: w)
        // The group in the field before its captures are read: without it, "not in a capture" would pass on nothing.
        @MainActor func checkTyped() -> Bool {
          E2ESecretCaptures.masked("recovery.check", in: w).contains {
            ($0 as? NSTextField).map { E2ESecretCaptures.contains([E2ESecretCaptures.normalized($0.stringValue)], code.groups[2]) } == true
          }
        }
        if !checkTyped() {
          ctx.log("the typed group isn't in the check field yet: clicked and typed again")
          try await click("recovery.check")
          await E2EInput.type(code.groups[2].lowercased(), in: w)
        }
        try await ctx.waitUntil("the group typed in the check field", timeout: 5) { checkTyped() }
        let check = try await E2ESecretCaptures.expectLeftOut(ctx, w, "recovery.check", "the check field", secret: [code.groups[2]],
                                                               kept: RecoveryCodePageModel.typeGroup)
        // Its control is ink, as the code field's below: a reading of one typed group misses too often to show it's there.
        try await E2ESecretCaptures.expectReadableUnmasked(ctx, w, check, "the check field", secret: [])
        // VoiceOver and Hover Text read the code and the field from the page's own views, as before the mask: the code in
        // the window's accessibility tree, in the code's well, between the page's heading and the check field.
        @MainActor func elements(_ e: Any, _ depth: Int = 0) -> [NSAccessibilityProtocol] {
          guard depth < 40, let e = e as? NSAccessibilityProtocol else { return [] }
          return [e] + (e.accessibilityChildren() ?? []).flatMap { elements($0, depth + 1) }
        }
        let tree = elements(w)
        // The page made its rows again when the group was typed: the code's label now on screen.
        let label = try ctx.unwrap(E2ESecretCaptures.masked("recovery.code", in: w).first, "the code's label")
        /// The page's own view an element stands for (a control's cell reads for it).
        @MainActor func owner(_ e: NSAccessibilityProtocol) -> NSView? {
          var at: Any? = e
          for _ in 0..<4 {
            if let view = at as? NSView { return view }
            if let view = (at as? NSCell)?.controlView { return view }
            at = (at as? NSAccessibilityProtocol)?.accessibilityParent()
          }
          return nil
        }
        let codeAt = tree.firstIndex { ($0.accessibilityValue() as? String)?.contains(code.display) == true || $0.accessibilityLabel()?.contains(code.display) == true }
        let checkAt = tree.firstIndex { owner($0).map { $0 === check || $0.isDescendant(of: check) } == true }
        ctx.expect(codeAt != nil, "VoiceOver: the code is in the window's accessibility tree")
        ctx.expect(codeAt.flatMap { owner(tree[$0]) }.map { $0 === label || $0.isDescendant(of: label) } == true,
                   "VoiceOver: read from the code's own label on the page", codeAt.map { "\(type(of: tree[$0]))" } ?? "none")
        ctx.expect(checkAt != nil && codeAt.map { $0 < checkAt! } == true, "VoiceOver: the code before the check field, as on screen")
        ctx.expectEqual(codeAt.flatMap { tree[$0].accessibilityLabel() }, "Recovery code: " + code.groups.joined(separator: ", "),
                        "VoiceOver: the code read group by group, as before")
        // Increase Contrast and Reduce Transparency, then the largest Text size (a change that makes the rows again: the new
        // ones are left out from their first frame).
        MaxGlass.showDisplayOptionsForTests(increaseContrast: true, reduceTransparency: true)
        ctx.onCleanup { MaxGlass.showMacDisplayOptionsForTests() }
        await ctx.sleep(0.8)
        try await E2ESecretCaptures.expectLeftOut(ctx, w, "recovery.code", "the code with Increase Contrast and Reduce Transparency",
                                                  secret: code.groups, kept: RecoveryCodePageModel.typeGroup)
        let drawnCode = try ctx.unwrap(E2ECapture.drawnWindowImage(w), "the window as AppKit draws it")
        ctx.expect(E2ESecretCaptures.contains(E2ESecretCaptures.text(in: drawnCode), code.groups[0]),
                   "the page still draws the code with Increase Contrast and Reduce Transparency (AppKit's own drawing)")
        MaxGlass.showMacDisplayOptionsForTests()
        let savedSize = app.textSize
        ctx.onCleanup { app.textSize = savedSize }
        app.textSize = .largest
        await ctx.sleep(0.8)
        try await E2ESecretCaptures.expectLeftOut(ctx, w, "recovery.code", "the code at the largest Text size", secret: code.groups,
                                                  kept: RecoveryCodePageModel.typeGroup)
        let drawnLarge = try ctx.unwrap(E2ECapture.drawnWindowImage(w), "the window as AppKit draws it")
        ctx.expect(E2ESecretCaptures.contains(E2ESecretCaptures.text(in: drawnLarge), code.groups[0]),
                   "the page still draws the code at the largest Text size (AppKit's own drawing)")
        _ = ctx.capture(w, "recovery-code-largest-captured")   // Dew's own capture: the well, no code
        if let outside = await E2ESecretCaptures.outsideCapture(w).image,
           let png = NSBitmapImageRep(cgImage: outside).representation(using: .png, properties: [:]) {
          _ = ctx.attach(png, name: "recovery-code-largest-captured-by-another-process.png")
        }
        app.textSize = savedSize
        for tab in app.library.allTabs where tab.isRecoveryCodePage { app.actions.removeTab(tab, userInitiated: false, canUndo: false) }

        // 2. A Mac without the key: the page's code field.
        let accountID = try ctx.unwrap(sync.currentAccountID, "the account").uuidString
        ctx.onCleanup { app.defaults.removeObject(forKey: AppServices.joinPageOpenedKey(UUID(uuidString: accountID)!)) }
        live.keyStore?.delete(account: accountID)
        sync.setAutoSync([], showNotification: false)
        sync.setAutoSync([.session], showNotification: false)
        try await ctx.waitUntil("waiting for the key", timeout: 30) { live.needsHistoryKey }
        if !app.library.allTabs.contains(where: \.isRecoveryCodePage) { app.openRecoveryCodePage() }
        /// The page's code field shown (scrolled to, on a short window it's below the page's fold).
        @MainActor func entryShown(_ what: String) async throws {
          try await ctx.waitUntil(what, timeout: 10) { !E2ESecretCaptures.masked("recovery.entry", in: w).isEmpty }
          for field in E2ESecretCaptures.masked("recovery.entry", in: w) { field.scrollToVisible(field.bounds) }
          await ctx.sleep(0.3)
        }
        try await entryShown("the code field")
        var page = try ctx.unwrap(app.library.allTabs.first(where: \.isRecoveryCodePage), "the page")
        let entryField = try ctx.unwrap(E2ESecretCaptures.masked("recovery.entry", in: w).first, "the masked code field")
        entryField.scrollToVisible(entryField.bounds)
        w.makeFirstResponder(entryField)
        await E2EInput.type(RecoveryCode.generate().display, in: w)   // a made-up code, never sent
        let entry = try await E2ESecretCaptures.expectLeftOut(ctx, w, "recovery.entry", "the code field", secret: [],
                                                               kept: RecoveryCodePageModel.useCode)
        try await E2ESecretCaptures.expectReadableUnmasked(ctx, w, entry, "the code field", secret: [])
        try await show(t["web"])
        try await expectFieldOut("a web page in its place")
        try await show(page.id.uuidString)
        try await expectFieldOut("the page again")

        // The page in the side pane, then a side view in its place: the card hides with the page still in it.
        app.actions.toggleTabInSideView(page)
        try await expectFieldOut("the page in the side pane")
        withAppAnimation(.fastSnap) { panel.sideViewType = .cheatSheet; panel.showing = true }
        try await expectFieldOut("a side view in the side page's place")
        withAppAnimation(.fastSnap) { panel.sideViewType = .sideWebView; panel.showing = true }
        try await expectFieldOut("the side page back")
        // The side pane's slide out interrupted with the page in it: reopened mid-slide and closed again, a workspace switch,
        // the window resized, the sidebar toggled.
        let firstWS = try ctx.unwrap(app.library.currentWorkspace?.id, "this workspace")
        _ = try await ctx.workspace(d, "Recovery captures other", tree: [("x", [])], urls: [try ctx.fixture("/engine/basic.html?x")])
        app.goToWorkspace(firstWS)
        await ctx.sleep(1)
        for n in ["reopened and closed mid-slide", "a workspace switch mid-slide", "the window resized mid-slide", "the sidebar toggled mid-slide"] {
          if app.library.currentWorkspace?.secondaryTab?.id != page.id {
            if app.library.currentWorkspace?.primaryTab?.id == page.id, let other = app.library.currentWorkspace?.tabs.first(where: { $0.id != page.id }) {
              app.actions.goToTab(other)
              await ctx.sleep(0.8)
            }
            app.actions.toggleTabInSideView(page)
            await ctx.sleep(1.2)
          }
          if !panel.isShowingOrOpening { app.toggleSplitScreen(); await ctx.sleep(1.2) }
          app.toggleSplitScreen()
          try? await Task.sleep(nanoseconds: 40_000_000)
          switch n {
          case "reopened and closed mid-slide":
            app.toggleSplitScreen()
            try? await Task.sleep(nanoseconds: 40_000_000)
            app.toggleSplitScreen()
          case "a workspace switch mid-slide":
            if let other = app.library.workspaces.first(where: { $0.id != firstWS })?.id { app.goToWorkspace(other) }
            try? await Task.sleep(nanoseconds: 300_000_000)
            app.goToWorkspace(firstWS)
          case "the window resized mid-slide":
            var f = w.frame
            f.size.width -= 120
            w.setFrame(f, display: true)
            f.size.width += 120
            w.setFrame(f, display: true)
          default:
            app.layout.toggleLeftPanel(focusMode: app.focus.focusMode)
            try? await Task.sleep(nanoseconds: 40_000_000)
            app.layout.toggleLeftPanel(focusMode: app.focus.focusMode)
          }
          try await expectFieldOut("the side pane closed with the page in it, \(n)")
        }
        if app.library.currentWorkspace?.secondaryTab?.id == page.id { app.actions.toggleTabInSideView(page); await ctx.sleep(1.2) }
        if app.library.currentWorkspace?.primaryTab?.id != page.id { try await show(page.id.uuidString) }
        try await expectFieldOut("the page back in the main pane")

        // Two such pages (the page menu's Duplicate), one in each pane.
        let copy = try ctx.unwrap(app.actions.duplicateTab(page, belowTab: page), "the copy")
        await ctx.sleep(1)   // the rows' move for the new one ends
        app.actions.toggleTabInSideView(page)
        try await show(copy.id.uuidString)
        try await expectFieldOut("both pages on screen")
        app.actions.toggleTabInSideView(page)
        app.actions.removeTab(copy, userInitiated: false, canUndo: false)
        if app.library.currentWorkspace?.primaryTab?.id != page.id { try await show(page.id.uuidString) }

        // Closed and opened again, another workspace, a mini-window, full screen, a second window, signed out.
        app.actions.removeTab(page, userInitiated: true, canUndo: true)
        try await expectFieldOut("the page closed")
        app.openRecoveryCodePage()
        try await entryShown("the code field again")
        page = try ctx.unwrap(app.library.allTabs.first(where: \.isRecoveryCodePage), "the page again")
        try await expectFieldOut("the page opened again")
        if let other = app.library.workspaces.first(where: { $0.id != firstWS })?.id { app.goToWorkspace(other) }
        try await expectFieldOut("another workspace")
        app.goToWorkspace(firstWS)
        if app.library.currentWorkspace?.primaryTab?.id != page.id { try await show(page.id.uuidString) }
        app.effects.openInMiniWindow(page)
        try await expectFieldOut("the page in a mini-window")
        app.effects.miniWindows.close(tabID: page.id)
        try await expectFieldOut("the mini-window closed")
        if app.library.currentWorkspace?.primaryTab?.id != page.id { try await show(page.id.uuidString) }
        w.toggleFullScreen(nil)
        await ctx.sleep(2)
        try await expectFieldOut("full screen")
        w.toggleFullScreen(nil)
        await ctx.sleep(2)
        try await expectFieldOut("out of full screen")
        let second = app.services.windows?.openNewWindow(presentsSearch: false)
        try await expectFieldOut("a second window opened over it")
        second?.window?.close()
        try await expectFieldOut("the second window closed")
        try E2EDew.signOut(ctx)
        await E2ESecretCaptures.expectWindowKept(ctx, w, "signed out with the page on screen")
      }

      s.test("the code stays out of a screen recording on every frame: resizes, sidebar and side-pane slides, scroll, Text size, light and dark, 1x and 2x screens",
             timeout: 600, requires: [.fixtures, .shellDriver, .captures, .foreground]) { ctx in
        try DewSyncSuites.refusePrivateRun(ctx)
        guard WindowCaptureHiding.masksLayers else { try ctx.skip("before macOS 26.6 the whole window is left out (the test for that, below)") }
        try await E2EDew.resetMock(ctx)
        let (_, w) = try await ctx.shell()
        try await ctx.env.ensureForeground(w)
        let app = try ctx.unwrap(E2EDew.app, "app")
        let backend = try E2EDew.backend(ctx)
        let sync = try ctx.unwrap(backend.sync, "cloud sync")
        let live = try ctx.unwrap(app.liveSync, "live sync")
        try await E2EDew.signIn(ctx, email: "recovery-motion@example.com")
        let savedAutoSync = sync.autoSync
        let savedFrame = w.frame
        let savedSize = app.textSize
        let previousScheme = app.colorScheme
        LiveKeyRequests.forgetCounts(in: app.defaults)
        WindowCaptureHiding.inAutomatedRuns = true
        ctx.onCleanup {
          for tab in app.library.allTabs where tab.isRecoveryCodePage { app.actions.removeTab(tab, userInitiated: false, canUndo: false) }
          WindowCaptureHiding.inAutomatedRuns = false
          LiveKeyRequests.forgetCounts(in: app.defaults)
          live.sealsHistory = false
          sync.setAutoSync(savedAutoSync, showNotification: false)
          RecoveryCodeNudge.forget(live: live, defaults: app.defaults)
          app.textSize = savedSize
          app.colorScheme = previousScheme
          w.setFrame(savedFrame, display: true)
        }
        @MainActor func click(_ id: String) async throws {
          let f = try await ctx.visibleControl(id, in: w, id)
          await E2EInput.click(at: NSPoint(x: f.midX, y: f.midY), in: w)
        }
        live.sealsHistory = true
        sync.setAutoSync([.session], showNotification: false)
        try await ctx.waitUntil("the account's key made here", timeout: 30) { live.accountKeyID != nil && live.hasHistoryKey }
        app.openRecoveryCodePage()
        try await click("recovery.make")
        _ = try await ctx.visibleControl("recovery.code", in: w, "the code")
        let code = try ctx.unwrap(RecoveryCodeActions.shownForTests, "the code shown")
        try await click("recovery.check")
        await E2EInput.type(code.groups[2].lowercased(), in: w)
        let page = try ctx.unwrap(app.library.allTabs.first(where: \.isRecoveryCodePage), "the page")
        let kept = RecoveryCodePageModel.title   // the page's heading: large enough to read in every frame at 1x
        let screen = try ctx.unwrap(w.screen, "the window's screen")
        // Room on the screen for the moves, filmed whole.
        w.setFrame(NSRect(x: screen.visibleFrame.minX + 40, y: screen.visibleFrame.maxY - 760, width: 1100, height: 720), display: true)
        await ctx.sleep(1)
        let region = w.frame.insetBy(dx: -140, dy: -140).intersection(screen.frame)

        /// A film of `region` through `body`, then every frame read: none shows the code, most show the text beside it.
        @MainActor func filmed(_ name: String, alone: Bool = false, _ body: @MainActor (E2EWindowFilm) async throws -> Void) async throws {
          let directory = ctx.artifactDirectory.appendingPathComponent("recovery-film-\(name)")
          try await ctx.env.ensureForeground(w)
          let film = try ctx.unwrap(E2EWindowFilm(window: w, directory: directory, fps: 60, seconds: 60, alone: alone,
                                                  region: alone ? nil : region), "a film of \(name)")
          await ctx.sleep(0.8)   // the recording's own start is over
          // Beside the film (Dew's own recording), another process's captures of the window through the same moves.
          let outsideDirectory = ctx.artifactDirectory.appendingPathComponent("recovery-film-\(name)-outside")
          let number = w.windowNumber
          let shots = Task.detached { await E2ESecretCaptures.outsideShots(number, into: outsideDirectory) }
          do { try await body(film) } catch { shots.cancel(); throw error }
          shots.cancel()
          await shots.value
          await ctx.sleep(0.5)
          let count = try await film.finish()
          let secret = code.groups
          let read = await Task.detached { E2ESecretCaptures.readFilm(directory, secret: secret, kept: kept) }.value
          ctx.log("FILM \(name): \(count) frames, \(read.keptIn) show '\(kept)', code in \(read.leaks.count)")
          ctx.expect(count > 20 && read.frames == count, "\(name): filmed frame by frame", "\(count) frames, \(read.frames) on disk")
          ctx.expect(read.leaks.isEmpty, "\(name): the code in no frame", read.leaks.prefix(10).joined(separator: ", "))
          ctx.expect(read.keptIn * 2 > count, "\(name): the text beside it in most frames (the reading sees the page)",
                     "\(read.keptIn) of \(count)")
          let outside = await Task.detached {
            E2ESecretCaptures.readFilm(outsideDirectory, secret: secret, kept: kept, prefix: "outside-", suffix: ".png")
          }.value
          ctx.log("FILM \(name): another process's captures: \(outside.frames), \(outside.keptIn) show '\(kept)', code in \(outside.leaks.count)")
          ctx.expect(outside.frames >= 3, "\(name): another process's captures through the moves", "\(outside.frames)")
          ctx.expect(outside.leaks.isEmpty, "\(name): the code in none of another process's captures", outside.leaks.prefix(10).joined(separator: ", "))
        }

        // The control: the same film and reading, with the code's mask taken off for a moment, finds it.
        do {
          let shown = try ctx.unwrap(E2ESecretCaptures.masked("recovery.code", in: w).first, "the masked code")
          let directory = ctx.artifactDirectory.appendingPathComponent("recovery-film-control")
          let film = try ctx.unwrap(E2EWindowFilm(window: w, directory: directory, fps: 60, seconds: 10, region: region), "the control film")
          await ctx.sleep(0.8)
          WindowCaptureHiding.hide(shown, false)
          await ctx.sleep(0.3)
          let unmasked = await E2ESecretCaptures.outsideCapture(w).image.map { E2ESecretCaptures.text(in: $0) } ?? []
          await ctx.sleep(0.3)
          WindowCaptureHiding.hide(shown)
          ctx.expect(code.groups.contains { E2ESecretCaptures.contains(unmasked, $0) },
                     "the control: with the mask off, another process's capture reads the code", "\(unmasked.prefix(12))")
          await ctx.sleep(0.4)
          let count = try await film.finish()
          let secret = code.groups
          let read = await Task.detached { E2ESecretCaptures.readFilm(directory, secret: secret, kept: kept) }.value
          ctx.log("FILM control: \(count) frames, code in \(read.leaks.count) with the mask off for 0.6 s")
          // A recording takes a frame only when the screen changes, so a still page gives few: one read is enough to show
          // the reading would catch a leak.
          ctx.expect(read.leaks.count >= 1, "the control film: with the mask off, the reading finds the code", "\(read.leaks.count) frames")
        }

        try await filmed("resize") { film in
          film.mark("animated resize")
          var f = w.frame
          f.size.width -= 220
          f.size.height -= 160
          f.origin.y += 160
          w.setFrame(f, display: true, animate: true)
          w.setFrame(NSRect(x: f.minX, y: f.minY - 160, width: f.width + 220, height: f.height + 160), display: true, animate: true)
          film.mark("live resize: the corner dragged")
          _ = await LagInput.dragCorner(of: w, through: [CGVector(dx: -200, dy: 0), CGVector(dx: -200, dy: -120), CGVector(dx: 0, dy: 0)],
                                        stepsPerLeg: 40)
          film.mark("moved, frame by frame")
          let start = w.frame.origin
          for i in 0..<60 { w.setFrameOrigin(NSPoint(x: start.x + CGFloat(i), y: start.y - CGFloat(i) / 2)); await E2EInput.settle(1.0 / 60) }
          for i in (0..<60).reversed() { w.setFrameOrigin(NSPoint(x: start.x + CGFloat(i), y: start.y - CGFloat(i) / 2)); await E2EInput.settle(1.0 / 60) }
        }
        try await filmed("slides") { film in
          for _ in 0..<2 {
            film.mark("sidebar")
            app.layout.toggleLeftPanel(focusMode: app.focus.focusMode)
            await ctx.sleep(0.7)
            app.layout.toggleLeftPanel(focusMode: app.focus.focusMode)
            await ctx.sleep(0.7)
            film.mark("side pane")
            app.toggleSplitScreen()
            await ctx.sleep(0.7)
            app.toggleSplitScreen()
            await ctx.sleep(0.7)
          }
          film.mark("the page to the side pane and back")
          app.actions.toggleTabInSideView(page)
          await ctx.sleep(1)
          app.actions.toggleTabInSideView(page)
          await ctx.sleep(1)
        }
        try await filmed("scroll-type-scheme") { film in
          film.mark("shorter, scrolled")
          var f = w.frame
          f.size.height = 420
          f.origin.y += 300
          w.setFrame(f, display: true)
          await ctx.sleep(0.5)
          if let scroll = E2EViewFrames.tagged("recovery.page", in: w)?.frame {
            let at = NSPoint(x: scroll.midX, y: scroll.midY)
            await E2EInput.smoothScroll(dy: -160, at: at, in: w, duration: 0.8)
            await E2EInput.smoothScroll(dy: 160, at: at, in: w, duration: 0.8)
          }
          w.setFrame(NSRect(x: f.minX, y: f.minY - 300, width: f.width, height: 720), display: true)
          film.mark("Text size")
          app.textSize = .larger
          await ctx.sleep(0.8)
          app.textSize = savedSize
          await ctx.sleep(0.8)
          film.mark("dark, then light")
          app.colorScheme = .dark
          await ctx.sleep(0.8)
          app.colorScheme = .light
          await ctx.sleep(0.8)
          app.colorScheme = previousScheme
        }
        // Between screens of different scales: the window filmed by itself (window captures follow it).
        let made = screen.backingScaleFactor == 2 ? nil
          : E2EVirtualDisplay.firstFree(2...9, width: 1600, height: 1000, name: "Dew motion 2x", hiDPI: true)
        ctx.onCleanup { made?.remove() }
        try? await ctx.waitUntil("the other screen", timeout: 5) { made == nil || made?.screen != nil }
        if let other = made?.screen ?? NSScreen.screens.first(where: { $0 != screen && $0.backingScaleFactor != screen.backingScaleFactor }) {
          try await filmed("screens", alone: true) { film in
            for (to, back) in [(other, screen), (other, screen)] {
              film.mark("to \(to.localizedName) at \(to.backingScaleFactor)x")
              w.setFrameOrigin(NSPoint(x: to.visibleFrame.minX + 20, y: to.visibleFrame.maxY - w.frame.height - 20))
              await ctx.sleep(1)
              film.mark("back to \(back.localizedName) at \(back.backingScaleFactor)x")
              w.setFrameOrigin(NSPoint(x: back.visibleFrame.minX + 40, y: back.visibleFrame.maxY - w.frame.height - 40))
              await ctx.sleep(1)
            }
          }
        } else {
          ctx.log("FILM screens: no screen at another scale (CGVirtualDisplay made none); the move between screens not filmed")
        }
      }
      // Without the mask (before macOS 26.6; set off here so every Mac runs it) the whole window is out of other apps'
      // captures while a code or its field is on screen in it: the code shown, then a Mac without the key, whose page opens
      // by itself on its code field: in the side pane too, back in captures while a side view hides its card with the page
      // still in it, out again with the page sent back to the main pane and back once a web page takes its place, and with
      // two such pages, once neither shows.
      s.test("without the capture mask the whole window is out of other apps' captures only while a code or its field shows, side page included",
             timeout: 240, requires: [.fixtures, .shellDriver, .captures]) { ctx in
        try DewSyncSuites.refusePrivateRun(ctx)
        try await E2EDew.resetMock(ctx)
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let backend = try E2EDew.backend(ctx)
        let sync = try ctx.unwrap(backend.sync, "cloud sync")
        let live = try ctx.unwrap(app.liveSync, "live sync")
        try await E2EDew.signIn(ctx, email: "recovery-check@example.com")
        let savedAutoSync = sync.autoSync
        let savedMasks = WindowCaptureHiding.masksLayers
        WindowCaptureHiding.masksLayers = false
        LiveKeyRequests.forgetCounts(in: app.defaults)
        WindowCaptureHiding.inAutomatedRuns = true
        ctx.onCleanup {
          for tab in app.library.allTabs where tab.isRecoveryCodePage { app.actions.removeTab(tab, userInitiated: false, canUndo: false) }
          WindowCaptureHiding.inAutomatedRuns = false
          WindowCaptureHiding.masksLayers = savedMasks
          LiveKeyRequests.forgetCounts(in: app.defaults)
          live.sealsHistory = false
          sync.setAutoSync(savedAutoSync, showNotification: false)
          RecoveryCodeNudge.forget(live: live, defaults: app.defaults)
        }
        let panel = app.rightPanel
        let (wasType, wasShowing) = (panel.sideViewType, panel.showing)
        ctx.onCleanup { panel.showing = false; panel.sideViewType = wasType; if wasShowing { panel.showing = true } }
        /// The window's sharing once the move has settled, and still so a second later: a value passed on the way to
        /// another doesn't count.
        @MainActor func expectHidden(_ hidden: Bool, _ what: String) async {
          await ctx.sleep(1.2)
          var seen: [Int] = []
          for _ in 0..<10 { seen.append(Int(w.sharingType.rawValue)); await ctx.sleep(0.1) }
          ctx.expect(seen.allSatisfy { ($0 == Int(NSWindow.SharingType.none.rawValue)) == hidden }, what, "sharing \(seen)")
        }
        /// Clicks a sidebar row and waits for the main pane to show that page.
        @MainActor func show(_ id: String) async throws {
          try await ctx.clickRow(d, w, id)
          try await ctx.waitUntil("the main pane on the clicked page", timeout: 5) { app.library.currentWorkspace?.primaryTab?.id.uuidString == id }
        }
        let t = try await ctx.workspace(d, "Recovery captures", tree: [("web", []), ("other", [])],
                                        urls: [try ctx.fixture("/engine/basic.html?web"), try ctx.fixture("/engine/basic.html?other")])
        live.sealsHistory = true
        sync.setAutoSync([.session], showNotification: false)
        try await ctx.waitUntil("the account's key made here", timeout: 30) { live.accountKeyID != nil && live.hasHistoryKey }

        // The code shown: no layer masked, the window out, and another process's capture of it gets nothing of it.
        app.openRecoveryCodePage()
        let make = try await ctx.visibleControl("recovery.make", in: w, "Make my code")
        await E2EInput.click(at: NSPoint(x: make.midX, y: make.midY), in: w)
        _ = try await ctx.visibleControl("recovery.code", in: w, "the code")
        let code = try ctx.unwrap(RecoveryCodeActions.shownForTests, "the code shown")
        ctx.expect(E2ESecretCaptures.masked(in: try ctx.unwrap(w.contentView, "the window's content")).isEmpty,
                   "no layer masked without the mask")
        await expectHidden(true, "out of captures while the code shows")
        let words = await E2ESecretCaptures.outsideCapture(w).image.map { E2ESecretCaptures.text(in: $0) } ?? []
        ctx.expect(!code.groups.contains { E2ESecretCaptures.contains(words, $0) } && !E2ESecretCaptures.contains(words, RecoveryCodePageModel.typeGroup),
                   "another process's capture of the window gets nothing of it", words.joined(separator: " "))
        for tab in app.library.allTabs where tab.isRecoveryCodePage { app.actions.removeTab(tab, userInitiated: false, canUndo: false) }
        await expectHidden(false, "back once the page is gone")

        // A Mac without the key: the page's code field.
        let accountID = try ctx.unwrap(sync.currentAccountID, "the account").uuidString
        ctx.onCleanup { app.defaults.removeObject(forKey: AppServices.joinPageOpenedKey(UUID(uuidString: accountID)!)) }
        live.keyStore?.delete(account: accountID)
        sync.setAutoSync([], showNotification: false)
        sync.setAutoSync([.session], showNotification: false)
        try await ctx.waitUntil("waiting for the key", timeout: 30) { live.needsHistoryKey }
        if !app.library.allTabs.contains(where: \.isRecoveryCodePage) { app.openRecoveryCodePage() }
        _ = try await ctx.visibleControl("recovery.entry", in: w, "the code field")
        let page = try ctx.unwrap(app.library.allTabs.first(where: \.isRecoveryCodePage), "the page")
        await expectHidden(true, "out of captures while the field shows")
        try await show(t["web"])
        await expectHidden(false, "back once a web page is in its place")

        // The page in the side pane, then a side view in its place: the card hides with the page still in it.
        app.actions.toggleTabInSideView(page)
        await expectHidden(true, "out with the field in the side pane")
        withAppAnimation(.fastSnap) { panel.sideViewType = .cheatSheet; panel.showing = true }
        await expectHidden(false, "back with a side view in the side page's place")
        withAppAnimation(.fastSnap) { panel.sideViewType = .sideWebView; panel.showing = true }
        await expectHidden(true, "out again with the side page back")
        app.actions.toggleTabInSideView(page)
        await expectHidden(true, "out with the page sent back to the main pane")

        // Two such pages (the page menu's Duplicate): the first in the side pane, the copy shown in the main pane, then
        // the main pane on a web page, the first page sent back to it, and the main pane on another page.
        let copy = try ctx.unwrap(app.actions.duplicateTab(page, belowTab: page), "the copy")
        var copyRow: NSRect?
        for _ in 0..<50 where copyRow == nil {
          copyRow = await ctx.rowFrame(d, copy.id.uuidString)
          if copyRow == nil { await ctx.sleep(0.1) }
        }
        _ = try ctx.unwrap(copyRow, "the copy's row")
        await ctx.sleep(1)   // the rows' move for the new one ends
        try await show(t["web"])
        await expectHidden(false, "back with the web page in the main pane")
        app.actions.toggleTabInSideView(page)
        await expectHidden(true, "out with the first page in the side pane")
        try await show(copy.id.uuidString)
        await expectHidden(true, "out with both pages on screen")
        try await show(t["web"])
        await expectHidden(true, "still out: the first page is still in the side pane")
        app.actions.toggleTabInSideView(page)
        await expectHidden(true, "still out: the first page is back in the main pane, its field on screen")
        try await show(t["other"])
        await expectHidden(false, "back once neither page is on screen")
      }
    }, E2ESuite("recovery-code-pacing", explicitOnly: true) { s in
      s.summary = "Encrypted history: the recovery code's capture mask, frame pacing with it on and off (a measurement)"
      s.test("pacing: slides with the code shown, masked and unmasked in turn (A B B A, three times): the app's frames and a screen recording's",
             timeout: 600, requires: [.fixtures, .shellDriver, .captures, .foreground]) { ctx in
        try DewSyncSuites.refusePrivateRun(ctx)
        try await E2EDew.resetMock(ctx)
        let (_, w) = try await ctx.shell()
        try await ctx.env.ensureForeground(w)
        let app = try ctx.unwrap(E2EDew.app, "app")
        let backend = try E2EDew.backend(ctx)
        let sync = try ctx.unwrap(backend.sync, "cloud sync")
        let live = try ctx.unwrap(app.liveSync, "live sync")
        try await E2EDew.signIn(ctx, email: "recovery-pacing@example.com")
        let savedAutoSync = sync.autoSync
        LiveKeyRequests.forgetCounts(in: app.defaults)
        WindowCaptureHiding.inAutomatedRuns = true
        ctx.onCleanup {
          for tab in app.library.allTabs where tab.isRecoveryCodePage { app.actions.removeTab(tab, userInitiated: false, canUndo: false) }
          WindowCaptureHiding.inAutomatedRuns = false
          LiveKeyRequests.forgetCounts(in: app.defaults)
          live.sealsHistory = false
          sync.setAutoSync(savedAutoSync, showNotification: false)
          RecoveryCodeNudge.forget(live: live, defaults: app.defaults)
        }
        live.sealsHistory = true
        sync.setAutoSync([.session], showNotification: false)
        try await ctx.waitUntil("the account's key made here", timeout: 30) { live.accountKeyID != nil && live.hasHistoryKey }
        app.openRecoveryCodePage()
        let make = try await ctx.visibleControl("recovery.make", in: w, "Make my code")
        await E2EInput.click(at: NSPoint(x: make.midX, y: make.midY), in: w)
        _ = try await ctx.visibleControl("recovery.code", in: w, "the code")
        let masked = E2ESecretCaptures.masked(in: try ctx.unwrap(w.contentView, "the window's content"))
        ctx.expect(!masked.isEmpty, "the code masked")
        let screen = try ctx.unwrap(w.screen, "the window's screen")
        let refresh = 1000 / Double(max(30, screen.maximumFramesPerSecond))
        let directory = ctx.artifactDirectory.appendingPathComponent("recovery-pacing-film")
        let film = try ctx.unwrap(E2EWindowFilm(window: w, directory: directory, fps: 60, seconds: 240, region: w.frame), "a screen recording")
        ctx.onCleanup { _ = try? await film.finish() }
        await ctx.sleep(1)

        /// One round: two of each slide (the sidebar out and in, the side pane open and closed), the app's frame times, and
        /// when each slide started (system uptime).
        @MainActor func round() async -> (app: [Double], starts: [TimeInterval]) {
          let timer = E2EFrameTimer()
          timer.start(on: w.contentView!)
          var starts: [TimeInterval] = []
          for _ in 0..<2 {
            for slide in 0..<4 {
              starts.append(ProcessInfo.processInfo.systemUptime)
              if slide < 2 { app.layout.toggleLeftPanel(focusMode: app.focus.focusMode) } else { app.toggleSplitScreen() }
              await ctx.sleep(0.6)
            }
          }
          return (timer.stop(), starts)
        }
        let order = [true, false, false, true, true, false, false, true, true, false, false, true]
        film.mark("warm-up")
        _ = await round()
        _ = await round()
        var rounds: [(masked: Bool, app: [Double], starts: [TimeInterval])] = []
        for (n, on) in order.enumerated() {
          for v in masked { WindowCaptureHiding.hide(v, on) }
          await ctx.sleep(0.3)
          film.mark("round \(n + 1) \(on ? "masked" : "unmasked")")
          let r = await round()
          rounds.append((on, r.app, r.starts))
        }
        for v in masked { WindowCaptureHiding.hide(v) }
        await ctx.sleep(0.5)
        _ = try await film.finish()

        // The recording's frames (system uptime), from its list: each frame's start is the first frame's plus the durations
        // before it.
        let list = (try? String(contentsOf: directory.appendingPathComponent("frames.ffconcat"), encoding: .utf8)) ?? ""
        var frameTimes: [TimeInterval] = []
        var at = film.firstFrameUptime ?? 0
        for line in list.split(separator: "\n") where line.hasPrefix("duration ") {
          frameTimes.append(at)
          at += Double(line.dropFirst("duration ".count)) ?? 0
        }
        ctx.log("PACING recording: \(frameTimes.count) frames, \(String(format: "%.0f", refresh)) ms refresh, \(screen.localizedName) at \(screen.backingScaleFactor)x")
        /// The gaps between the recording's frames while a slide moves (its first 0.3 s): a gap past 1.5 refreshes is a
        /// frame the screen didn't get.
        func gaps(_ starts: [TimeInterval]) -> [Double] {
          starts.flatMap { s -> [Double] in
            let inside = frameTimes.filter { $0 >= s && $0 <= s + 0.3 }
            return zip(inside.dropFirst(), inside).map { ($0 - $1) * 1000 }
          }
        }
        func stats(_ v: [Double]) -> PacingStats {
          let ms = v.sorted()
          guard !ms.isEmpty else { return PacingStats(frames: 0, p50: 0, p95: 0, p99: 0, max: 0, hitches: 0) }
          let q = { (p: Double) in ms[min(ms.count - 1, Int(Double(ms.count) * p))] }
          return PacingStats(frames: ms.count, p50: q(0.5), p95: q(0.95), p99: q(0.99), max: ms.last!, hitches: ms.filter { $0 > refresh * 1.5 }.count)
        }
        func line(_ s: PacingStats) -> String {
          String(format: "%d frames, p50 %.2f, p95 %.2f, p99 %.2f, max %.1f ms, hitches %d", s.frames, s.p50, s.p95, s.p99, s.max, s.hitches)
        }
        for (n, r) in rounds.enumerated() {
          ctx.log("PACING round \(n + 1) \(r.masked ? "masked  " : "unmasked"): app \(line(stats(r.app))) | recording \(line(stats(gaps(r.starts))))")
        }
        for on in [false, true] {
          let these = rounds.filter { $0.masked == on }
          let appHitches = these.map { stats($0.app).hitches }, recHitches = these.map { stats(gaps($0.starts)).hitches }
          ctx.log("PACING \(on ? "masked" : "unmasked") pooled: app \(line(stats(these.flatMap(\.app)))) | recording \(line(stats(these.flatMap { gaps($0.starts) })))"
                  + " | per round app hitches \(appHitches), recording hitches \(recHitches)")
          ctx.metric("recovery.pacing.\(on ? "masked" : "unmasked").app_frame_ms", samples: these.flatMap(\.app), keepSamples: false)
          ctx.metric("recovery.pacing.\(on ? "masked" : "unmasked").recording_gap_ms", samples: these.flatMap { gaps($0.starts) }, keepSamples: false)
        }
      }
    }]
  }
}

/// One round's frame times: the share past the middle, the near-worst and the worst, and how many missed a refresh.
private struct PacingStats { var frames: Int; var p50: Double; var p95: Double; var p99: Double; var max: Double; var hitches: Int }
