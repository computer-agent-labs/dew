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

      // A Mac without the key: the page opens by itself on its code field, and the window is out of other apps' captures
      // (macOS's window screenshot takes what's behind it) only while that field is on screen in it: in the side pane too,
      // back in captures while a side view hides its card with the page still in it, out again with the page sent back
      // to the main pane and back once a web page takes its place, and with two such pages, once neither shows.
      s.test("a Mac without the key: the window is out of other apps' captures only while the code field shows, side page included",
             timeout: 180, requires: [.fixtures, .shellDriver]) { ctx in
        try DewSyncSuites.refusePrivateRun(ctx)
        try await E2EDew.resetMock(ctx)
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let backend = try E2EDew.backend(ctx)
        let sync = try ctx.unwrap(backend.sync, "cloud sync")
        let live = try ctx.unwrap(app.liveSync, "live sync")
        try await E2EDew.signIn(ctx, email: "recovery-captures@example.com")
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
        _ = ctx.capture(w, "window-web-page-after-the-recovery-page")   // what another app's window screenshot gets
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
    }]
  }
}
