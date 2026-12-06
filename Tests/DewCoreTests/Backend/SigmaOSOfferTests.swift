import XCTest
@testable import DewCore

/// "Bring over your SigmaOS data?": when it's offered, and which SigmaOS rows setup lists.
@MainActor
final class SigmaOSOfferTests: XCTestCase {
  private var transport: FakeDewTransport!
  var defaults: UserDefaults!
  private var suite: String!

  override func setUp() async throws {
    transport = FakeDewTransport()
    suite = "sigmaos-offer-tests-\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: suite)
  }

  override func tearDown() async throws {
    defaults.removePersistentDomain(forName: suite)
  }

  /// Signed in to `ann@x.com` (with the account's `marks` from the server), with SigmaOS on this Mac unless `installed`
  /// is false.
  func backend(signedIn: Bool = true, marks: [String: Bool] = [:], installed: Bool = true, dataImported: Bool = false) async -> DewBackend {
    let user = DewTestConfig.user(email: "ann@x.com", name: "Ann", marks: marks)
    transport.set("POST", "/v1/auth/email/verify", .json(["token": "dew_session", "user": user, "isNew": false]))
    transport.set("POST", "/v1/auth/email/start", Response204.value)
    transport.set("GET", "/v1/me", .json(DewTestConfig.me(user: user)))
    let b = DewBackend(config: DewTestConfig.config, transport: transport, tokenStore: MemoryDewTokenStore(), defaults: defaults)
    b.sigmaOSInstalled = { installed }
    b.sigmaOSDataImported = { dataImported }
    if signedIn {
      await b.account.signIn(email: "ann@x.com")
      await b.account.submitCode("123456")
    }
    return b
  }

  func testOfferedOnceWhenSigmaOSIsHereAndSomethingIsLeft() async {
    let b = await backend()
    XCTAssertTrue(SigmaOSOffer.shouldOffer(b, defaults: defaults))
    SigmaOSOffer.markShown(defaults: defaults)
    XCTAssertFalse(SigmaOSOffer.shouldOffer(b, defaults: defaults), "once per profile")
    XCTAssertTrue(SigmaOSOffer.hasSomethingToBringOver(b), "Settings › Account still has it")
  }

  /// Setup's import step listed SigmaOS here: they chose there, so this Mac's data isn't offered after setup, though
  /// Settings › Account keeps it.
  func testAfterASetupThatListedSigmaOSItIsntOffered() async {
    let b = await backend()
    SigmaOSOffer.markListedInSetup(defaults: defaults)
    XCTAssertFalse(SigmaOSOffer.shouldOffer(b, defaults: defaults))
    XCTAssertTrue(SigmaOSOffer.hasSomethingToBringOver(b), "Settings › Account still has it")
  }

  /// A dev copy or test run (`LaunchOptions.offersSigmaOSData` off): no question, no Settings row, though SigmaOS is
  /// here with everything left.
  func testNotOfferedInADevCopy() async {
    let b = await backend()
    b.offersSigmaOSData = false
    XCTAssertFalse(SigmaOSOffer.shouldOffer(b, defaults: defaults))
    XCTAssertFalse(SigmaOSOffer.hasSomethingToBringOver(b), "nor in Settings › Account")
    b.offersSigmaOSData = true
    XCTAssertTrue(SigmaOSOffer.shouldOffer(b, defaults: defaults), "--sigmaos-offer brings it back")
  }

  func testNotOfferedWithoutSigmaOSOrWithNothingLeft() async {
    let notInstalled = await backend(installed: false)
    XCTAssertFalse(SigmaOSOffer.shouldOffer(notInstalled, defaults: defaults))
    XCTAssertFalse(SigmaOSOffer.hasSomethingToBringOver(notInstalled))
    // This Mac's data brought over: only the account's half is left, where Dew's own build has one (its test of that
    // half is with the private side's).
    let dataDone = await backend(dataImported: true)
    XCTAssertEqual(SigmaOSOffer.shouldOffer(dataDone, defaults: defaults), DewExtras.core?.sigmaOSProfileWanted(dataDone) == true)
    let signedOut = await backend(signedIn: false)
    XCTAssertFalse(SigmaOSOffer.shouldOffer(signedOut, defaults: defaults), "offered once the account is in")
  }

  func testNotOfferedWhileANewAccountIsAskedItsName() async {
    let user = DewTestConfig.user(email: "ann@x.com", name: "")
    transport.set("POST", "/v1/auth/email/verify", .json(["token": "dew_session", "user": user, "isNew": true]))
    transport.set("POST", "/v1/auth/email/start", Response204.value)
    transport.set("GET", "/v1/me", .json(DewTestConfig.me(user: user)))
    transport.set("PATCH", "/v1/me", .json(["user": DewTestConfig.user(email: "ann@x.com", name: "Ann")]))
    let b = DewBackend(config: DewTestConfig.config, transport: transport, tokenStore: MemoryDewTokenStore(), defaults: defaults)
    b.sigmaOSInstalled = { true }
    var settled = 0
    b.account.onSignInSettled = { settled += 1 }
    await b.account.signIn(email: "ann@x.com")
    await b.account.submitCode("123456")
    XCTAssertEqual(b.account.signInStep, .askForName)
    XCTAssertFalse(SigmaOSOffer.shouldOffer(b, defaults: defaults))
    await b.account.continueSignIn(name: "Ann")
    XCTAssertEqual(settled, 1, "the app offers then")
    XCTAssertTrue(SigmaOSOffer.shouldOffer(b, defaults: defaults))
  }

  // MARK: "Bring it over", this Mac's data

  // Signed out, so only this Mac's data comes over in either build (Dew's own adds the account's half while signed in).

  func testBringItOverBringsThisMacsDataOnceThenItsPasswords() async {
    let b = await backend(signedIn: false)
    var steps: [String] = []
    b.importSigmaOSData = { steps.append("data") }
    b.importSigmaOSPasswords = { steps.append("passwords") }
    await b.bringOverSigmaOS()
    XCTAssertEqual(steps, ["data", "passwords"])

    let done = await backend(signedIn: false, dataImported: true)
    done.importSigmaOSData = { steps.append("data again") }
    done.importSigmaOSPasswords = { steps.append("passwords again") }
    await done.bringOverSigmaOS()
    XCTAssertEqual(steps, ["data", "passwords", "passwords again"], "the data isn't brought twice; its passwords can still come")

    let gone = await backend(signedIn: false, installed: false)
    gone.importSigmaOSData = { steps.append("data without SigmaOS") }
    await gone.bringOverSigmaOS()
    XCTAssertEqual(steps.count, 3, "without SigmaOS here, nothing")
  }

  /// macOS 27 keeps SigmaOS's container from Dew: "Bring it over" asks for it before the data import reads it.
  func testBringItOverAsksForSigmaOSsFolderFirst() async {
    let b = await backend(signedIn: false)
    var steps: [String] = []
    b.allowReadingSigmaOS = { steps.append("allow"); return true }
    b.importSigmaOSData = { steps.append("data") }
    await b.bringOverSigmaOS()
    XCTAssertEqual(steps, ["allow", "data"])
  }

  func testClosingSigmaOSsFolderPanelBringsNothingAndSaysNothingWrong() async {
    let b = await backend(signedIn: false)
    var steps: [String] = []
    var toasts: [String] = []
    b.toast = { title, _, _, _ in toasts.append(title) }
    b.allowReadingSigmaOS = { false }
    b.importSigmaOSData = { steps.append("data") }
    b.importSigmaOSPasswords = { steps.append("passwords") }
    await b.bringOverSigmaOS()
    XCTAssertEqual(steps, [], "no data, no passwords")
    XCTAssertEqual(toasts, [])
  }

  func testOfferNamesSavedPasswordsOnlyWhenThereAreSome() {
    XCTAssertEqual(SigmaOSOffer.message(hasPasswords: true),
                   "Your workspaces, pages, history, signed-in sites and saved passwords from SigmaOS on this Mac.")
    XCTAssertEqual(SigmaOSOffer.message(hasPasswords: false),
                   "Your workspaces, pages, history and signed-in sites from SigmaOS on this Mac.")
  }

  /// Which SigmaOS rows setup lists (`SigmaOSSources`): this Mac's SigmaOS alone for most, the account in its place when
  /// there's no store, both (newer first) on a barely-used Mac.
  func testSetupListsTheAccountOnlyWhereThisMacsSigmaOSLooksOlder() {
    let used = Date(timeIntervalSince1970: 1_793_600_000)
    let account = SigmaOSAccountListing(lastUsed: used, bringsLogins: true)
    let day: TimeInterval = 24 * 60 * 60
    typealias L = SigmaOSSources.Listing
    let rows: [(String, SigmaOSAccountListing?, Bool, Bool, Date?, L)] = [
      ("none", nil, true, true, used, L(local: true, account: false, accountFirst: false)),
      ("none, nothing here", nil, false, false, nil, L(local: false, account: false, accountFirst: false)),
      ("no SigmaOS here", account, false, false, nil, L(local: false, account: true, accountFirst: true)),
      ("app here, no store", account, true, false, nil, L(local: false, account: true, accountFirst: true)),
      ("store changed the same day", account, true, true, used.addingTimeInterval(-day / 2), L(local: true, account: false, accountFirst: false)),
      ("store changed after", account, true, true, used.addingTimeInterval(day), L(local: true, account: false, accountFirst: false)),
      ("account used 2 days later", account, true, true, used.addingTimeInterval(-2 * day), L(local: true, account: true, accountFirst: true)),
      ("store date unreadable", account, true, true, nil, L(local: true, account: true, accountFirst: false)),
      ("no last use", SigmaOSAccountListing(lastUsed: nil, bringsLogins: false), true, true, used, L(local: true, account: true, accountFirst: false)),
    ]
    for (name, account, listed, store, changed, expected) in rows {
      XCTAssertEqual(SigmaOSSources.listing(account: account, localListed: listed, localStore: store, localChanged: changed), expected, name)
    }
  }

  /// The store's date for that rule: the later of `Model.sqlite` and its write-ahead log, nil without a store.
  func testStoreLastChangedIsTheLaterOfTheStoreAndItsLog() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("sigmaos-date-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let locator = SigmaOSStoreLocator(homeDirectory: home)
    XCTAssertNil(locator.storeLastChanged(), "no store")
    let store = locator.candidateStoreURLs()[0]
    try FileManager.default.createDirectory(at: store.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data().write(to: store)
    let old = Date(timeIntervalSince1970: 1_700_000_000), new = Date(timeIntervalSince1970: 1_790_000_000)
    try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: store.path)
    XCTAssertEqual(locator.storeLastChanged(), old)
    let wal = URL(fileURLWithPath: store.path + "-wal")
    try Data().write(to: wal)
    try FileManager.default.setAttributes([.modificationDate: new], ofItemAtPath: wal.path)
    XCTAssertEqual(locator.storeLastChanged(), new)
  }
}
