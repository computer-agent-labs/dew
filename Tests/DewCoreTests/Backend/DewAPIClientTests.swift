import XCTest
@testable import DewCore

/// Dew's wire format: `Authorization: Bearer`, the device headers on every request, JSON bodies,
/// 2xx success, `{"error": {"code", "message"}}` errors whose message is shown as it is.
final class DewAPIClientTests: XCTestCase {
  private func client(_ transport: FakeDewTransport) -> DewAPIClient { DewAPIClient(config: DewTestConfig.config, transport: transport) }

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

  func testSignInEndpoints() async throws {
    let t = FakeDewTransport()
    let signIn: [String: Any] = ["token": "dew_new", "user": DewTestConfig.user(), "isNew": true]
    t.set("POST", "/v1/auth/email/start", .json(["sent": true, "expiresIn": 600], status: 202))
    t.set("POST", "/v1/auth/email/verify", .json(signIn))
    t.set("POST", "/v1/auth/email/link-info", .json(["email": "a@b.com"]))
    t.set("POST", "/v1/auth/apple", .json(signIn))
    t.set("POST", "/v1/auth/google", .json(signIn))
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
    _ = try await c.signInWithGoogle(idToken: "g.h.i", nonce: "m")
    try await c.logOut(token: "dew_old")

    XCTAssertEqual(t.requests("POST", "/v1/auth/email/start").first?.jsonBody as? [String: String], ["email": "a@b.com"])
    let verifies = t.requests("POST", "/v1/auth/email/verify").map { $0.jsonBody as? [String: String] }
    XCTAssertEqual(verifies, [["email": "a@b.com", "code": "123456"], ["linkToken": "LINKTOKEN"]])
    XCTAssertEqual(t.requests("POST", "/v1/auth/email/link-info").first?.jsonBody as? [String: String], ["linkToken": "LINKTOKEN"])
    XCTAssertEqual(t.requests("POST", "/v1/auth/apple").first?.jsonBody as? [String: String], ["idToken": "a.b.c", "nonce": "n"],
                   "nil keys are left out")
    XCTAssertEqual(t.requests("POST", "/v1/auth/google").first?.jsonBody as? [String: String], ["idToken": "g.h.i", "nonce": "m"])
    for path in ["/v1/auth/email/start", "/v1/auth/email/verify", "/v1/auth/apple", "/v1/auth/google"] {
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

  // MARK: Dew Agent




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
    XCTAssertNil(DewMagicLink.parse(URL(string: "sigmaos://USER/TOKEN")!, apiBase: api), "SigmaOS's deep links are gone")
    XCTAssertNil(DewMagicLink.parse(URL(string: "https://api.backend.example/magic-login/U/\(token)")!, apiBase: api), "the old backend's links are gone")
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

final class SigmaOSAppTests: XCTestCase {
  func testInstalledWhenItsContainerIsThere() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("legacy-home-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: home) }
    let url = SigmaOSApp.preferencesURL(bundleID: "com.sigmaos.sigmaos.macos", home: home)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    XCTAssertTrue(SigmaOSApp.isInstalled(home: home), "its container is there")
    XCTAssertFalse(SigmaOSApp.isInstalled(home: home.appendingPathComponent("nobody")))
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
