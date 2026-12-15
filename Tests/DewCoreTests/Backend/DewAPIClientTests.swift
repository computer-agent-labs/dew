import Security
import XCTest
@testable import DewCore

/// Dew's wire format: `Authorization: Bearer`, the device headers on every request, JSON bodies,
/// 2xx success, `{"error": {"code", "message"}}` errors whose message is shown as it is.
final class DewAPIClientTests: XCTestCase {
  func client(_ transport: FakeDewTransport) -> DewAPIClient { DewAPIClient(config: DewTestConfig.config, transport: transport) }

  func testBearerTokenOnARequest() async throws {
    let t = FakeDewTransport()
    t.set("GET", "/v1/me", .json(DewTestConfig.me()))
    _ = try await client(t).me(token: "dew_tok")
    let r = try XCTUnwrap(t.requests.first)
    XCTAssertEqual(r.url?.absoluteString, "https://api.example.test/v1/me")
    XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer dew_tok")
    XCTAssertNil(r.value(forHTTPHeaderField: "Content-Type"), "no body, no content type")
    XCTAssertNil(r.httpBody)
  }

  /// An old server's `sync` (the cloud session's head) still comes with it: left unread, the rest decodes.
  func testCheckInDecodesTheAccountAndDewAgentUse() async throws {
    let t = FakeDewTransport()
    t.set("GET", "/v1/me", .json(DewTestConfig.me(user: DewTestConfig.user(providers: ["google", "email", "weird"], picture: "https://p.example/a.png", marks: ["hasSecondMac": true]),
                                                    head: DewTestConfig.head(version: 3), used: 0.25)))
    let checkIn = try await client(t).me(token: "t")
    XCTAssertEqual(checkIn.user.id, "u_1")
    XCTAssertEqual(checkIn.user.providers, [.google, .email], "unknown providers are dropped")
    XCTAssertEqual(checkIn.user.pictureURL?.absoluteString, "https://p.example/a.png")
    XCTAssertEqual(checkIn.user.accountMarks, ["hasSecondMac": true], "a yes/no the app has no field for is kept by its key")
    XCTAssertEqual(checkIn.user.createdAt, Date(timeIntervalSince1970: 1_790_000_000))
    XCTAssertEqual(checkIn.ai, DewAgentUsage(requests: 0, used: 0.25))
    t.set("GET", "/v1/me", .json(DewTestConfig.me(user: DewTestConfig.user(picture: ""))))
    let noPicture = try await client(t).me(token: "t")
    XCTAssertNil(noPicture.user.pictureURL, "an empty picture is none")
  }

  func testSignInEndpoints() async throws {
    let t = FakeDewTransport()
    let signIn: [String: Any] = ["token": "dew_new", "user": DewTestConfig.user(), "isNew": true]
    t.set("POST", "/v1/auth/email/start", .json(["sent": true, "expiresIn": 600], status: 202))
    t.set("POST", "/v1/auth/email/verify", .json(signIn))
    t.set("POST", "/v1/auth/email/link-info", .json(["email": "a@b.com"]))
    t.set("POST", "/v1/auth/apple", .json(signIn))
    t.set("POST", "/v1/auth/google/code", .json(signIn))
    t.set("POST", "/v1/auth/logout", Response204.value)
    let c = client(t)
    try await c.startEmailSignIn(email: "a@b.com")
    let byCode = try await c.verifyEmail("a@b.com", code: "123456")
    XCTAssertEqual(byCode.token, "dew_new")
    XCTAssertTrue(byCode.isNew)
    let link = DewMagicLink(token: "LINKTOKEN")
    _ = try await c.verifyEmailLink(link)
    let email = try await c.emailLinkInfo(link)
    XCTAssertEqual(email, "a@b.com")
    _ = try await c.signInWithApple(idToken: "a.b.c", nonce: "n", name: nil)
    _ = try await c.signInWithGoogle(GoogleSignIn.Grant(code: "g-code", verifier: "v", nonce: "m"))
    try await c.logOut(token: "dew_old")

    XCTAssertEqual(t.requests("POST", "/v1/auth/email/start").first?.jsonBody as? [String: String], ["email": "a@b.com"])
    let verifies = t.requests("POST", "/v1/auth/email/verify").map { $0.jsonBody as? [String: String] }
    XCTAssertEqual(verifies, [["email": "a@b.com", "code": "123456"], ["linkToken": "LINKTOKEN"]])
    XCTAssertEqual(t.requests("POST", "/v1/auth/email/link-info").first?.jsonBody as? [String: String], ["linkToken": "LINKTOKEN"])
    XCTAssertEqual(t.requests("POST", "/v1/auth/apple").first?.jsonBody as? [String: String], ["idToken": "a.b.c", "nonce": "n"],
                   "nil keys are left out")
    XCTAssertEqual(t.requests("POST", "/v1/auth/google/code").first?.jsonBody as? [String: String], ["code": "g-code", "codeVerifier": "v", "nonce": "m"])
    for path in ["/v1/auth/email/start", "/v1/auth/email/verify", "/v1/auth/apple", "/v1/auth/google/code"] {
      let r = try XCTUnwrap(t.requests("POST", path).first)
      XCTAssertNil(r.value(forHTTPHeaderField: "Authorization"), path)
      XCTAssertEqual(r.value(forHTTPHeaderField: "Content-Type"), "application/json", path)
    }
    XCTAssertEqual(t.requests("POST", "/v1/auth/logout").first?.value(forHTTPHeaderField: "Authorization"), "Bearer dew_old")
  }

  func testErrorsCarryTheServersMessageAsItIs() async throws {
    let t = FakeDewTransport()
    t.set("GET", "/v1/me", .json(["error": ["code": "unauthorized", "message": "Sign in again."]], status: 401))
    do {
      _ = try await client(t).me(token: "x")
      XCTFail("expected an error")
    } catch let error as DewAPIError {
      XCTAssertEqual(error, .http(status: 401, message: "Sign in again."))
      XCTAssertTrue(error.isUnauthorized)
      XCTAssertEqual(error.errorDescription, "Sign in again.", "the server's words, for people")
    }
    t.set("GET", "/v1/me", .text("<!DOCTYPE html><html>Bad gateway</html>", status: 502))
    do { _ = try await client(t).me(token: "x"); XCTFail() } catch let error as DewAPIError {
      XCTAssertEqual(error, .http(status: 502, message: nil), "HTML error pages aren't shown")
      XCTAssertEqual(error.errorDescription, "Dew answered with an error (502).")
    }
    t.set("POST", "/v1/auth/email/start", .json(["sent": true], status: 202))
    try await client(t).startEmailSignIn(email: "a@b.com")  // any 2xx is success
  }

  func testProfileUpdates() async throws {
    let t = FakeDewTransport()
    t.set("PATCH", "/v1/me", .json(["user": DewTestConfig.user(name: "Ada")]))
    let c = client(t)
    let renamed = try await c.updateProfile(name: "Ada", token: "t")
    XCTAssertEqual(renamed.name, "Ada")
    _ = try await c.updateProfile(pictureURL: URL(string: "https://p.example/x.png"), token: "t")
    XCTAssertEqual(t.requests("PATCH", "/v1/me").map { $0.jsonBody as? [String: String] }, [["name": "Ada"], ["pictureUrl": "https://p.example/x.png"]])
  }

  // MARK: Sync

}

/// A bodiless 204.
enum Response204 {
  static let value = FakeDewTransport.Response(status: 204, body: Data())
}

final class DewMagicLinkTests: XCTestCase {
  let api = URL(string: "https://api.dewbrowser.com")!
  let token = "QSBzYW1wbGUgdG9rZW4gZm9yIHRoZSBsaW5rIHRlc3Rz"

  func testParsesTheEmailLink() {
    XCTAssertEqual(DewMagicLink.parse(URL(string: "https://api.dewbrowser.com/auth/link#\(token)")!, apiBase: api), DewMagicLink(token: token))
  }

  func testRejectsOtherLinks() {
    XCTAssertNil(DewMagicLink.parse(URL(string: "https://evil.example/auth/link#\(token)")!, apiBase: api), "another host")
    XCTAssertNil(DewMagicLink.parse(URL(string: "https://api.dewbrowser.com/auth/other#\(token)")!, apiBase: api), "another path")
    XCTAssertNil(DewMagicLink.parse(URL(string: "https://api.dewbrowser.com/auth/link")!, apiBase: api), "no token")
    XCTAssertNil(DewMagicLink.parse(URL(string: "https://api.dewbrowser.com/auth/link#short")!, apiBase: api), "too short")
    XCTAssertNil(DewMagicLink.parse(URL(string: "https://api.dewbrowser.com/auth/link#\(token)%3Cscript%3E")!, apiBase: api), "not a token")
  }

  func testMockBasesWithAPathPrefixAndPort() {
    let mock = URL(string: "http://127.0.0.1:5000/mock-api")!
    XCTAssertEqual(DewMagicLink.parse(URL(string: "http://127.0.0.1:5000/mock-api/auth/link#\(token)")!, apiBase: mock), DewMagicLink(token: token))
    XCTAssertNil(DewMagicLink.parse(URL(string: "http://127.0.0.1:6000/mock-api/auth/link#\(token)")!, apiBase: mock), "other port")
    XCTAssertNil(DewMagicLink.parse(URL(string: "http://127.0.0.1:5000/auth/link#\(token)")!, apiBase: mock), "outside the mount")
  }

  func testPastedText() {
    XCTAssertEqual(DewMagicLink.parse(text: "  <https://api.dewbrowser.com/auth/link#\(token)>\n", apiBase: api), DewMagicLink(token: token))
    XCTAssertNil(DewMagicLink.parse(text: "not a link", apiBase: api))
  }
}

final class DewOwnLinkTests: XCTestCase {
  let api = URL(string: "https://api.dewbrowser.com")!

  func own(_ address: String, apiBase: URL? = URL(string: "https://api.dewbrowser.com")!) -> DewOwnLink? {
    DewOwnLink.parse(URL(string: address)!, apiBase: apiBase)
  }

  func testReportLinks() {
    XCTAssertEqual(own("https://api.dewbrowser.com/reports/DEW-7K2M"), .report(code: "DEW-7K2M"), "the https link")
    XCTAssertEqual(own("https://api.dewbrowser.com/reports/dew-7k2m"), .report(code: "DEW-7K2M"), "any case")
    XCTAssertEqual(own("https://api.dewbrowser.com/reports/I234"), .report(code: "DEW-1234"), "without DEW-, I read as 1 as the server does")
    XCTAssertEqual(own("dew://report/DEW-7K2M"), .report(code: "DEW-7K2M"), "the page's Open in Dew")
    XCTAssertEqual(own("dew://report/DEW-7K2M", apiBase: nil), .report(code: "DEW-7K2M"), "with no server configured")
    XCTAssertEqual(own("http://127.0.0.1:5000/mock-api/reports/DEW-7K2M", apiBase: URL(string: "http://127.0.0.1:5000/mock-api")!),
                   .report(code: "DEW-7K2M"), "the mock, under its path")
  }

  func testNotReportLinks() {
    XCTAssertNil(own("https://evil.example/reports/DEW-7K2M"), "another host")
    XCTAssertNil(own("https://api.dewbrowser.com/reports/DEW-7K2M/messages"), "a longer path")
    XCTAssertNil(own("https://api.dewbrowser.com/reports/DEW-7K2"), "not a code")
    XCTAssertNil(own("https://api.dewbrowser.com/reports/DEW-7K2U"), "U isn't in a code's alphabet")
    XCTAssertNil(own("https://api.dewbrowser.com/reports/"), "no code")
    XCTAssertNil(own("https://api.dewbrowser.com/reports/DEW-7K2M", apiBase: nil), "no server configured")
    XCTAssertNil(own("dew://report/DEW-7K2M/more"), "a longer dew:// path")
  }

  /// From another app, only the `dew://` addresses Dew answers: its own pages aren't one of Dew's links.
  func testOtherDewAddressesArentOwnLinks() {
    XCTAssertNil(own("dew://extensions"))
    XCTAssertNil(own("dew://settings/report/DEW-7K2M"))
    XCTAssertNil(own("dew://reports/DEW-7K2M"), "report, not reports")
  }

  func testSignInLinksStillOwn() {
    let token = "QSBzYW1wbGUgdG9rZW4gZm9yIHRoZSBsaW5rIHRlc3Rz"
    XCTAssertEqual(own("https://api.dewbrowser.com/auth/link#\(token)"), .signIn(DewMagicLink(token: token)))
    XCTAssertTrue(DewOwnLink.isOwn(URL(string: "https://api.dewbrowser.com/auth/link#\(token)")!, apiBase: api))
    XCTAssertFalse(DewOwnLink.isOwn(URL(string: "https://api.dewbrowser.com/v1/tickets")!, apiBase: api))
  }
}

final class DewTokenStoreTests: XCTestCase {
  func testFileStoreRoundTripAndPermissions() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("tok-\(UUID().uuidString)/dew-account.token")
    let store = FileDewTokenStore(url: url)
    XCTAssertNil(store.load())
    try store.save("abc")
    XCTAssertEqual(store.load(), "abc")
    let perms = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    XCTAssertEqual(perms, 0o600)
    store.delete()
    XCTAssertNil(store.load())
  }

  private static let profileKey = "com.dewbrowser.macos"

  /// A generic-password item as another build left it, straight into the Keychain (`login`: the login keychain).
  private func seed(_ keychain: FakeKeychain, _ token: String, login: Bool = true, account: String = profileKey) {
    keychain.seed([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: KeychainDewTokenStore.service,
                   kSecAttrAccount as String: account, kSecValueData as String: Data(token.utf8)], login: login)
  }

  private func tokenItems(_ keychain: FakeKeychain) -> [(account: String, token: String, login: Bool)] {
    keychain.items.map {
      ($0.attributes[kSecAttrAccount as String] as? String ?? "",
       String(data: $0.attributes[kSecValueData as String] as? Data ?? Data(), encoding: .utf8) ?? "", $0.login)
    }.sorted { $0.account < $1.account }
  }

  /// A Mac at 0.0.42: the login keychain's item is another copy of Dew's (readable, not deletable), and the
  /// store answered every save with -25299, so no sign-in could be kept.
  func testAnotherAppsItemNeverBlocksASave() throws {
    let keychain = FakeKeychain()
    keychain.entitled = false
    keychain.foreignAccounts = [Self.profileKey]
    seed(keychain, "older-token")
    let store = KeychainDewTokenStore(profileKey: Self.profileKey, keychain: keychain)
    XCTAssertEqual(store.load(), "older-token", "still read (the account treats it as signed out)")

    try store.save("dew_first")
    XCTAssertEqual(store.load(), "dew_first")
    XCTAssertEqual(KeychainDewTokenStore(profileKey: Self.profileKey, keychain: keychain).load(), "dew_first", "after a relaunch")
    try store.save("dew_second")
    XCTAssertEqual(KeychainDewTokenStore(profileKey: Self.profileKey, keychain: keychain).load(), "dew_second")
    XCTAssertEqual(tokenItems(keychain).map(\.token), ["older-token", "dew_second"],
                   "the other app's item is left as it is; Dew's own sits next to it")

    store.delete()
    XCTAssertNil(store.load())
    XCTAssertNil(KeychainDewTokenStore(profileKey: Self.profileKey, keychain: keychain).load(),
                 "a Log out sticks: the next launch doesn't find the other app's token again")
    try store.save("dew_again")
    XCTAssertEqual(KeychainDewTokenStore(profileKey: Self.profileKey, keychain: keychain).load(), "dew_again", "signing in again works")
  }

  /// Neither item can be removed (Dew moved since it wrote its own): Dew's own is updated in place, the last resort.
  func testWhenNeitherItemCanBeRemovedDewsOwnIsUpdatedInPlace() throws {
    let keychain = FakeKeychain()
    keychain.entitled = false
    let own = Self.profileKey + ".dew"
    keychain.foreignAccounts = [Self.profileKey, own]
    seed(keychain, "older-token")
    seed(keychain, "dew_old", account: own)
    let store = KeychainDewTokenStore(profileKey: Self.profileKey, keychain: keychain)
    XCTAssertEqual(store.load(), "dew_old")

    try store.save("dew_new")
    XCTAssertEqual(KeychainDewTokenStore(profileKey: Self.profileKey, keychain: keychain).load(), "dew_new")
    XCTAssertEqual(tokenItems(keychain).map(\.token), ["older-token", "dew_new"], "updated in place, nothing added")

    store.delete()
    XCTAssertNil(KeychainDewTokenStore(profileKey: Self.profileKey, keychain: keychain).load(), "a Log out still sticks")
    XCTAssertEqual(tokenItems(keychain).map(\.token), ["older-token", KeychainDewTokenStore.signedOut])
  }

  /// Dew's own item at the profile's key is replaced, and nothing else is written.
  func testItsOwnItemIsReplaced() throws {
    let keychain = FakeKeychain()
    keychain.entitled = false
    seed(keychain, "older-token")
    let store = KeychainDewTokenStore(profileKey: Self.profileKey, keychain: keychain)
    XCTAssertEqual(store.load(), "older-token", "an earlier build's token, written by this app")
    try store.save("dew_a")
    try store.save("dew_b")
    XCTAssertEqual(tokenItems(keychain).map(\.account), [Self.profileKey])
    XCTAssertEqual(store.load(), "dew_b")
    store.delete()
    XCTAssertTrue(keychain.items.isEmpty, "no signed-out mark when everything could be removed")
    XCTAssertNil(store.load())
  }

  /// Without a keychain entitlement (shipped Dew) the store never asks the data-protection keychain: it would answer a
  /// read "not found", not "missing entitlement".
  func testAnUnentitledBuildUsesTheLoginKeychainFromLaunch() throws {
    let keychain = FakeKeychain()
    keychain.entitled = false
    let store = KeychainDewTokenStore(profileKey: Self.profileKey, keychain: keychain)
    XCTAssertNil(store.load())
    try store.save("dew_x")
    XCTAssertEqual(tokenItems(keychain).map(\.login), [true])
    XCTAssertEqual(KeychainDewTokenStore(profileKey: Self.profileKey, keychain: keychain).load(), "dew_x")
    XCTAssertEqual(keychain.dataProtectionCalls, 0)
  }

  /// The entitlement check wrong: the first write's -34018 still moves the store to the login keychain.
  func testAMissingEntitlementOnAWriteMovesToTheLoginKeychain() throws {
    let keychain = FakeKeychain()
    keychain.entitled = false
    keychain.reportedEntitlement = true
    let store = KeychainDewTokenStore(profileKey: Self.profileKey, keychain: keychain)
    try store.save("dew_x")
    XCTAssertEqual(tokenItems(keychain).map(\.login), [true])
    XCTAssertEqual(store.load(), "dew_x")
  }

  /// With an entitlement, the data-protection keychain is Dew's, and the login keychain's item from before (an earlier
  /// build's token) is still read until a session replaces it; a Log out removes both.
  func testAnEntitledBuildStillReadsTheLoginKeychainsToken() throws {
    let keychain = FakeKeychain()
    seed(keychain, "older-token")
    let store = KeychainDewTokenStore(profileKey: Self.profileKey, keychain: keychain)
    XCTAssertEqual(store.load(), "older-token")
    try store.save("dew_x")
    XCTAssertEqual(store.load(), "dew_x")
    XCTAssertTrue(tokenItems(keychain).contains { $0.token == "dew_x" && !$0.login })
    store.delete()
    XCTAssertNil(store.load())
    XCTAssertTrue(keychain.items.isEmpty)
  }

  /// A seal's token (`ownKeychainOnly`) is Dew's own keychain's alone: a login-keychain item of the same name, which any
  /// program could add, is never read, so the seal it would forge doesn't hold.
  func testASealsTokenIsReadOnlyFromDewsOwnKeychain() throws {
    let keychain = FakeKeychain()
    seed(keychain, "forged", account: Self.profileKey + ".seal")
    let store = KeychainDewTokenStore(profileKey: Self.profileKey + ".seal", keychain: keychain, ownKeychainOnly: true)
    XCTAssertNil(store.load(), "a login-keychain item isn't the seal's token")
    try store.save("sealed")
    XCTAssertEqual(store.load(), "sealed")
    XCTAssertTrue(tokenItems(keychain).contains { $0.token == "sealed" && !$0.login })
    store.delete()
    XCTAssertNil(store.load(), "turned off, the login item still doesn't stand in")
  }
}

final class DeviceIDTests: XCTestCase {
  func testTheDeviceIDIsBoundToTheMacAndTheProfile() {
    let id = DewBackendConfig.deviceID(profileID: "P", machineID: "MAC-A")
    XCTAssertEqual(id, DewBackendConfig.deviceID(profileID: "P", machineID: "MAC-A"), "stable")
    XCTAssertEqual(id.count, 32)
    XCTAssertNotEqual(id, DewBackendConfig.deviceID(profileID: "P", machineID: "MAC-B"), "the same profile copied to another Mac")
    XCTAssertNotEqual(id, DewBackendConfig.deviceID(profileID: "Q", machineID: "MAC-A"), "another profile on this Mac")
    XCTAssertNotNil(DewBackendConfig.machineID(), "this Mac's hardware UUID")
  }
}
