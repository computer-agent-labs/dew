import AppKit
import XCTest
@testable import DewCore

/// What an in-place account switch tears down: each piece of the
/// last data stops, and nothing of it can be read or written afterwards. The whole switch (windows, engine, rebuild) is
/// checked in the running app by the E2E suite `account-data`.
@MainActor
final class AccountSwitchTests: XCTestCase {
  private var directory: URL!

  override func setUp() async throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("account-switch-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: directory)
  }

  func testAClosedDatabaseCanBeNeitherReadNorWritten() async throws {
    let database = try AppDatabase.open(at: directory.appendingPathComponent("Dew.sqlite"))
    try await database.writer.write { db in try db.execute(sql: "CREATE TABLE probe (x TEXT)") }
    database.close()
    do {
      try await database.writer.write { db in try db.execute(sql: "INSERT INTO probe VALUES ('late')") }
      XCTFail("a write after the switch reached the file")
    } catch {}
    do {
      _ = try await database.writer.read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM probe") }
      XCTFail("a read after the switch reached the file")
    } catch {}
  }

  func testTheLastFlushIsWrittenAndNothingAfterTheAutosaveStops() async throws {
    let database = try AppDatabase.open(at: directory.appendingPathComponent("Dew.sqlite"))
    let library = BrowserLibrary()
    let store = SessionStore(database: database, library: library)
    store.startAutosave()
    _ = Fixture.workspace("Before the switch", in: library)
    store.flushSynchronously()
    store.stopAutosave()
    // What the engine does while the last data's pages close (a page unloaded, a title) isn't saved.
    _ = Fixture.workspace("While closing", in: library)
    try await Task.sleep(for: .milliseconds(300))
    await store.waitForPendingWrites()
    let titles = try await database.writer.read { db in try String.fetchAll(db, sql: "SELECT title FROM workspace") }
    XCTAssertEqual(titles, ["Before the switch"])
    database.close()
  }

  func testPageIconsOfTheLastDataAreForgotten() async throws {
    let loader = FaviconLoader()
    loader.useDiskCache(at: directory.appendingPathComponent("Favicons"))
    let icon = NSImage(size: NSSize(width: 16, height: 16))
    loader.store(icon, for: URL(string: "https://ann.example/favicon.ico")!)
    XCTAssertEqual(loader.memorySummary.entries, 1)
    loader.forgetAll()
    XCTAssertEqual(loader.memorySummary.entries, 0, "no icon of the last data in memory")
    XCTAssertNil(loader.diskCache, "nor its folder (the next data's is set when it opens)")
  }

  func testAStoppedBackendRunsNothingAndLetsGoOfTheApp() async throws {
    let transport = FakeDewTransport()
    let suite = "account-switch-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var profile = DewAccount.Profile(email: "ann@x.com")
    profile.userID = "ann"
    defaults.set(try JSONEncoder().encode(profile), forKey: DewAccount.profileDefaultsKey)
    let backend = DewBackend(config: DewTestConfig.config, transport: transport, tokenStore: MemoryDewTokenStore(token: "dew_ann"),
                               defaults: defaults)
    let folders = AccountDataFolders(root: directory)
    var registry = try folders.prepare()
    let data = AccountData(folders: folders, folder: try folders.folderForLaunch(nil, registry: &registry))
    XCTAssertEqual(data.place(accountID: "ann", email: "ann@x.com", token: "dew_ann"), .here)
    backend.account.accountData = data
    var toasts = 0
    backend.toast = { _, _, _, _ in toasts += 1 }
    backend.openURL = { _ in }
    backend.presentSignIn = {}
    XCTAssertTrue(backend.account.ownsOpenData, "signed in on its own data")
    backend.stop()
    XCTAssertFalse(backend.account.ownsOpenData, "a sync still running for it reads and writes nothing more")
    XCTAssertNil(backend.account.accountData, "a late check-in of this session can't place it on any data")
    XCTAssertNil(backend.toast)
    XCTAssertNil(backend.openURL)
    XCTAssertNil(backend.presentSignIn)
    XCTAssertNil(backend.sync)
    XCTAssertEqual(toasts, 0)
  }

  func testTheEngineClosesEveryPageAndOpensTheNextAccountsProfiles() async throws {
    let engine = MockBrowserEngine()
    let shared = engine.createBrowser(BrowserConfig(initialURL: URL(string: "https://ann.example")!))
    let isolated = engine.createBrowser(BrowserConfig(initialURL: URL(string: "https://work.example")!, profile: .isolated(id: "work")))
    await engine.closeAccountProfiles()
    XCTAssertTrue((shared as? MockBrowserHandle)?.isClosed == true && (isolated as? MockBrowserHandle)?.isClosed == true)
    engine.openProfiles(ofAccount: "B")
    XCTAssertEqual(engine.switchedProfiles, ["B"])
  }

  func testWorkTheLastAccountStartedNeverReachesTheEngineOnceItsDataClosed() async throws {
    let engine = MockBrowserEngine()
    let scoped = AccountScopedEngine(engine)
    let cookie = try XCTUnwrap(HTTPCookie(properties: [.domain: "ann.example", .path: "/", .name: "who", .value: "ann"]))
    let page = scoped.createBrowser(BrowserConfig(initialURL: URL(string: "https://ann.example")!))
    XCTAssertEqual(engine.browsers.count, 1)
    scoped.close()
    let nextCookie = CookieRecord(domain: "next.example", name: "session", path: "/", value: "next")
    _ = await engine.importCookies([nextCookie], profile: .shared)
    // A sync tick or import still running for the last account: nothing written, nothing read, no page made.
    let wrote = await scoped.setCookies([cookie], profile: .shared)
    let read = await scoped.allCookies(profile: .shared)
    let clearedCookies = await scoped.clearCookies(profile: .shared)
    let clearedData = await scoped.clearWebsiteData(profile: .shared)
    let stillStored = await engine.allCookies(profile: .shared)
    let late = scoped.createBrowser(BrowserConfig(initialURL: URL(string: "https://ann.example/late")!))
    scoped.setContentSetting(.camera, origin: URL(string: "https://ann.example")!, value: .allow, profile: .shared)
    XCTAssertEqual(wrote, 0)
    XCTAssertTrue(read.isEmpty)
    XCTAssertFalse(clearedCookies)
    XCTAssertEqual(clearedData, .failed)
    XCTAssertEqual(stillStored, [nextCookie], "a clear started after the switch can't touch the next account's cookies")
    XCTAssertTrue(late is ClosedBrowserHandle, "a page asked for is closed, never made")
    XCTAssertEqual(engine.browsers.count, 1, "the engine made no page for it")
    XCTAssertEqual(engine.contentSetting(.camera, origin: URL(string: "https://ann.example")!, profile: .shared), .default)
    XCTAssertEqual(scoped.refusedCalls, 6)
    XCTAssertTrue(scoped.underlying === engine)
    _ = page
  }

  func testAnEnableLoopStillRunningForTheLastAccountStopsAtTheSwitch() async throws {
    let engine = MockBrowserEngine()
    let real = try XCTUnwrap(engine.extensions as? MockExtensionsController)
    let scoped = AccountScopedEngine(engine)
    let id = try XCTUnwrap(real.installed.first?.id)
    let before = try XCTUnwrap(real.installed.first?.isEnabled)
    // The hidden extensions page (developer mode's report) and the engine's extension processes (Task Manager's names
    // and restarts) answer the open account.
    real.managementPageAnswer = "[]"
    let asked = try await scoped.extensions.evaluateInManagementPage("names")
    XCTAssertEqual(asked, "[]")
    XCTAssertEqual(real.managementPageScripts, ["names"])
    real.processes = [ExtensionProcess(clientID: 9, extensionID: id, name: "Reader")]
    real.stopped = [.shared: [id]]
    XCTAssertEqual(scoped.extensions.extensionProcesses()?.map(\.clientID), [9])
    scoped.extensions.onChange = {}
    try await scoped.extensions.setEnabled(id, enabled: !before)
    XCTAssertEqual(real.installed.first?.isEnabled, !before, "while open: the account's own choice")
    XCTAssertNotNil(real.onChange)
    scoped.close()
    XCTAssertNil(real.onChange, "its hooks into the app go (the next account's system sets its own)")
    do {
      try await scoped.extensions.setEnabled(id, enabled: before)
      XCTFail("the rest of the loop reached the next account's profile")
    } catch is AccountDataClosedError {}
    do {
      _ = try await scoped.extensions.evaluateInManagementPage("names")
      XCTFail("the next account's extensions page answered the last account")
    } catch is AccountDataClosedError {}
    XCTAssertEqual(real.managementPageScripts, ["names"], "never asked once closed")
    XCTAssertNil(scoped.extensions.extensionProcesses(), "the last account's processes aren't named once closed")
    let reloaded = await scoped.extensions.reloadIfStopped(id, profile: .shared)
    XCTAssertFalse(reloaded)
    XCTAssertTrue(real.reloads.isEmpty, "nothing reloaded in the next account's profile")
    XCTAssertEqual(real.installed.first?.isEnabled, !before, "unchanged")
    XCTAssertTrue(scoped.extensions.installed.isEmpty)
  }

  // MARK: Downloads in progress (logging out mentions them)

  func testLogOutSaysTheDownloadsInProgressWillStopOnlyWhenThereAreAny() {
    let none = AlertCatalog.logOut(activeDownloads: 0, logOut: {}, cancel: {})
    XCTAssertEqual(none.message, "You won't lose your workspaces and pages. Log back in at any time.", "unchanged with none")
    let one = AlertCatalog.logOut(activeDownloads: 1, logOut: {}, cancel: {})
    XCTAssertEqual(one.message, "You won't lose your workspaces and pages. Log back in at any time.\n\nThe download in progress will stop.")
    let three = AlertCatalog.logOut(activeDownloads: 3, logOut: {}, cancel: {})
    XCTAssertTrue(three.message.hasSuffix("The 3 downloads in progress will stop."))
  }

  func testLogOutsButtonsRunWhatTheyAreGiven() {
    var loggedOut = 0, cancelled = 0
    let operation = AlertCatalog.logOut(activeDownloads: 2, logOut: { loggedOut += 1 }, cancel: { cancelled += 1 })
    XCTAssertEqual(operation.buttons.map(\.title), ["Log out", "Cancel"])
    operation.buttons[0].action()
    operation.buttons[1].action()
    XCTAssertEqual(loggedOut, 1)
    XCTAssertEqual(cancelled, 1)
  }

  func testASignInSwitchesOnlyWhenItOpensOtherData() throws {
    let folders = AccountDataFolders(root: directory)
    func open(_ session: AccountDataFolders.StoredSession?) throws -> AccountData {
      var registry = try folders.prepare()
      return AccountData(folders: folders, folder: try folders.folderForLaunch(session, registry: &registry))
    }
    // Signed out on a fresh Mac: any account takes this folder, no switch.
    let fresh = try open(nil)
    XCTAssertFalse(fresh.signInOpensOtherData(email: "ann@x.com"))
    XCTAssertEqual(fresh.place(accountID: "ann", email: "ann@x.com", token: "dew_ann"), .here)
    // Ann's data is open: Ann again stays, anyone else switches.
    XCTAssertFalse(fresh.signInOpensOtherData(email: "ANN@x.com"))
    XCTAssertTrue(fresh.signInOpensOtherData(email: "bob@x.com"))
    // Signed out on a folder no account has, with Ann's folder elsewhere: Ann switches to it, a new address doesn't.
    fresh.signedOut(byUser: true)
    let none = try open(nil)
    XCTAssertNil(none.ownerID)
    XCTAssertTrue(none.signInOpensOtherData(email: "ann@x.com"))
    XCTAssertFalse(none.signInOpensOtherData(email: "carol@x.com"))
  }
}
