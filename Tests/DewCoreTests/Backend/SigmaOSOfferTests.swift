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

  private func backend(signedIn: Bool = true, importedProfile: Bool = false, installed: Bool = true, dataImported: Bool = false) async -> DewBackend {
    let user = DewTestConfig.user(email: "ann@x.com", name: "Ann")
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

  func testOfferNamesSavedPasswordsOnlyWhenThereAreSome() {
    // Proven, nowhere named: signed-in sites always; saved passwords only with a count above 0.
    // SigmaOS on this Mac: same, named for the local Mac.
    XCTAssertEqual(SigmaOSOffer.localMessage(hasPasswords: true),
                   "Your workspaces, pages, history, signed-in sites and saved passwords from SigmaOS on this Mac.")
    XCTAssertEqual(SigmaOSOffer.localMessage(hasPasswords: false),
                   "Your workspaces, pages, history and signed-in sites from SigmaOS on this Mac.")
  }

}
