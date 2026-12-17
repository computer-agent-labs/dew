#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import CryptoKit
import DewCore
import DewEngine
import GRDB

/// Each account's data in a folder of its own (`AccountData`), in the running app
/// against the mock server. Automated runs don't divide their data by account, so these run only in a launch given
/// `--account-data`: `scripts/run-e2e.sh "account-data*" --extra "--account-data"`. Switches are caught in the
/// placement test, and made, in place, in the switching test (it ends signed out, on a new folder no account has).
final class AccountDataSuites: E2ESuiteProvider {
  @MainActor
  static func accountData(_ ctx: E2EContext) throws -> (AppState, AccountData) {
    let app = try ctx.unwrap(E2EDew.app, "app state")
    guard let data = app.accountData else { try ctx.skip("this launch doesn't divide its data by account (needs --account-data)") }
    return (app, data)
  }

  /// Signs in by the emailed code, as `E2EDew.signIn` does, without its checks (a sign-in for another account doesn't
  /// sign in here).
  @MainActor
  static func signIn(_ ctx: E2EContext, _ email: String) async throws {
    let backend = try E2EDew.backend(ctx)
    try await E2EDew.mock(ctx, "POST", "/__mock/user", body: ["email": email, "name": "Someone"])
    await backend.account.signIn(email: email)
    try ctx.require(backend.account.signInStep == .waitingForCode(email: email), "the code was mailed", "\(backend.account.signInStep)")
    await backend.account.submitCode(try await E2EDew.mailedCode(ctx, email: email))
  }

  override func suites() -> [E2ESuite] {
    [E2ESuite("account-data") { s in
      s.summary = "Each account's data on the Mac: the open folder, sign-ins placed on their own data, Log out — mock server"

      s.test("The launch opens an account folder: the database and the settings are in it, the engine's profile is named after it") { ctx in
        let (app, data) = try Self.accountData(ctx)
        let root = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.options.resolvedUserDataDirectory, "data root")
        let fm = FileManager.default
        ctx.expect(data.folder.path.hasPrefix(root.appendingPathComponent("Accounts").standardizedFileURL.path), "the folder is under Accounts/",
                   data.folder.path)
        ctx.expect(fm.fileExists(atPath: data.folder.appendingPathComponent(AccountDataFolders.databaseFileName).path), "the database is the folder's")
        let profile = data.folders.websiteDataDirectory.appendingPathComponent(data.folderName)
        ctx.expectEqual(DewEngineBootstrap.accountProfile(app.engine), data.folderName, "the engine's profiles are the folder's")
        // Chromium makes the profile's folder as it loads it (the first page, or the extensions list a moment after launch).
        try await ctx.waitUntil("the engine's profile (cookie stores) is named after the folder") { fm.fileExists(atPath: profile.path) }
        ctx.expect(!fm.fileExists(atPath: data.folder.appendingPathComponent("Chromium").path), "no Chromium profile inside the folder")
        ctx.expect(!fm.fileExists(atPath: root.appendingPathComponent(AccountDataFolders.databaseFileName).path), "no database in the root")
        ctx.expect(app.defaults !== app.machineDefaults, "the account's settings aren't the Mac's")
        app.defaults.set("e2e", forKey: "e2e.accountData.probe")
        defer { app.defaults.removeObject(forKey: "e2e.accountData.probe") }
        ctx.expectEqual(UserDefaults.standard.persistentDomain(forName: data.settingsSuiteName)?["e2e.accountData.probe"] as? String, "e2e",
                        "the account's settings are kept in its folder")
      }

      s.test("A custom workspace icon is kept in the open account's folder") { ctx in
        let (app, data) = try Self.accountData(ctx)
        let workspace = try ctx.unwrap(app.currentWorkspace, "current workspace")
        let previous = workspace.iconURL
        defer { app.actions.editWorkspace(workspace, iconURL: .some(previous)) }
        let image = FileManager.default.temporaryDirectory.appendingPathComponent("e2e-icon-\(UUID().uuidString).png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: image)
        defer { try? FileManager.default.removeItem(at: image) }
        app.storeWorkspaceIcon(from: image, for: workspace)
        let saved = try ctx.unwrap(workspace.iconURL, "the workspace's icon")
        ctx.expect(saved.standardizedFileURL.path.hasPrefix(data.folder.standardizedFileURL.path + "/WorkspaceIcons/"),
                   "the icon is in the account's folder", saved.path)
        ctx.expect(FileManager.default.fileExists(atPath: saved.path), "the file is there")
      }

      s.test("Switching accounts in place: another account's sign-in and Log out open the other data without a relaunch, and nothing of the first is reachable",
             requires: [.fixtures]) { ctx in
        // Across a switch the test keeps names and values only: each step reads the open data in a helper that returns
        // before the next switch, so the test itself never keeps the data it checks is let go.
        let firstFolder = try Self.accountData(ctx).1.folderName
        try await E2EDew.resetMock(ctx)
        try E2EDew.backend(ctx).account.logOut(reason: "e2e")
        if try Self.accountData(ctx).1.ownerID != nil { try ctx.skip("this launch's folder is already an account's (run the suite on a fresh profile)") }
        let pid = getpid()
        // What a relaunch spends once the new process runs, for comparison (this run's own launch).
        let launch = ctx.runner.timeline.relative()
        for key in ["appStateReady", "didFinishLaunching", "firstWindowKey"] {
          if let v = launch[key] { ctx.metric("relaunch.process_to_\(key)", v) }
        }
        if let t0 = ctx.runner.options.passthroughSwitches["e2e-launch-t0"].flatMap({ $0 }).flatMap(Double.init) {
          ctx.metric("relaunch.open_to_process_start", ctx.runner.timeline.processStart * 1000 - t0)
        }
        let tag = String(UUID().uuidString.prefix(6)).lowercased()
        let firstEmail = "switch-a-\(tag)@example.com", secondEmail = "switch-b-\(tag)@example.com"

        // The first account's data: a workspace, a page with a cookie and local storage, a visit; live sync runs for it
        // through the switch, with an edit's push due when the second account signs in.
        try await Self.signIn(ctx, firstEmail)
        try await Self.writeData(ctx, who: "first", tag: tag)
        try await Self.startLiveSync(ctx, email: firstEmail, who: "first", tag: tag)
        try Self.addLiveWorkspace(ctx, "first late \(tag)")

        // The second account signs in: its own data opens in this process, with nothing of the first's.
        try await Self.waitForSwitch(ctx, "the second account's data opened in place") { try await Self.signIn(ctx, secondEmail) }
        let firstPushes = try await Self.livePushes(ctx, firstEmail)
        ctx.expectEqual(getpid(), pid, "no new process")
        let secondFolder = try Self.expectOpen(ctx, email: secondEmail, notFolders: [firstFolder])
        try await Self.expectNothingOf("first", tag: tag, ctx)
        Self.reportSwitch(ctx, "toSecond")
        // An extension opening a tab after the switch (a newly installed one's welcome page): Chrome makes that tab
        // itself, on the second account's profile, and Dew keeps running. Engines without patch 0063 crash there.
        if DewEngineCore.chromeMadeTabsSurviveAccountSwitch {
          try await Self.extensionOpensTab(ctx, tag: tag)
        } else {
          ctx.log("the engine has no patch 0063: the extension's tab after the switch isn't tried (it would crash)")
        }
        try await Self.writeData(ctx, who: "second", tag: tag)
        // Live sync starts fresh for the second account: its own records, nothing of the first's; the first's stopped.
        try await Self.startLiveSync(ctx, email: secondEmail, who: "second", tag: tag)
        let secondRecords = try await Self.liveWorkspaces(ctx, secondEmail)
        ctx.expect(!secondRecords.contains { $0.hasPrefix("first ") }, "none of the first account's workspaces went to the second's records",
                   secondRecords.joined(separator: ", "))
        ctx.expectEqual(try await Self.livePushes(ctx, firstEmail), firstPushes, "nothing went up for the first account after the switch")

        // The first account again: its data as it was, nothing of the second's; its live sync picks up where it stopped.
        try await Self.waitForSwitch(ctx, "the first account's data opened again") { try await Self.signIn(ctx, firstEmail) }
        ctx.expectEqual(try Self.expectOpen(ctx, email: firstEmail, notFolders: [secondFolder]), firstFolder, "the first account's folder is open again")
        try await Self.expectDataOf("first", not: "second", tag: tag, ctx)
        try await Self.expectLetGo(ctx)
        Self.reportSwitch(ctx, "backToFirst")
        ctx.expect(try ctx.unwrap(E2EDew.app, "app").liveSync?.isActive == true, "live sync runs for the first account again")
        try await ctx.waitUntil("the first account's edit from before the switch is in its records", timeout: 20) {
          try await Self.liveWorkspaces(ctx, firstEmail).contains("first late \(tag)")
        }
        let firstRecords = try await Self.liveWorkspaces(ctx, firstEmail)
        ctx.expect(!firstRecords.contains { $0.hasPrefix("second ") }, "none of the second account's workspaces went to the first's",
                   firstRecords.joined(separator: ", "))

        // Log out: no account's data (the folder no account has), and nothing of either. "Skip for now" is kept in the
        // folder it covers: one in the data open now (chosen there before a sign-in claimed it) stays with that data,
        // and Log out's new folder has none, so the sign-in card shows.
        let claimedSettings = try Self.accountData(ctx).1.settingsSuiteName
        try ctx.unwrap(E2EDew.app, "app").services.signInSkipped = true
        ctx.onCleanup { UserDefaults(suiteName: claimedSettings)?.removeObject(forKey: AppServices.signInSkippedKey) }
        try await Self.waitForSwitch(ctx, "Log out opened no account's data") { try E2EDew.backend(ctx).account.logOut() }
        let signedOutFolder = try Self.expectOpen(ctx, email: nil, notFolders: [firstFolder, secondFolder])
        try Self.expectSignInCard(ctx, "after Log out")
        try await Self.expectNothingOf("first", tag: tag, ctx)
        Self.reportSwitch(ctx, "logOut")
        ctx.expectEqual(getpid(), pid, "still the same process")

        // Skip for now there: in that folder's settings, not the Mac's; no card.
        let skippedURL = try Self.skipSignIn(ctx)

        // Log out while signed out (the command): no switch, the sign-in card on the data open now, its skip ended.
        try ctx.unwrap(E2EDew.app, "app").logOutOfDew()
        ctx.expectEqual(try Self.accountData(ctx).1.folderName, signedOutFolder, "the same data stays open")
        try Self.expectSignInCard(ctx, "after Log out while signed out")

        // Skipped again, then signed in to an account with a folder of its own: the folder no account has stays as it
        // is, skip and all, and the next Log out opens it again. The card shows there all the same.
        _ = try Self.skipSignIn(ctx)
        try await Self.waitForSwitch(ctx, "the first account's data opened again") { try await Self.signIn(ctx, firstEmail) }
        try await Self.waitForSwitch(ctx, "Log out opened no account's data again") { try E2EDew.backend(ctx).account.logOut() }
        ctx.expectEqual(try Self.expectOpen(ctx, email: nil, notFolders: [firstFolder, secondFolder]), signedOutFolder,
                        "the same folder no account has")
        try Self.expectSignInCard(ctx, "after Log out into the folder that skipped")

        // That folder's data deleted (as in Finder) while an account's is open: the next folder no account has is a new
        // one, without the skip, and the card shows there.
        _ = try Self.skipSignIn(ctx)
        try await Self.waitForSwitch(ctx, "the first account's data opened again") { try await Self.signIn(ctx, firstEmail) }
        try FileManager.default.removeItem(at: skippedURL)
        try await Self.waitForSwitch(ctx, "Log out opened a new folder no account has") { try E2EDew.backend(ctx).account.logOut() }
        _ = try Self.expectOpen(ctx, email: nil, notFolders: [firstFolder, secondFolder, signedOutFolder])
        try Self.expectSignInCard(ctx, "after the skipped folder's data was deleted")
      }

      s.test("Downloads in progress: Log out says they'll stop (the command asks only then), and so does a link that switches accounts",
             requires: [.fixtures]) { ctx in
        try await E2EDew.resetMock(ctx)
        let tag = String(UUID().uuidString.prefix(6)).lowercased()
        let firstEmail = "dl-a-\(tag)@example.com", secondEmail = "dl-b-\(tag)@example.com"
        try await Self.signIn(ctx, firstEmail)
        if try Self.accountData(ctx).1.ownerID == nil { try ctx.skip("the sign-in didn't take this launch's folder (run the suite on a fresh profile)") }
        // Another account with a folder of its own here, for the link below.
        try await Self.waitForSwitch(ctx, "the second account's data opened") { try await Self.signIn(ctx, secondEmail) }
        try await Self.waitForSwitch(ctx, "the first account's data opened again") { try await Self.signIn(ctx, firstEmail) }

        // A download runs: the Log out command asks first and says it will stop; Cancel keeps everything.
        try Self.checkLogOutAsks(ctx, tag: tag)

        // A sign-in link for the other account, opened by a page: its question says the download will stop.
        try await Self.checkLinkSaysDownloadsStop(ctx, email: secondEmail, tag: tag)

        // Confirmed, Log out opens no account's data; with no download, the command logs out at once.
        try await Self.waitForSwitch(ctx, "Log out opened no account's data") {
          let env = try ctx.unwrap(E2EDew.app?.commandSystem?.env, "command environment")
          guard case .sensitiveOperation(let operation)? = env.modals.modal else { try ctx.fail("the confirmation isn't showing") }
          operation.buttons[0].action()
        }
        ctx.expect(!(try E2EDew.backend(ctx)).account.isSignedIn, "logged out")
        try await Self.signIn(ctx, "dl-c-\(tag)@example.com")
        try await Self.waitForSwitch(ctx, "with no download, the command logs out at once") {
          let app = try ctx.unwrap(E2EDew.app, "app")
          ctx.expectEqual(app.activeDownloadCount, 0, "no download runs")
          app.commandSystem?.env.run(.logOut)
          ctx.expect(app.commandSystem?.env.modals.modal == nil, "no question")
        }
      }

      s.test("A link from another app while the sign-in card is up: no page is made or loaded, a newer link replaces it; it opens after Skip, after a new account's sign-in here once it has a name, and after a sign-in that opens the account's own data, once; with setup after the card, it waits through setup and is then one more page in Junk drawer, added quietly",
             requires: [.fixtures]) { ctx in
        let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
        try await E2EDew.resetMock(ctx)
        try E2EDew.backend(ctx).account.logOut(reason: "e2e")
        if try Self.accountData(ctx).1.ownerID != nil { try ctx.skip("this launch's folder is already an account's (run the suite on a fresh profile)") }
        let machine = try ctx.unwrap(E2EDew.app, "app").services.machineDefaults
        let oldSkipped = machine.bool(forKey: AppServices.signInSkippedKey)
        defer {
          delegate.heldSignInLink = nil
          if let app = E2EDew.app {
            app.onboarding = nil
            app.services.signInSkipped = oldSkipped
            app.enforcesAccountGate = false
          }
        }
        let tag = String(UUID().uuidString.prefix(6)).lowercased()
        let email = "held-\(tag)@example.com"
        @MainActor func link(_ name: String) throws -> URL { try ctx.fixture("/engine/basic.html?held-\(name)-\(tag)") }
        /// The open data's pages at `url`.
        @MainActor func pages(_ url: URL) throws -> [BrowserTab] { try ctx.unwrap(E2EDew.app, "app").library.allTabs.filter { $0.url == url } }
        /// The sign-in card up on the open data (a test run has none unless asked), nothing held.
        @MainActor func cardUp() async throws -> (AppState, NSWindow) {
          let app = try ctx.unwrap(E2EDew.app, "app")
          app.services.signInSkipped = false
          app.onboarding = nil
          app.enforcesAccountGate = true
          try ctx.require(app.requiresSignIn, "the sign-in card is up")
          let w = try ctx.unwrap(app.window, "browser window")
          _ = try await skipInSight(w)
          return (app, w)
        }
        /// The card's Skip for now, once the card has come in and it shows whole.
        @MainActor func skipInSight(_ w: NSWindow) async throws -> NSRect {
          _ = try await ctx.visibleControl("signin.welcomeReady", in: w, "the sign-in card", timeout: 12)
          try await ctx.waitUntil("the card's Skip for now shows whole", timeout: 12) {
            guard let full = E2EViewFrames.frame("signin.skip", in: w), let shown = E2EViewFrames.visibleFrame("signin.skip", in: w) else { return false }
            return shown.height >= full.height - 1 && shown.width >= full.width - 1
          }
          return try ctx.unwrap(E2EViewFrames.visibleFrame("signin.skip", in: w), "Skip for now")
        }
        /// A link opened while the card is up: held, nothing made for it.
        @MainActor func openHeld(_ url: URL, _ app: AppState) throws {
          let miniWindows = app.effects.miniWindows.externalTabs.count
          delegate.open(url)
          ctx.expectEqual(delegate.heldSignInLink, url, "the link is held")
          ctx.expect(try pages(url).isEmpty, "no page is made for it (nothing loads)")
          ctx.expectEqual(app.effects.miniWindows.externalTabs.count, miniWindows, "no mini-window")
          ctx.expect(app.requiresSignIn, "the card stays up")
        }
        /// The held link opened once in the open data, through the usual link path; its page closed again.
        @MainActor func expectOpenedOnce(_ url: URL, _ what: String, capture: String? = nil) async throws {
          try await ctx.waitUntil("\(what): the held link opens", timeout: 15) { (try? pages(url).count) == 1 }
          let app = try ctx.unwrap(E2EDew.app, "app")
          let page = try ctx.unwrap(try pages(url).first, "its page")
          ctx.expect(page.liveState.cameFromOtherApp, "opened as a link from another app")
          ctx.expect(delegate.heldSignInLink == nil, "nothing held any more")
          await ctx.sleep(0.5)
          ctx.expectEqual(try pages(url).count, 1, "opened once")
          if let capture, let window = app.effects.miniWindows.window(for: page.id) { ctx.capture(window, capture) }
          app.effects.closeMiniWindow(page)
          app.actions.removeTab(page, userInitiated: false, canUndo: false)
        }

        // No account's data, the card up: a link is held, and the next replaces it.
        var (app, w) = try await cardUp()
        let first = try link("a"), second = try link("b")
        try openHeld(first, app)
        ctx.capture(w, "held-link-card")
        try openHeld(second, app)
        ctx.expect(try pages(first).isEmpty, "the first link never opens")

        // Skip for now: the newest link opens, in this data.
        let skip = try await skipInSight(w)
        await E2EInput.click(at: NSPoint(x: skip.midX, y: skip.midY), in: w)
        try await expectOpenedOnce(second, "after Skip", capture: "held-link-after-skip")
        ctx.expect(try pages(first).isEmpty, "the replaced link didn't open")

        // Setup between the card and the browser: the link waits through setup's pages, then it's one more page where
        // links go (Junk drawer), added quietly: no mini-window, not switched to, no tip; once.
        (app, w) = try await cardUp()
        let commands = try ctx.unwrap(app.commandSystem, "commands")
        let setupFolder = FileManager.default.temporaryDirectory.appendingPathComponent("dew-held-link-setup-\(tag)")
        defer { try? FileManager.default.removeItem(at: setupFolder) }
        let setup = OnboardingSystem(commands: commands, importer: nil, userDataDirectory: setupFolder)
        setup.allowsDefaultBrowserChange = false
        setup.allowsDockChange = false
        setup.startsWalkthroughOnCompletion = false
        app.onboarding = setup
        let afterSetup = try link("setup")
        try openHeld(afterSetup, app)
        let skipToSetup = try await skipInSight(w)
        await E2EInput.click(at: NSPoint(x: skipToSetup.midX, y: skipToSetup.midY), in: w)
        try await ctx.waitUntil("Skip for now gives way to setup", timeout: 5) { !app.requiresSignIn && app.onboarding === setup }
        await ctx.sleep(0.5)
        ctx.capture(w, "held-link-setup")
        ctx.expectEqual(delegate.heldSignInLink, afterSetup, "the link is still held through setup")
        ctx.expect(try pages(afterSetup).isEmpty, "no page made for it during setup")
        // Setup ends (as its last page's `finish` ends it: the app's setup goes); what tips hear from here on.
        var tipSignals: [HintSignal] = []
        let hints = app.actions.hints, sink = hints.sink
        hints.sink = { event in
          if case .signal(let signal) = event { tipSignals.append(signal) }
          sink?(event)
        }
        defer { hints.sink = sink }
        let miniWindowsBefore = app.effects.miniWindows.externalTabs.count
        app.onboarding = nil
        try await ctx.waitUntil("after setup: the held link is a page", timeout: 15) { (try? pages(afterSetup).count) == 1 }
        let setupPage = try ctx.unwrap(try pages(afterSetup).first, "its page")
        ctx.expect(setupPage.workspace?.isQuick == true, "in Junk drawer (no rule picks another)", "\(setupPage.workspace?.title ?? "none")")
        ctx.expect(setupPage.liveState.cameFromOtherApp, "kept as a link from another app")
        ctx.expect(delegate.heldSignInLink == nil, "nothing held any more")
        await ctx.sleep(0.5)
        ctx.expectEqual(try pages(afterSetup).count, 1, "added once")
        ctx.expect(app.effects.miniWindows.window(for: setupPage.id) == nil, "no mini-window for it")
        ctx.expectEqual(app.effects.miniWindows.externalTabs.count, miniWindowsBefore, "no mini-window opened")
        ctx.expect(app.displayedPrimaryTab !== setupPage, "not switched to")
        ctx.expect(!tipSignals.contains(.linkArrivedInJunkDrawer), "no Junk drawer tip", "\(tipSignals)")
        hints.sink = sink
        // For review: Junk drawer's pages, the link's on top.
        let shownWorkspace = app.currentWorkspace
        if let junk = setupPage.workspace {
          app.actions.goToWorkspace(junk, userInitiated: false)
          await ctx.sleep(0.8)
          ctx.capture(w, "held-link-after-setup-junk-drawer")
          if let shownWorkspace { app.actions.goToWorkspace(shownWorkspace, userInitiated: false) }
        }
        app.actions.removeTab(setupPage, userInitiated: false, canUndo: false)

        // A new account's sign-in placed on this data (it takes the folder no account has): the card stays up for its
        // name, the link still held; the name given, it opens here.
        (app, w) = try await cardUp()
        let here = try link("here")
        try openHeld(here, app)
        let backend = try E2EDew.backend(ctx)
        await backend.account.signIn(email: email)
        try ctx.require(backend.account.signInStep == .waitingForCode(email: email), "the code was mailed", "\(backend.account.signInStep)")
        await backend.account.submitCode(try await E2EDew.mailedCode(ctx, email: email))
        try await ctx.waitUntil("signed in to a new account, asked for its name", timeout: 5) { backend.account.signInStep == .askForName }
        try ctx.require(try Self.accountData(ctx).1.ownerID != nil, "the sign-in took this folder")
        await ctx.sleep(0.5)
        ctx.expect(app.requiresSignIn, "the card stays up for the name")
        ctx.expectEqual(delegate.heldSignInLink, here, "the link is still held")
        ctx.expect(try pages(here).isEmpty, "no page made for it yet")
        await backend.account.continueSignIn(name: "Held \(tag)")
        let accountFolder = try Self.accountData(ctx).1.folderName
        try await expectOpenedOnce(here, "after a sign-in on this data")

        // Log out (no account's data again, in place), the card up, a link held: the account's sign-in opens its own
        // folder, and the link opens there, once.
        try await Self.waitForSwitch(ctx, "Log out opened no account's data") { try E2EDew.backend(ctx).account.logOut() }
        (app, w) = try await cardUp()
        let elsewhere = try link("elsewhere")
        try openHeld(elsewhere, app)
        try await Self.waitForSwitch(ctx, "the account's data opened") { try await Self.signIn(ctx, email) }
        ctx.expectEqual(try Self.expectOpen(ctx, email: email, notFolders: []), accountFolder, "the account's own folder is open")
        try await expectOpenedOnce(elsewhere, "after a sign-in that opened the account's data")

        // Signed out again, on no account's data, for the tests after this one.
        try await Self.waitForSwitch(ctx, "Log out opened no account's data") { try E2EDew.backend(ctx).account.logOut() }
      }

      s.test("A sign-in takes the folder no account has; another account's opens its own data, never this one", requires: [.fixtures]) { ctx in
        let (app, data) = try Self.accountData(ctx)
        let backend = try E2EDew.backend(ctx)
        try await E2EDew.resetMock(ctx)
        let (openElsewhere, signedOutByUser) = (data.openElsewhere, data.signedOutByUser)
        var switches = 0, logOuts = 0
        data.openElsewhere = { switches += 1 }
        data.signedOutByUser = { logOuts += 1 }
        defer {
          backend.account.logOut(reason: "e2e")
          data.openElsewhere = openElsewhere
          data.signedOutByUser = signedOutByUser
        }
        backend.account.logOut(reason: "e2e")
        if data.ownerID != nil { try ctx.skip("this launch's folder is already an account's (run the suite on a fresh profile)") }

        try await Self.signIn(ctx, "first@example.com")
        try ctx.require(backend.account.isSignedIn, "signed in to the first account", "\(backend.account.signInStep)")
        let first = try ctx.unwrap(backend.account.profile?.userID, "first account's id")
        ctx.expectEqual(data.ownerID, first, "the open folder is the first account's now")
        ctx.expect(backend.account.ownsOpenData, "the signed-in account owns the open data (sync may run)")
        ctx.expectEqual(switches, 0, "no switch for the folder's own account")

        try await Self.signIn(ctx, "second@example.com")
        ctx.expectEqual(switches, 1, "the second account opens its own data")
        ctx.expect(!backend.account.isSignedIn, "the second account isn't signed in on the first one's data")
        ctx.expect(!backend.account.ownsOpenData, "nothing syncs the first account's data for the second")
        ctx.expect(app.liveSync?.isActive != true, "live sync stopped")
        ctx.expectEqual(data.ownerID, first, "the folder stays the first account's")
        let folders = data.folders
        let second = try ctx.unwrap(folders.loadRegistry()?.signedIn, "the Mac is signed in to the second account")
        ctx.expect(second.accountID != first, "the registry names the second account")

        // What the switch opens (as a launch would): the second account's own folder, empty, the first's left as it was.
        let options = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.options, "launch options")
        var registry = try folders.prepare()
        let next = try folders.folderForLaunch(AccountDataWiring.storedSession(options: options, machine: app.machineDefaults), registry: &registry)
        ctx.expectEqual(next.accountID, second.accountID, "the switch opens the second account's folder")
        ctx.expect(next.name != data.folderName, "a folder of its own")
        ctx.expect(!FileManager.default.fileExists(atPath: folders.folderURL(next.name).appendingPathComponent(AccountDataFolders.databaseFileName).path),
                   "a new account starts empty")

        // The first account again, here: its own data, no switch. Then Log out opens no account's data.
        try await Self.signIn(ctx, "first@example.com")
        ctx.expect(backend.account.isSignedIn && backend.account.ownsOpenData, "the first account signs back in on its data")
        ctx.expectEqual(switches, 1, "no switch for it")
        backend.account.logOut()
        ctx.expectEqual(logOuts, 1, "Log out opens no account's data")
        ctx.expect(folders.loadRegistry()?.signedIn == nil, "the Mac is signed in to no one")
      }

      s.test("The sign-in card lists the accounts with data on this Mac: Remove from this Mac deletes one, a row signs in to its own data",
             timeout: 240, requires: [.fixtures, .shellDriver]) { ctx in
        try await E2EDew.resetMock(ctx)
        try E2EDew.backend(ctx).account.logOut(reason: "e2e")
        if try Self.accountData(ctx).1.ownerID != nil { try ctx.skip("this launch's folder is already an account's (run the suite on a fresh profile)") }
        let tag = String(UUID().uuidString.prefix(6)).lowercased()
        let firstEmail = "list-a-\(tag)@example.com", secondEmail = "list-b-\(tag)@example.com"
        try await Self.signIn(ctx, firstEmail)
        let firstFolder = try Self.accountData(ctx).1.folderName
        try await Self.waitForSwitch(ctx, "the second account's data opened") { try await Self.signIn(ctx, secondEmail) }
        let secondFolder = try Self.expectOpen(ctx, email: secondEmail, notFolders: [firstFolder])
        // Text size is the account's own: Larger on this one, Default on the sign-in card once it's signed out, Larger
        // again back on its data.
        try ctx.unwrap(E2EDew.app, "app on the second account's data").textSize = .larger
        ctx.expectEqual(DewType.scale, TextSize.larger.scale, "the account's own Text size")
        try await Self.waitForSwitch(ctx, "Log out opened no account's data") { try E2EDew.backend(ctx).account.logOut() }
        let openFolder = try Self.expectOpen(ctx, email: nil, notFolders: [firstFolder, secondFolder])
        // This Mac's own data, used without an account (as a launch after Skip for now marks it).
        try Self.accountData(ctx).1.folders.markUsedWithoutAccount()

        // The card, as Log out leaves it for someone who uses it.
        let app = try ctx.unwrap(E2EDew.app, "app")
        let (oldGate, oldScheme) = (app.enforcesAccountGate, app.preferences.colorScheme)
        app.onboarding = nil
        app.services.signInSkipped = false
        app.enforcesAccountGate = true
        ctx.onCleanup {
          let app = E2EDew.app
          app?.colorScheme = oldScheme
          app?.enforcesAccountGate = oldGate
          if (try? E2EDew.backend(ctx).account.isSignedIn) == true {
            try? await Self.waitForSwitch(ctx, "Log out at the end") { try E2EDew.backend(ctx).account.logOut() }
          }
        }
        let (_, w) = try await ctx.shell()
        let controller = try ctx.unwrap(app.services.windows.controller(of: app), "window controller")
        try await ctx.env.ensureForeground(w)
        try await DewAccountSuites.waitForCard(w, controller, ctx)
        _ = try await ctx.visibleControl("signin.accounts", in: w, "the accounts on this Mac", timeout: 5)
        ctx.expectEqual(DewType.scale, TextSize.default.scale, "the sign-in card is at Default, though the last account had Larger")
        let second = try await ctx.visibleControl("signin.account.\(secondEmail)", in: w, "the account just left")
        let first = try await ctx.visibleControl("signin.account.\(firstEmail)", in: w, "the other account")
        // Window coordinates: y goes up.
        ctx.expect(second.minY > first.maxY - 1, "the account just left is first")
        _ = try await ctx.visibleControl("signin.anotherAccount", in: w, "Use another account")
        ctx.expect(E2EViewFrames.frame("signin.google", in: w) == nil, "the list, not the usual ways")
        // Over this Mac's own data, Skip for now is the way to it: no This Mac row beside it.
        _ = try await ctx.visibleControl("signin.skip", in: w, "Skip for now under the list")
        ctx.expect(E2EViewFrames.frame("signin.thisMac", in: w) == nil, "no This Mac row while Skip for now shows")
        for scheme in [ColorSchemeSetting.light, .dark] {
          app.colorScheme = scheme
          await ctx.sleep(1.2)
          ctx.capture(w, "signin-accounts-\(scheme.rawValue)")
        }
        app.colorScheme = .light

        // Use another account: the usual ways, with Back; Esc comes back.
        let another = try await ctx.visibleControl("signin.anotherAccount", in: w, "Use another account")
        await E2EInput.click(at: NSPoint(x: another.midX, y: another.midY), in: w)
        _ = try await ctx.visibleControl("signin.google", in: w, "Continue with Google", timeout: 3)
        _ = try await ctx.visibleControl("signin.backToAccounts", in: w, "Back")
        _ = try await ctx.visibleControl("signin.skip", in: w, "Skip for now beside Back")
        await ctx.sleep(0.6)
        ctx.capture(w, "signin-accounts-another-light")
        await E2EInput.press(.escape, in: w)
        _ = try await ctx.visibleControl("signin.accounts", in: w, "the list again", timeout: 3)

        // Remove from this Mac (the row's ⋯, here its accessibility action): asked first; Cancel keeps it.
        @MainActor func row(_ email: String) -> SignInAccountRow? {
          func find(_ view: NSView) -> SignInAccountRow? {
            if let row = view as? SignInAccountRow, case .account(let stored) = row.kind, stored.email == email { return row }
            return view.subviews.lazy.compactMap(find).first
          }
          return w.contentView.flatMap(find)
        }
        @MainActor func askToRemove(_ email: String) async throws {
          let action = try ctx.unwrap(row(email)?.accessibilityCustomActions()?.first { $0.name == "Remove from this Mac" }, "Remove from this Mac on \(email)")
          _ = action.handler?()
          _ = try await ctx.visibleControl("signin.question", in: w, "the question", timeout: 3)
        }
        // The question says what sync keeps, read from the account's own folder: off, on but never finished, on and synced.
        let data = try Self.accountData(ctx).1
        let settingsFile = data.folders.folderURL(firstFolder).appendingPathComponent(AccountDataFolders.settingsFileName)
        let settings = (try? Data(contentsOf: settingsFile)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] } ?? [:]
        // An encrypted account, as live sync records it in the account's own database (the folder isn't open).
        @MainActor func recordHistoryKeys(sealed: Bool, recoveryMade: Bool) throws {
          let database = try AppDatabase.open(at: data.folders.folderURL(firstFolder).appendingPathComponent(AccountDataFolders.databaseFileName))
          defer { database.close() }
          var keys = LiveSyncState.HistoryKeys()
          keys.keyID = sealed ? "e2e-key" : nil
          keys.recoveryMade = recoveryMade ? Date().addingTimeInterval(-19 * 86400).timeIntervalSince1970 * 1000 : nil
          let json = String(decoding: try JSONEncoder().encode(keys), as: UTF8.self)
          try database.writer.write { db in try LiveMetaRecord(key: LiveMetaRecord.historyKeys, value: json).save(db) }
        }
        let synced: [String: Any] = [SyncService.Keys.syncsWorkspaces: true, SyncService.Keys.lastSync: Date().addingTimeInterval(-2 * 3600).timeIntervalSince1970]
        let states: [(name: String, sync: [String: Any], sealed: Bool, recovery: Bool, words: String)] = [
          ("off", [SyncService.Keys.syncsWorkspaces: false, SyncService.Keys.syncsCookies: false], false, false, "Sync is off"),
          ("never-synced", [SyncService.Keys.syncsWorkspaces: true], false, false, "hasn't finished yet"),
          ("synced", synced, false, false, "Last synced"),
          ("recovery-code", synced, true, true, "make sure you have your recovery code"),
          ("no-recovery-code", synced, true, false, "can't be accessed again"),
        ]
        for state in states {
          var edited = settings.filter { $0.key != SyncService.Keys.lastSync }
          edited.merge(state.sync) { $1 }
          try PropertyListSerialization.data(fromPropertyList: edited, format: .binary, options: 0).write(to: settingsFile)
          try recordHistoryKeys(sealed: state.sealed, recoveryMade: state.recovery)
          try await askToRemove(firstEmail)
          let sync = data.folders.storedSync(folderNamed: firstFolder)
          let text = RemoveFromMac.text(email: firstEmail, sync: sync, iCloudKeyID: nil)
          ctx.expect(text.contains(state.words), "the question says \(state.words)", text)
          await ctx.sleep(0.8)
          ctx.capture(w, "signin-accounts-remove-\(state.name)-light")
          let cancel = try await ctx.visibleControl("signin.removeCancel", in: w, "Cancel")
          await E2EInput.click(at: NSPoint(x: cancel.midX, y: cancel.midY), in: w)
          try await ctx.waitUntil("the question went", timeout: 3) { E2EViewFrames.frame("signin.question", in: w) == nil }
        }
        app.colorScheme = .dark
        try await askToRemove(firstEmail)
        await ctx.sleep(1.2)
        ctx.capture(w, "signin-accounts-remove-dark")
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("Esc closed the question", timeout: 3) { E2EViewFrames.frame("signin.question", in: w) == nil }
        app.colorScheme = .light
        ctx.expect(FileManager.default.fileExists(atPath: data.folders.folderURL(firstFolder).path), "Cancel deleted nothing")

        // Remove: the folder, its website data and its place in the registry go; one account left, still a list.
        try await askToRemove(firstEmail)
        let remove = try await ctx.visibleControl("signin.removeConfirm", in: w, "Remove")
        await E2EInput.click(at: NSPoint(x: remove.midX, y: remove.midY), in: w)
        try await ctx.waitUntil("the row went", timeout: 10) { E2EViewFrames.frame("signin.account.\(firstEmail)", in: w) == nil }
        ctx.expect(!FileManager.default.fileExists(atPath: data.folders.folderURL(firstFolder).path), "its folder is deleted")
        let registry = try ctx.unwrap(data.folders.loadRegistry(), "registry")
        ctx.expect(registry.folder(named: firstFolder) == nil, "the registry no longer has it")
        let website = data.folders.websiteDataDirectory.appendingPathComponent(firstFolder)
        ctx.expect(!FileManager.default.fileExists(atPath: website.path) || registry.websiteDataToDelete?.contains(firstFolder) == true,
                   "its website data is deleted (or by the next launch, if the engine still has it)")
        ctx.expect(FileManager.default.fileExists(atPath: data.folders.folderURL(secondFolder).path), "the other account's data is kept")
        _ = try await ctx.visibleControl("signin.account.\(secondEmail)", in: w, "one account: still a list")
        ctx.expect(row(secondEmail) != nil && data.folderName == openFolder, "the open data is untouched")

        // A row: that account's sign-in, its address chosen (an emailed code here); the code opens its own data.
        let backend = try E2EDew.backend(ctx)
        let rowFrame = try await ctx.visibleControl("signin.account.\(secondEmail)", in: w, "the account's row")
        await E2EInput.click(at: NSPoint(x: rowFrame.midX, y: rowFrame.midY), in: w)
        ctx.capture(w, "signin-accounts-signing-in-light")
        try await ctx.waitUntil("the code was mailed to the row's address", timeout: 10) {
          backend.account.signInStep == .waitingForCode(email: secondEmail)
        }
        _ = try await ctx.visibleControl("signin.code", in: w, "the code's step", timeout: 3)
        await ctx.sleep(0.6)
        ctx.capture(w, "signin-accounts-code-light")
        let code = try await E2EDew.mailedCode(ctx, email: secondEmail)
        try await Self.waitForSwitch(ctx, "the row's account opened its own data") { await backend.account.submitCode(code) }
        ctx.expectEqual(try Self.expectOpen(ctx, email: secondEmail, notFolders: [firstFolder, openFolder]), secondFolder, "back on its own data")
        ctx.expectEqual(DewType.scale, TextSize.larger.scale, "back on its data, its own Text size again")

        // The server ends the session on the account's own data: that card has no Skip for now, and This Mac's row (its
        // data was used without an account) is the way to it instead. The two never show together.
        @MainActor func cardOverOpenData() async throws -> NSWindow {
          let app = try ctx.unwrap(E2EDew.app, "app")
          app.onboarding = nil
          app.enforcesAccountGate = true
          app.colorScheme = .light
          let (_, window) = try await ctx.shell()
          let controller = try ctx.unwrap(app.services.windows.controller(of: app), "window controller")
          try await DewAccountSuites.waitForCard(window, controller, ctx)
          ctx.expectEqual(DewType.scale, TextSize.default.scale, "the card over the Larger account's own data is at Default")
          return window
        }
        @MainActor func askToRemoveThisMac(_ window: NSWindow) async throws {
          func find(_ view: NSView) -> SignInAccountRow? {
            if let row = view as? SignInAccountRow, case .thisMac = row.kind { return row }
            return view.subviews.lazy.compactMap(find).first
          }
          let action = try ctx.unwrap(window.contentView.flatMap(find)?.accessibilityCustomActions()?.first { $0.name == "Remove from this Mac" },
                                      "Remove from this Mac on This Mac")
          _ = action.handler?()
          _ = try await ctx.visibleControl("signin.question", in: window, "the question", timeout: 3)
        }
        try E2EDew.backend(ctx).account.logOut(reason: "e2e")
        var ended = try await cardOverOpenData()
        _ = try await ctx.visibleControl("signin.account.\(secondEmail)", in: ended, "the account whose session ended")
        _ = try await ctx.visibleControl("signin.thisMac", in: ended, "This Mac, used without an account", timeout: 5)
        ctx.expect(E2EViewFrames.frame("signin.skip", in: ended) == nil, "no Skip for now while the This Mac row shows")
        for scheme in [ColorSchemeSetting.light, .dark] {
          E2EDew.app?.colorScheme = scheme
          await ctx.sleep(1.2)
          ctx.capture(ended, "signin-accounts-this-mac-\(scheme.rawValue)")
        }
        E2EDew.app?.colorScheme = .light
        try await askToRemoveThisMac(ended)
        await ctx.sleep(0.8)
        ctx.capture(ended, "signin-accounts-remove-this-mac-light")
        let cancelThisMac = try await ctx.visibleControl("signin.removeCancel", in: ended, "Cancel")
        await E2EInput.click(at: NSPoint(x: cancelThisMac.midX, y: cancelThisMac.midY), in: ended)
        try await ctx.waitUntil("the question went", timeout: 3) { E2EViewFrames.frame("signin.question", in: ended) == nil }

        // Its row opens this Mac's own data, signed out, as Skip for now does.
        let thisMacRow = try await ctx.visibleControl("signin.thisMac", in: ended, "This Mac")
        try await Self.waitForSwitch(ctx, "This Mac's row opened this Mac's own data") {
          await E2EInput.click(at: NSPoint(x: thisMacRow.midX, y: thisMacRow.midY), in: ended)
        }
        ctx.expectEqual(try Self.expectOpen(ctx, email: nil, notFolders: [firstFolder, secondFolder]), openFolder, "this Mac's own data")
        ctx.expect(E2EDew.app?.services.signInSkipped == true, "as after Skip for now")

        // Back on the account, its session ends again: Remove from this Mac takes This Mac's data away, and the passwords
        // saved on it.
        try await Self.waitForSwitch(ctx, "the account's own data again") { try await Self.signIn(ctx, secondEmail) }
        try E2EDew.backend(ctx).account.logOut(reason: "e2e")
        ended = try await cardOverOpenData()
        try await askToRemoveThisMac(ended)
        let removeThisMac = try await ctx.visibleControl("signin.removeConfirm", in: ended, "Remove")
        await E2EInput.click(at: NSPoint(x: removeThisMac.midX, y: removeThisMac.midY), in: ended)
        try await ctx.waitUntil("This Mac's row went", timeout: 10) { E2EViewFrames.frame("signin.thisMac", in: ended) == nil }
        let thisMacFolders = try Self.accountData(ctx).1.folders
        ctx.expect(!FileManager.default.fileExists(atPath: thisMacFolders.folderURL(openFolder).path), "This Mac's folder is deleted")
        try await ctx.waitUntil("its passwords were deleted", timeout: 10) { thisMacFolders.loadRegistry()?.secretsToDelete == nil }
        let afterThisMac = try ctx.unwrap(thisMacFolders.loadRegistry(), "registry")
        ctx.expect(afterThisMac.folder(named: openFolder) == nil, "the registry no longer has it")
        _ = try await ctx.visibleControl("signin.account.\(secondEmail)", in: ended, "the account is still listed")
        // Signed in again on its own data, for Delete account.
        try await Self.signIn(ctx, secondEmail)
        ctx.expectEqual(try Self.expectOpen(ctx, email: secondEmail, notFolders: [firstFolder, openFolder]), secondFolder, "on its own data")
        ctx.expectEqual(DewType.scale, TextSize.larger.scale, "signed in again in place, its own Text size again")

        // Delete account with "Also remove its data from this Mac": once its sign-out has opened other data, the account's
        // folder, website data and this Mac's sync keys go, and the card shows without it.
        let accountID = try ctx.unwrap(try Self.accountData(ctx).1.ownerID, "the account's id (the open data's owner)")
        let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
        let keys = AppDelegate.syncKeyStore(options: delegate.options)
        let keyAccount = SyncKey.account(userID: accountID)
        try keys.save(SyncKey.random(account: keyAccount), account: keyAccount)
        try keys.setAside(SyncKey.random(account: keyAccount), account: keyAccount)
        try keys.save(SyncKey.random(account: keyAccount), account: keyAccount)
        let signedIn = try ctx.unwrap(E2EDew.app, "app on the account's data")
        let signedInEnv = try ctx.unwrap(signedIn.commandSystem?.env, "command environment")
        let (_, accountWindow) = try await ctx.shell()
        signedIn.colorScheme = .light
        signedInEnv.modals.present(.accountPreferences(.account))
        let delete = try await ctx.visibleControl("account.delete", in: accountWindow, "Delete account", scrollingIn: "preferences.account.list")
        await E2EInput.click(at: NSPoint(x: delete.midX, y: delete.midY), in: accountWindow)
        let removeHere = try await ctx.visibleControl("account.delete.removeHere", in: accountWindow, AlertCatalog.DeleteAccountCopy.removeHere, timeout: 3)
        await E2EInput.click(at: NSPoint(x: removeHere.midX, y: removeHere.midY), in: accountWindow)
        try await ctx.waitUntil("the switch is on", timeout: 3) {
          (SettingsStills.view("account.delete.removeHere", in: accountWindow) as? NSSwitch)?.state == .on
        }
        await ctx.sleep(0.6)
        ctx.capture(accountWindow, "account-delete-remove-here-light")
        let confirm = try ctx.unwrap(E2EViewFrames.frame("modal.button.Delete account", in: accountWindow), "the Delete account button")
        try await Self.waitForSwitch(ctx, "Delete account signed out to no account's data") {
          await E2EInput.click(at: NSPoint(x: confirm.midX, y: confirm.midY), in: accountWindow)
        }
        let afterDelete = try ctx.unwrap(E2EDew.app?.accountData, "the data open after Delete account")
        ctx.expect(afterDelete.ownerID == nil && afterDelete.folderName != secondFolder, "no account's data is open", afterDelete.folderName)
        try await ctx.waitUntil("its folder is deleted", timeout: 10) { !FileManager.default.fileExists(atPath: afterDelete.folders.folderURL(secondFolder).path) }
        let afterRegistry = try ctx.unwrap(afterDelete.folders.loadRegistry(), "registry")
        ctx.expect(afterRegistry.folder(named: secondFolder) == nil, "the registry no longer has it")
        let secondWebsite = afterDelete.folders.websiteDataDirectory.appendingPathComponent(secondFolder)
        ctx.expect(!FileManager.default.fileExists(atPath: secondWebsite.path) || afterRegistry.websiteDataToDelete?.contains(secondFolder) == true,
                   "its website data is deleted (or by the next launch, as the engine still has it)")
        let dataRoot = delegate.options.resolvedUserDataDirectory.path
        try await ctx.waitUntil("this Mac's copy of its sync key and the key set aside for it are deleted", timeout: 10) {
          (try? keys.load(account: keyAccount)) == nil
            && !((try? FileManager.default.contentsOfDirectory(atPath: dataRoot)) ?? []).contains { $0.hasPrefix("sync-key-\(keyAccount).aside.") }
        }
        try await ctx.waitUntil("nothing of it is left to delete", timeout: 10) {
          afterDelete.folders.loadRegistry()?.secretsToDelete == nil && afterDelete.folders.loadRegistry()?.foldersToRemove == nil
        }
        let cardApp = try ctx.unwrap(E2EDew.app, "app after Delete account")
        cardApp.onboarding = nil
        cardApp.services.signInSkipped = false
        cardApp.enforcesAccountGate = true
        let (_, cardWindow) = try await ctx.shell()
        let cardController = try ctx.unwrap(cardApp.services.windows.controller(of: cardApp), "window controller")
        try await DewAccountSuites.waitForCard(cardWindow, cardController, ctx)
        _ = try await ctx.visibleControl("signin.google", in: cardWindow, "no account left here: the usual ways", timeout: 5)
        ctx.expect(E2EViewFrames.frame("signin.account.\(secondEmail)", in: cardWindow) == nil, "the deleted account isn't listed")
      }

    }, Self.beforeAccountsSeed(), Self.beforeAccountsVerify()]
  }

  // MARK: The update from before accounts (`scripts/run-e2e.sh account-migration`: two launches on one profile)

  /// The engine's isolated profile folder of a Dew profile (`DewEngineCore isolatedProfileFolderName:`).
  static func isolatedFolderName(_ id: UUID) -> String {
    "Isolated-" + SHA256.hash(data: Data(id.uuidString.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
  }

  /// An unpacked extension of the run's own, outside the data root (the update moves the root; the profile keeps the
  /// extension's path).
  static func beforeAccountsExtension(_ root: URL) throws -> URL {
    let dir = root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-extension", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data(#"{"manifest_version": 3, "name": "Dew E2E Before Accounts", "version": "1.0"}"#.utf8)
      .write(to: dir.appendingPathComponent("manifest.json"))
    return dir
  }

  /// Launch 1, a build from before accounts as testers have it (`--account-data=off`: the root is the data, the engine's
  /// root `<root>/Chromium` with `Default` as its profile): a workspace, cookies and local storage, an installed
  /// extension, a workspace with separate cookies.
  static func beforeAccountsSeed() -> E2ESuite {
    E2ESuite("account-migration-seed", explicitOnly: true) { s in
      s.summary = "The update from before accounts, launch 1: data as a build from before accounts keeps it"
      s.test("Data as a build from before accounts keeps it: a workspace, cookies, local storage, an extension, a workspace with separate cookies",
             requires: [.fixtures, .realEngine]) { ctx in
        let app = try ctx.unwrap(E2EDew.app, "app")
        if app.accountData != nil { try ctx.skip("this launch divides its data (run it with --account-data=off)") }
        let root = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.options.resolvedUserDataDirectory, "data root")
        let chromium = root.appendingPathComponent("Chromium", isDirectory: true)
        let fm = FileManager.default
        let workspace = app.actions.createWorkspace(title: "Before accounts", icon: "")
        let page = try await Self.openPage(ctx, app, try ctx.fixture("/engine/basic.html?before-accounts"))
        _ = try await page.evaluateJavaScript("document.cookie = 'who=before; max-age=86400; path=/'; localStorage.setItem('who', 'before'); true",
                                              userGesture: false)
        await app.engine.flushCookies(profile: .shared)
        let extensionID = try await app.engine.extensions.loadUnpacked(at: try Self.beforeAccountsExtension(root))
        await app.engine.extensions.refresh()
        let installed = try ctx.unwrap(app.engine.extensions.installed.first { $0.id == extensionID }, "the extension is installed")
        let separate = app.actions.createProfile(name: "Before accounts, separate")
        let separateWorkspace = app.actions.createWorkspace(title: "Separate cookies", icon: "", profileID: separate.id, goTo: false)
        let cookie = try ctx.unwrap(HTTPCookie(properties: [.domain: "separate.example", .path: "/", .name: "who", .value: "separate",
                                                            .expires: Date().addingTimeInterval(86_400)]), "cookie")
        ctx.expectEqual(await app.engine.setCookies([cookie], profile: separate.engineProfile), 1, "the separate profile's cookie is set")
        await app.engine.flushCookies(profile: separate.engineProfile)
        try await ctx.waitUntil("the profile is on disk as before accounts: <root>/Chromium/Default") {
          fm.fileExists(atPath: chromium.appendingPathComponent("Default/Cookies").path)
        }
        try await ctx.waitUntil("and the separate one: <root>/Chromium/Isolated-…") {
          fm.fileExists(atPath: chromium.appendingPathComponent(Self.isolatedFolderName(separate.id)).appendingPathComponent("Cookies").path)
        }
        ctx.expect(fm.fileExists(atPath: chromium.appendingPathComponent("Local State").path), "Chromium's Local State is in its root")
        ctx.expect(!fm.fileExists(atPath: root.appendingPathComponent("Accounts").path), "no account folders yet")
        app.session.flushSynchronously()
        try ctx.persistExpected(["beforeWorkspace": workspace.id.uuidString, "beforeExtension": extensionID,
                                 "beforeExtensionEnabled": installed.isEnabled ? "yes" : "no", "beforeProfile": separate.id.uuidString,
                                 "beforeProfileWorkspace": separateWorkspace.id.uuidString])
      }
    }
  }

  /// Launch 2, this build on the same root (`--account-data`): the update moves the data into an account folder and
  /// the engine's root into `Accounts/Chromium`, and everything of launch 1 is there.
  static func beforeAccountsVerify() -> E2ESuite {
    E2ESuite("account-migration-verify", explicitOnly: true) { s in
      s.summary = "The update from before accounts, launch 2: everything is in the account's folder and profiles"
      s.test("After the update, the data from before accounts is all there: the workspace, cookies, local storage, the extension, the separate cookies",
             requires: [.fixtures, .realEngine]) { ctx in
        let (app, data) = try Self.accountData(ctx)
        let root = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.options.resolvedUserDataDirectory, "data root")
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-extension")) }
        // Launch 1's record moved with the rest of the root into the folder.
        let expected = ctx.persistedExpected()
        let workspaceID = try ctx.unwrap(expected["beforeWorkspace"].flatMap(UUID.init(uuidString:)), "launch 1's record (did account-migration-seed run on this profile?)")
        ctx.expect(data.folders.loadRegistry()?.folder(named: data.folderName)?.fromBeforeAccounts == true, "the folder is the data from before accounts")
        ctx.expect(app.library.workspace(withID: workspaceID) != nil, "the workspace is back")

        // On disk: straight to the account's profiles; Chromium's Mac-wide files in the new root; nothing left behind.
        let web = data.folders.websiteDataDirectory
        let profileID = try ctx.unwrap(expected["beforeProfile"].flatMap(UUID.init(uuidString:)), "the separate profile")
        ctx.expect(fm.fileExists(atPath: web.appendingPathComponent(data.folderName).appendingPathComponent("Cookies").path),
                   "the profile is the account's: Accounts/Chromium/<folder>")
        ctx.expect(fm.fileExists(atPath: web.appendingPathComponent("\(data.folderName).\(Self.isolatedFolderName(profileID))/Cookies").path),
                   "the separate one too: Accounts/Chromium/<folder>.Isolated-…")
        ctx.expect(fm.fileExists(atPath: web.appendingPathComponent("Local State").path), "Chromium's Local State is in the new root")
        ctx.expect(!fm.fileExists(atPath: root.appendingPathComponent("Chromium").path), "nothing left in the old root")
        ctx.expect(!fm.fileExists(atPath: data.folder.appendingPathComponent("Chromium").path), "no Chromium inside the folder")
        let leftOver = (try? fm.contentsOfDirectory(atPath: root.appendingPathComponent("Left over").path)) ?? []
        ctx.expect(leftOver.isEmpty, "nothing put aside", leftOver.joined(separator: ", "))
        // An atomic save of one of the Mac's own items writes `<item>.sb-<random>` beside it and renames it over the item: one
        // in flight (`dew-catalog.json` is saved while Dew runs) is that item's, not something left behind.
        let rootItems = Set((try? fm.contentsOfDirectory(atPath: root.path)) ?? []).filter { name in
          guard let range = name.range(of: ".sb-") else { return true }
          return !AccountDataFolders.machineItems.contains(String(name[..<range.lowerBound]))
        }
        ctx.expect(rootItems.isSubset(of: AccountDataFolders.machineItems), "only the Mac's own in the root", rootItems.sorted().joined(separator: ", "))

        // In the engine: the cookies, local storage, extension and separate cookies of launch 1.
        let cookies = await app.engine.allCookies(profile: .shared)
        ctx.expect(cookies.contains { $0.name == "who" && $0.value == "before" }, "the cookies are back",
                   cookies.map { "\($0.name)=\($0.value)" }.joined(separator: ","))
        let page = try await Self.openPage(ctx, app, try ctx.fixture("/engine/basic.html?after-update"))
        let stored = try await page.evaluateJavaScript("String(localStorage.getItem('who'))", userGesture: false)
        ctx.expectEqual(stored, "\"before\"", "local storage is back")
        let extensionID = try ctx.unwrap(expected["beforeExtension"], "the extension's id")
        await app.engine.extensions.refresh()
        let installed = app.engine.extensions.installed.first { $0.id == extensionID }
        ctx.expect(installed != nil, "the extension is installed", app.engine.extensions.installed.map(\.name).joined(separator: ", "))
        ctx.expectEqual(installed.map { $0.isEnabled ? "yes" : "no" }, expected["beforeExtensionEnabled"], "and enabled as it was")
        let profile = try ctx.unwrap(app.library.profile(withID: profileID), "the separate profile is back")
        let separateWorkspace = expected["beforeProfileWorkspace"].flatMap(UUID.init(uuidString:)).flatMap { app.library.workspace(withID: $0) }
        ctx.expectEqual(separateWorkspace?.profileID, profileID, "its workspace is on it")
        let separate = await app.engine.allCookies(profile: profile.engineProfile)
        ctx.expect(separate.contains { $0.name == "who" && $0.value == "separate" }, "the separate cookies are back",
                   separate.map { "\($0.name)=\($0.value)" }.joined(separator: ","))
        ctx.expect(!cookies.contains { $0.value == "separate" } && !separate.contains { $0.value == "before" }, "each in its own profile")
      }
    }
  }

  /// The probe extension's `chrome.tabs.create` from its service worker, asked by a page of the open data: a new page.
  @MainActor
  static func extensionOpensTab(_ ctx: E2EContext, tag: String) async throws {
    let app = try ctx.unwrap(E2EDew.app, "app")
    _ = try await ctx.probeExtension()
    let page = try await openPage(ctx, app, try ctx.fixture("/tab", ["n": "ext-\(tag)"]))
    _ = try await ctx.waitForJS(page, "document.documentElement.getAttribute('data-dewprobe') === 'cs-ran'", timeout: 15)
    let target = try ctx.fixture("/tab", ["n": "ext-opened-\(tag)"])
    _ = try await ctx.js(page, "(window.postMessage({type: 'dewprobe-request', what: 'open-tab', url: \(ctx.jsString(target.absoluteString))}, '*'), true)")
    @MainActor func extensionTab() -> BrowserTab? { app.library.allTabs.first { $0.url == target } }
    // In front and loaded (the extension's tab asks to be shown once it's adopted), then closed: what follows opens
    // its own pages.
    try await ctx.waitUntil("the extension's tab opened as a page in front", timeout: 15) {
      guard let tab = extensionTab(), app.activeTabID == tab.id, let h = app.runtime.browser(for: tab) else { return false }
      return !h.state.isLoading && h.state.progress >= 1
    }
    app.actions.removeTab(try ctx.unwrap(extensionTab(), "the extension's tab"), canUndo: false)
  }

  /// Opens `url` in a new page of the current workspace and waits for it.
  @MainActor
  static func openPage(_ ctx: E2EContext, _ app: AppState, _ url: URL) async throws -> any BrowserHandle {
    let workspace = try ctx.unwrap(app.currentWorkspace, "current workspace")
    let tab = try ctx.unwrap(app.actions.createTab(in: workspace, url: url, switchToTab: true, placement: .end), "a new page")
    app.actions.goToTab(tab)
    var handle: (any BrowserHandle)?
    try await ctx.waitUntil("\(url.query ?? "the page") loaded", timeout: 20) {
      handle = app.runtime.browser(for: tab)
      guard let h = handle else { return false }
      return !h.state.isLoading && h.state.url != nil && h.state.progress >= 1
    }
    return try ctx.unwrap(handle, "the page's browser")
  }

  /// `who`'s data in the open folder: a workspace, a page with a cookie and local storage, a visit.
  @MainActor
  static func writeData(_ ctx: E2EContext, who: String, tag: String) async throws {
    let app = try ctx.unwrap(E2EDew.app, "app")
    _ = app.actions.createWorkspace(title: "\(who) \(tag)", icon: "")
    let page = try await openPage(ctx, app, try ctx.fixture("/engine/basic.html?\(who)-\(tag)"))
    _ = try await page.evaluateJavaScript("document.cookie = 'who=\(who); max-age=86400; path=/'; localStorage.setItem('who', '\(who)'); true",
                                          userGesture: false)
    await app.engine.flushCookies(profile: .shared)
    try await ctx.waitUntil("\(who)'s visit is in the history") {
      E2EDew.app?.historyIndex.entries.contains { $0.url.query?.contains("\(who)-\(tag)") == true } == true
    }
  }

  /// Live sync on for the open data, polling the mock every second (it has no doorbell); waits until `who`'s workspace
  /// is among the account's records.
  @MainActor
  static func startLiveSync(_ ctx: E2EContext, email: String, who: String, tag: String) async throws {
    let app = try ctx.unwrap(E2EDew.app, "app")
    let sync = try ctx.unwrap(try E2EDew.backend(ctx).sync, "sync")
    let live = try ctx.unwrap(app.liveSync, "live sync")
    live.pollInterval = .seconds(1)
    live.ambientDelay = .seconds(1)
    sync.setAutoSync([.session], showNotification: false)
    ctx.expect(live.isActive, "live sync runs for the \(who) account")
    try await ctx.waitUntil("the \(who) account's workspace is in its records", timeout: 20) {
      try await liveWorkspaces(ctx, email).contains("\(who) \(tag)")
    }
  }

  /// A workspace in the open data (an edit live sync pushes about a second later).
  @MainActor
  static func addLiveWorkspace(_ ctx: E2EContext, _ title: String) throws {
    let app = try ctx.unwrap(E2EDew.app, "app")
    _ = app.actions.createWorkspace(title: title, icon: "")
  }

  /// The titles of the account's workspace records on the mock.
  @MainActor
  static func liveWorkspaces(_ ctx: E2EContext, _ email: String) async throws -> [String] {
    let records = try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["records"].array ?? []
    return records.filter { $0["collection"].string == "workspace" && $0["deleted"].bool != true }.compactMap { $0["fields"]["title"].string }
  }

  /// The pushes the mock took for the account.
  @MainActor
  static func livePushes(_ ctx: E2EContext, _ email: String) async throws -> Int {
    try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["pushes"].int ?? 0
  }

  /// Runs `body` (which starts a switch) and waits for the switch, its leak check included.
  @MainActor
  static func waitForSwitch(_ ctx: E2EContext, _ description: String, _ body: @MainActor () async throws -> Void) async throws {
    let switches = AppDelegate.accountSwitchCount
    try await body()
    try await ctx.waitUntil(description, timeout: 30) { AppDelegate.accountSwitchCount > switches }
  }

  /// The open folder after a switch: not one of `notFolders`, signed in to `email` on it (nil: signed out, a folder no
  /// account has). Its name.
  @MainActor
  static func expectOpen(_ ctx: E2EContext, email: String?, notFolders: [String]) throws -> String {
    let app = try ctx.unwrap(E2EDew.app, "app after the switch")
    let data = try ctx.unwrap(app.accountData, "the open folder")
    ctx.expect(!notFolders.contains(data.folderName), "another folder is open", data.folderName)
    let account = try E2EDew.backend(ctx).account
    if let email {
      ctx.expect(account.isSignedIn && account.profile?.email == email && account.ownsOpenData, "signed in to \(email), on its own data",
                 "\(account.signInStep)")
    } else {
      ctx.expect(!account.isSignedIn && data.ownerID == nil, "signed out, on a folder no account has")
    }
    return data.folderName
  }

  /// "Skip for now" on the open folder no account has: kept in that folder's settings, not the Mac's, and no card shows
  /// (with the account gate on). The folder's URL.
  @MainActor
  static func skipSignIn(_ ctx: E2EContext) throws -> URL {
    let (app, data) = try accountData(ctx)
    app.services.signInSkipped = true
    ctx.expect(UserDefaults(suiteName: data.settingsSuiteName)?.bool(forKey: AppServices.signInSkippedKey) == true,
               "Skip for now is in the folder's settings")
    ctx.expect(app.services.machineDefaults.object(forKey: AppServices.signInSkippedKey) == nil, "and not in the Mac's")
    let gate = app.enforcesAccountGate
    app.enforcesAccountGate = true
    defer { app.enforcesAccountGate = gate }
    ctx.expect(!app.requiresSignIn, "no sign-in card on the folder that skipped")
    return data.folder
  }

  /// The open folder has no "Skip for now", nor does the Mac's settings, and the sign-in card shows (with the account gate
  /// on, as for people).
  @MainActor
  static func expectSignInCard(_ ctx: E2EContext, _ when: String) throws {
    let app = try ctx.unwrap(E2EDew.app, "app")
    ctx.expect(!app.services.signInSkipped, "no Skip for now in the folder \(when)")
    ctx.expect(app.services.machineDefaults.object(forKey: AppServices.signInSkippedKey) == nil, "none in the Mac's settings \(when)")
    let gate = app.enforcesAccountGate
    app.enforcesAccountGate = true
    defer { app.enforcesAccountGate = gate }
    ctx.expect(app.requiresSignIn, "the sign-in card shows \(when)")
  }

  /// Nothing of `who`'s data is reachable in the data open now: workspaces, history, cookies, local storage, the
  /// windows, favicons, and the last data's objects are gone.
  @MainActor
  static func expectNothingOf(_ who: String, tag: String, _ ctx: E2EContext) async throws {
    let app = try ctx.unwrap(E2EDew.app, "app")
    ctx.expect(!app.library.workspaces.contains { $0.title == "\(who) \(tag)" }, "none of the \(who) account's workspaces")
    ctx.expect(!app.historyIndex.entries.contains { $0.url.query?.contains("\(who)-\(tag)") == true }, "none of its history")
    let cookies = await app.engine.allCookies(profile: .shared)
    ctx.expect(!cookies.contains { $0.name == "who" }, "none of its cookies", cookies.map(\.name).joined(separator: ","))
    let page = try await openPage(ctx, app, try ctx.fixture("/engine/basic.html?probe-\(tag)"))
    let seen = try await page.evaluateJavaScript("document.cookie + '|' + String(localStorage.getItem('who'))", userGesture: false)
    ctx.expectEqual(seen, "\"|null\"", "a page of the same site sees none of its cookies or local storage")
    let browserWindows = NSApp.windows.filter { $0 is MainWindow && $0.isVisible }
    ctx.expect(!browserWindows.isEmpty && browserWindows.allSatisfy { window in app.allWindows.contains { $0.window === window } },
               "every browser window is the open data's", "\(browserWindows.count) windows")
    let favicons = FaviconLoader.shared.diskCache?.directory.standardizedFileURL.path ?? ""
    ctx.expect(app.accountData.map { favicons.hasPrefix($0.folder.standardizedFileURL.path) } ?? false, "page icons are kept in the open folder", favicons)
    try await expectLetGo(ctx)
  }

  /// `who`'s data is back as it was, and `other`'s isn't there.
  @MainActor
  static func expectDataOf(_ who: String, not other: String, tag: String, _ ctx: E2EContext) async throws {
    let app = try ctx.unwrap(E2EDew.app, "app")
    ctx.expect(app.library.workspaces.contains { $0.title == "\(who) \(tag)" }, "\(who)'s workspace is back")
    ctx.expect(!app.library.workspaces.contains { $0.title == "\(other) \(tag)" }, "\(other)'s isn't there")
    let cookies = await app.engine.allCookies(profile: .shared)
    ctx.expect(cookies.contains { $0.name == "who" && $0.value == who } && !cookies.contains { $0.value == other },
               "its website data is back, the other's isn't", cookies.map { "\($0.name)=\($0.value)" }.joined(separator: ","))
    let page = try await openPage(ctx, app, try ctx.fixture("/engine/basic.html?\(who)-again-\(tag)"))
    let stored = try await page.evaluateJavaScript("String(localStorage.getItem('who'))", userGesture: false)
    ctx.expectEqual(stored, "\"\(who)\"", "its local storage is back")
  }

  /// The last switch let go of every object of the data before it.
  @MainActor
  static func expectLetGo(_ ctx: E2EContext) async throws {
    let report = try ctx.unwrap(AppDelegate.lastAccountSwitch, "the switch's report")
    ctx.expect(report.leftAlive.isEmpty, "nothing of the last data's objects is still alive", report.leftAlive.joined(separator: ", "))
    if !report.leftAlive.isEmpty, !report.leakTrace.isEmpty { _ = ctx.attach(Data(report.leakTrace.utf8), name: "leak-trace.txt") }
  }

  /// A download in progress (the downloads list's own row: what the confirmation counts).
  @MainActor
  final class RunningDownload: DownloadItem {
    let id = Int.random(in: 1_000_000...9_000_000)
    let url: URL? = URL(string: "https://example.com/big.zip")
    let suggestedFilename = "big.zip"
    let destination: URL? = nil
    let receivedBytes: Int64 = 10
    let totalBytes: Int64 = 100
    var state: DownloadState = .inProgress
    let mimeType = "application/zip"
    let originatingBrowser: BrowserID? = nil
    let danger: DownloadDanger = .none
    func cancel() { state = .cancelled }
    func pause() {}
    func resume() {}
    func keepDangerous() -> Bool { false }
  }

  @MainActor
  static func checkLogOutAsks(_ ctx: E2EContext, tag: String) throws {
    let app = try ctx.unwrap(E2EDew.app, "app")
    let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
    app.downloads.start(RunningDownload())
    ctx.expectEqual(app.activeDownloadCount, 1, "a download runs")
    env.run(.logOut)
    guard case .sensitiveOperation(let operation)? = env.modals.modal else { try ctx.fail("Log out didn't ask first") }
    ctx.expect(operation.message.hasSuffix("The download in progress will stop."), "it says the download will stop", operation.message)
    operation.buttons[1].action()
    ctx.expect(env.modals.modal == nil, "Cancel closes it")
    ctx.expect((try E2EDew.backend(ctx)).account.isSignedIn, "still signed in")
    ctx.expect(app.library.workspaces.isEmpty == false, "nothing closed")
    env.run(.logOut)   // asked again, answered by the test once the link is checked
  }

  @MainActor
  static func checkLinkSaysDownloadsStop(_ ctx: E2EContext, email: String, tag: String) async throws {
    let app = try ctx.unwrap(E2EDew.app, "app")
    let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
    let backend = try E2EDew.backend(ctx)
    let question = env.modals.modal
    env.modals.dismiss()
    ctx.expect(app.accountData?.signInOpensOtherData(email: email) == true, "a link for the other account opens its data")
    ctx.expect(app.accountData?.signInOpensOtherData(email: backend.account.profile?.email ?? "") == false, "one for this account doesn't")
    try await E2EDew.mock(ctx, "POST", "/__mock/user", body: ["email": email, "name": "Someone"])
    await backend.account.signIn(email: email)
    let url = try await E2EDew.mailedLink(ctx, email: email)
    backend.account.resetSignIn()
    _ = (NSApp.delegate as? AppDelegate)?.handleDewURL(url)
    try await ctx.waitUntil("the link asks before signing in", timeout: 10) {
      if case .confirmLink = backend.account.signInStep { return true } else { return false }
    }
    let window = try ctx.unwrap(app.window, "browser window")
    try await ctx.waitUntil("its question says the download will stop") { E2EViewFrames.frame("signin.downloadsStop", in: window) != nil }
    backend.account.resetSignIn()
    env.modals.dismiss()
    if let question { env.modals.present(question) }
  }

  @MainActor
  static func reportSwitch(_ ctx: E2EContext, _ name: String) {
    guard let report = AppDelegate.lastAccountSwitch else { return }
    ctx.metric("accountSwitch.\(name).close", report.closeMs)
    ctx.metric("accountSwitch.\(name).open", report.openMs)
    ctx.metric("accountSwitch.\(name).total", report.totalMs)
    if let released = report.releasedAfterMs { ctx.metric("accountSwitch.\(name).lastDataReleasedAfter", released) }
  }
}
