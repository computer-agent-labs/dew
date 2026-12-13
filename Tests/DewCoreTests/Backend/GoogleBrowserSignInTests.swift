import CryptoKit
import XCTest
@testable import DewCore

/// "Continue with Google" through Dew's server: the start page the browser opens, and the listener the server sends the
/// browser back to (the server tests its own side).
@MainActor
final class GoogleBrowserSignInTests: XCTestCase {
  private let config = DewBackendConfig(apiBase: URL(string: "https://api.example.test")!, deviceID: "d")

  /// Starts a sign-in and answers with the start page's address.
  private func start(_ flow: GoogleBrowserSignIn, returned: @escaping @MainActor () -> Void = {},
                     into replies: @escaping @MainActor (Result<GoogleSignIn.Grant, any Error>) -> Void) async throws -> [String: String] {
    let opened = expectation(description: "the start page opens")
    var page: URL?
    flow.start(open: { page = $0; opened.fulfill() }, returned: returned, completion: replies)
    await fulfillment(of: [opened], timeout: 5)
    let components = try XCTUnwrap(URLComponents(url: try XCTUnwrap(page), resolvingAgainstBaseURL: false))
    XCTAssertEqual(components.host, "api.example.test")
    XCTAssertEqual(components.path, "/auth/google/start")
    return Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
  }

  private func port(_ page: [String: String]) throws -> String { try XCTUnwrap(page["state"]?.split(separator: ".").first.map(String.init)) }

  private func visit(port: String, _ query: String, path: String = "/google-return") async throws -> Int {
    let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)\(path)?\(query)"))
    let (_, response) = try await URLSession.shared.data(from: url)
    return try XCTUnwrap(response as? HTTPURLResponse).statusCode
  }

  /// Visits the listener until it refuses the connection (it stops a moment after the sign-in ends), for at most 5 s.
  private func expectRefused(port: String, _ query: String) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while ContinuousClock.now < deadline {
      do { _ = try await visit(port: port, query) } catch { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("the listener should be gone")
  }

  private func sha256Hex(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }

  func testTheCodeComesBackWithTheVerifierAndNonceWhoseHashesWentToTheServer() async throws {
    let flow = GoogleBrowserSignIn(config: config)
    let answered = expectation(description: "answered")
    var result: Result<GoogleSignIn.Grant, any Error>?
    var returns = 0
    let page = try await start(flow, returned: { returns += 1 }) { result = $0; answered.fulfill() }
    let state = try XCTUnwrap(page["state"])
    XCTAssertNotNil(state.wholeMatch(of: /\d{4,5}\.[A-Za-z0-9_-]{43}/), "the form the server takes")
    XCTAssertEqual(page["code_challenge_method"], "S256")
    XCTAssertNil(page["client_id"], "the server picks Google's client")

    // What URLSearchParams on the server writes: Google's code keeps its slash.
    let status = try await visit(port: try port(page), "state=\(state)&code=4%2F0Ab_c-d")
    XCTAssertEqual(status, 200)
    await fulfillment(of: [answered], timeout: 5)

    let grant = try XCTUnwrap(result).get()
    XCTAssertEqual(grant.code, "4/0Ab_c-d")
    XCTAssertEqual(GoogleSignIn.challenge(for: grant.verifier), page["code_challenge"])
    XCTAssertEqual(sha256Hex(grant.nonce), page["nonce"])
    XCTAssertEqual(returns, 1, "the browser's answer brings Dew back")
  }

  func testRequestsWithoutTheSecretOrOnAnotherPathLeaveTheSignInWaiting() async throws {
    let flow = GoogleBrowserSignIn(config: config)
    let answered = expectation(description: "answered")
    var count = 0
    let page = try await start(flow) { _ in count += 1; answered.fulfill() }
    let state = try XCTUnwrap(page["state"]), port = try port(page)

    let wrongSecret = try await visit(port: port, "state=\(port).not-the-secret&code=evil")
    XCTAssertEqual(wrongSecret, 404)
    let applesPath = try await visit(port: port, "state=\(state)&code=c", path: "/apple-return")
    XCTAssertEqual(applesPath, 404)
    XCTAssertEqual(count, 0)

    _ = try await visit(port: port, "state=\(state)&code=c")
    await fulfillment(of: [answered], timeout: 5)
    flow.cancel()
    XCTAssertEqual(count, 1, "answers once")
  }

  func testCancellingOnGooglesPageSaysSoAndAnythingElseFails() async throws {
    // lint: spelling-ok the sign-in page's error code
    for (error, expected) in [("cancelled", "Google sign-in was canceled."), ("failed", "Google sign-in didn't finish. Try again, or continue with email.")] {
      let flow = GoogleBrowserSignIn(config: config)
      let answered = expectation(description: "answered")
      var result: Result<GoogleSignIn.Grant, any Error>?
      let page = try await start(flow) { result = $0; answered.fulfill() }
      _ = try await visit(port: try port(page), "state=\(try XCTUnwrap(page["state"]))&error=\(error)")
      await fulfillment(of: [answered], timeout: 5)
      guard case .failure(let failure) = try XCTUnwrap(result), case .invalidInput(let message)? = failure as? DewAPIError else {
        return XCTFail("expected a failure")
      }
      XCTAssertEqual(message, expected)
    }
  }

  /// Dew's own window catches the browser on its way to the listener and hands the address over.
  func testTheWindowsCaughtAddressIsTakenOnlyWhenItIsThisSignInsAnswer() async throws {
    let flow = GoogleBrowserSignIn(config: config)
    let answered = expectation(description: "answered")
    var result: Result<GoogleSignIn.Grant, any Error>?
    var returns = 0
    let page = try await start(flow, returned: { returns += 1 }) { result = $0; answered.fulfill() }
    let state = try XCTUnwrap(page["state"]), port = try port(page)
    let other = Int(port)! == 65535 ? 65534 : Int(port)! + 1
    for url in ["https://api.example.test/auth/google/return?state=\(state)&code=c", "http://127.0.0.1:\(other)/google-return?state=\(state)&code=c",
                "http://localhost:\(port)/google-return?state=\(state)&code=c"] {
      XCTAssertFalse(flow.isReturn(URL(string: url)!), url)
    }
    XCTAssertTrue(flow.isReturn(URL(string: "http://127.0.0.1:\(port)/google-return?state=x")!))
    XCTAssertFalse(flow.take(URL(string: "http://127.0.0.1:\(port)/google-return?state=\(port).not-the-secret&code=evil")!))
    XCTAssertTrue(flow.take(URL(string: "http://127.0.0.1:\(port)/google-return?state=\(state)&code=4%2F0Ab")!))
    await fulfillment(of: [answered], timeout: 5)
    XCTAssertEqual(try XCTUnwrap(result).get().code, "4/0Ab")
    XCTAssertEqual(returns, 0, "Dew's own window: nothing to bring back")
    XCTAssertFalse(flow.take(URL(string: "http://127.0.0.1:\(port)/google-return?state=\(state)&code=again")!), "answers once")
  }

  /// Only this very app opens the page in its own window; another Dew (the installed one, for a dev copy) gets it like
  /// any browser, so the page opens where that Dew is signed in to Google.
  func testOwnWindowOnlyWhenTheDefaultBrowserIsThisApp() {
    let this = "com.dewbrowser.macos.dev"
    let cases: [(String?, String?, Bool, String)] = [
      (this, this, true, "this app"),
      ("com.dewbrowser.macos", this, false, "the installed Dew, from a dev copy"),
      ("com.dewbrowser.macos.dev.other", this, false, "another dev build"),
      ("com.apple.Safari", this, false, "another browser"),
      (nil, this, false, "no default browser"),
      (nil, nil, false, "no ids at all"),
    ]
    for (defaultBrowser, own, expected, what) in cases {
      XCTAssertEqual(GoogleBrowserSignIn.opensInOwnWindow(defaultBrowser: defaultBrowser, this: own), expected, what)
    }
  }

  func testCancelStopsListening() async throws {
    let flow = GoogleBrowserSignIn(config: config)
    let answered = expectation(description: "canceled")
    var result: Result<GoogleSignIn.Grant, any Error>?
    let page = try await start(flow) { result = $0; answered.fulfill() }
    flow.cancel()
    await fulfillment(of: [answered], timeout: 5)
    guard case .failure(let failure) = try XCTUnwrap(result) else { return XCTFail("expected a failure") }
    XCTAssertEqual(failure as? DewAPIError, .invalidInput("Google sign-in was canceled."))
    try await expectRefused(port: try port(page), "state=\(try XCTUnwrap(page["state"]))&code=c")
  }
}
