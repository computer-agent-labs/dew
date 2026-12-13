import XCTest
@testable import DewCore

@MainActor
final class AppleBrowserSignInTests: XCTestCase {
  private let config = DewBackendConfig(apiBase: URL(string: "https://api.example.test")!, deviceID: "d",
                                          appleBrowserReturnURL: URL(string: "https://api.example.test/auth/apple/return")!)

  /// Starts a sign-in and answers with the address of Apple's page.
  private func start(_ flow: AppleBrowserSignIn, into replies: @escaping @MainActor (Result<AppleSignInResponse.Identity, any Error>) -> Void) async throws -> URLComponents {
    let opened = expectation(description: "Apple's page opens")
    var page: URL?
    flow.start(open: { page = $0; opened.fulfill() }, completion: replies)
    await fulfillment(of: [opened], timeout: 5)
    return try XCTUnwrap(URLComponents(url: try XCTUnwrap(page), resolvingAgainstBaseURL: false))
  }

  private func state(of page: URLComponents) throws -> (value: String, port: String) {
    let state = try XCTUnwrap(page.queryItems?.first { $0.name == "state" }?.value)
    return (state, try XCTUnwrap(state.split(separator: ".").first.map(String.init)))
  }

  private func visit(port: String, _ query: String, path: String = "/apple-return") async throws -> Int {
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

  func testTheAnswerComesBackWithTheNonceWhoseHashWentToApple() async throws {
    let flow = AppleBrowserSignIn(config: config)
    let answered = expectation(description: "answered")
    var result: Result<AppleSignInResponse.Identity, any Error>?
    let page = try await start(flow) { result = $0; answered.fulfill() }
    XCTAssertEqual(page.queryItems?.first { $0.name == "redirect_uri" }?.value, "https://api.example.test/auth/apple/return")
    XCTAssertEqual(page.queryItems?.first { $0.name == "response_mode" }?.value, "form_post")
    let (state, port) = try state(of: page)

    // What URLSearchParams on the server writes: a space is a +.
    let user = #"%7B%22name%22%3A%7B%22firstName%22%3A%22Ann+Marie%22%2C%22lastName%22%3A%22Apple%22%7D%7D"#
    let status = try await visit(port: port, "state=\(state)&id_token=a.b.c&user=\(user)")
    XCTAssertEqual(status, 200)
    await fulfillment(of: [answered], timeout: 5)

    let identity = try XCTUnwrap(result).get()
    XCTAssertEqual(identity.idToken, "a.b.c")
    XCTAssertEqual(identity.name, "Ann Marie Apple")
    let nonce = try XCTUnwrap(identity.nonce)
    let hash = try XCTUnwrap(page.queryItems?.first { $0.name == "nonce" }?.value)
    XCTAssertNotEqual(nonce, hash)
    XCTAssertEqual(hash.count, 64)
  }

  func testRequestsWithoutTheSecretLeaveTheSignInWaiting() async throws {
    let flow = AppleBrowserSignIn(config: config)
    let answered = expectation(description: "answered")
    var count = 0
    let page = try await start(flow) { _ in count += 1; answered.fulfill() }
    let (state, port) = try state(of: page)

    let wrongSecret = try await visit(port: port, "state=\(port).not-the-secret&id_token=evil.b.c")
    XCTAssertEqual(wrongSecret, 404)
    let wrongPath = try await visit(port: port, "state=\(state)&id_token=a.b.c", path: "/favicon.ico")
    XCTAssertEqual(wrongPath, 404)
    XCTAssertEqual(count, 0)

    _ = try await visit(port: port, "state=\(state)&id_token=a.b.c")
    await fulfillment(of: [answered], timeout: 5)
    flow.cancel()
    XCTAssertEqual(count, 1, "answers once")
  }

  func testCancellingOnApplesPageSaysSo() async throws {
    let flow = AppleBrowserSignIn(config: config)
    let answered = expectation(description: "answered")
    var result: Result<AppleSignInResponse.Identity, any Error>?
    let page = try await start(flow) { result = $0; answered.fulfill() }
    let (state, port) = try state(of: page)
    // lint: spelling-ok the sign-in page's error code
    _ = try await visit(port: port, "state=\(state)&error=cancelled")
    await fulfillment(of: [answered], timeout: 5)
    guard case .failure(let error) = try XCTUnwrap(result), case .invalidInput(let message)? = error as? DewAPIError else {
      return XCTFail("expected a failure")
    }
    XCTAssertEqual(message, "Apple sign-in was canceled.")
  }

  func testCancelAndTimeoutStopListening() async throws {
    let flow = AppleBrowserSignIn(config: config)
    let answered = expectation(description: "canceled")
    let page = try await start(flow) { _ in answered.fulfill() }
    let (state, port) = try state(of: page)
    flow.cancel()
    await fulfillment(of: [answered], timeout: 5)
    try await expectRefused(port: port, "state=\(state)&id_token=a.b.c")

    let late = AppleBrowserSignIn(config: config)
    let timedOut = expectation(description: "timed out")
    late.start(timeout: 0.05, open: { _ in }) { result in
      if case .failure = result { timedOut.fulfill() }
    }
    await fulfillment(of: [timedOut], timeout: 5)
  }

  func testOnlyAnAnswerFromSafariCountsAsComingBack() async throws {
    var returns = 0
    let flow = AppleBrowserSignIn(config: config)
    let opened = expectation(description: "Apple's page opens")
    let answered = expectation(description: "answered")
    var page: URL?
    flow.start(open: { page = $0; opened.fulfill() }, returned: { returns += 1 }, completion: { _ in
      XCTAssertEqual(returns, 1, "before the sign-in goes on")
      answered.fulfill()
    })
    await fulfillment(of: [opened], timeout: 5)
    let (state, port) = try state(of: try XCTUnwrap(URLComponents(url: try XCTUnwrap(page), resolvingAgainstBaseURL: false)))
    _ = try await visit(port: port, "state=\(port).not-the-secret&id_token=evil.b.c")
    XCTAssertEqual(returns, 0)
    // lint: spelling-ok the sign-in page's error code
    _ = try await visit(port: port, "state=\(state)&error=cancelled")
    await fulfillment(of: [answered], timeout: 5)

    let stopped = AppleBrowserSignIn(config: config)
    let cancelled = expectation(description: "canceled")
    stopped.start(open: { _ in }, returned: { XCTFail("nothing came back from Safari") }, completion: { _ in cancelled.fulfill() })
    stopped.cancel()
    await fulfillment(of: [cancelled], timeout: 5)
  }

  func testTheReturnPageNeedsNothingFromTheListenerAndForgetsTheToken() {
    for page in [AppleReturnPage.finishing, AppleReturnPage.stopped] {
      XCTAssertTrue(page.contains("history.replaceState(null, '', '/')"))
      // The listener stops right after this page, so the brand font is in it when the build has one; without it the
      // page's stack falls back to the system font.
      XCTAssertEqual(page.contains("@font-face{font-family:BrandDisplay;"), DewFont.hasBrandFont)
      XCTAssertTrue(page.contains("src=\"data:image/png;base64,"))
      XCTAssertFalse(page.contains("http://"))
      XCTAssertFalse(page.contains("https://"))
    }
    XCTAssertTrue(AppleReturnPage.finishing.contains("almost<br>home"))
    XCTAssertTrue(AppleReturnPage.stopped.contains("sign-in<br>stopped"))
    // The page's colors come from the catalog: zero for the paper, the brand's P3 strokes for the spark.
    XCTAssertTrue(AppleReturnPage.finishing.contains("--paper:#FFFCFA;"))
    XCTAssertTrue(AppleReturnPage.finishing.contains("--paper:#15171E;"))
    XCTAssertTrue(AppleReturnPage.finishing.contains("background:#F75C00;background:color(display-p3 0.969 0.361 0.000);"),
                  "mandarin, with an sRGB fallback first")
    XCTAssertTrue(AppleReturnPage.finishing.contains("background:color(display-p3 0.612 0.420 1.000);"), "fig")
  }

  func testTheReturnPageLogoIsThePickedIconLightOrDarkWithTheMac() {
    defer { DewImage.logoChoice = "dew" }
    var lights: Set<String> = []
    for icon in ["dew", "luna", "nebula", "neptune", "mars"] {
      DewImage.logoChoice = icon
      let light = AppleReturnPage.logo(dark: false), dark = AppleReturnPage.logo(dark: true)
      XCTAssertTrue(light.hasPrefix("data:image/png;base64,") && light.count > 1000, icon)
      XCTAssertNotEqual(light, dark, "\(icon) has its Dark look")
      XCTAssertTrue(AppleReturnPage.finishing.contains("<source srcset=\"\(dark)\" media=\"(prefers-color-scheme:dark)\"><img src=\"\(light)\""), icon)
      lights.insert(light)
    }
    XCTAssertEqual(lights.count, 5, "each pick its own logo")
  }

  func testNoReturnAddressMeansNoBrowserPage() {
    let plain = DewBackendConfig(apiBase: URL(string: "https://api.example.test")!, deviceID: "d", appleBrowserReturnURL: nil)
    XCTAssertNil(plain.appleBrowserAuthorizeRequestURL(nonceHash: "h", state: "1.s"))
    XCTAssertNotNil(config.appleBrowserAuthorizeRequestURL(nonceHash: "h", state: "1.s"))
  }

  /// The server is the build's configuration (Config/Backend.xcconfig through the Info.plist): none when it names none,
  /// as in the public repository's build, and its Apple registration goes with it.
  func testTheServerAndItsAppleSignInComeFromTheBuildsConfiguration() throws {
    func bundle(_ info: [String: String]) throws -> Bundle {
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".bundle")
      try FileManager.default.createDirectory(at: folder.appendingPathComponent("Contents"), withIntermediateDirectories: true)
      addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
      let plist = try PropertyListSerialization.data(fromPropertyList: info.merging(["CFBundleIdentifier": "test.\(UUID().uuidString)"]) { a, _ in a },
                                                     format: .xml, options: 0)
      try plist.write(to: folder.appendingPathComponent("Contents/Info.plist"))
      return try XCTUnwrap(Bundle(url: folder))
    }
    XCTAssertNil(DewBackendConfig.Server.bundled(try bundle([:])), "no key")
    XCTAssertNil(DewBackendConfig.Server.bundled(try bundle(["DewServerURL": ""])), "the public repository's empty setting")
    XCTAssertNil(DewBackendConfig.Server.bundled(try bundle(["DewServerURL": "$(DEW_SERVER_URL)"])), "not expanded")

    let server = try XCTUnwrap(DewBackendConfig.Server.bundled(try bundle(["DewServerURL": "https://api.example.test",
                                                                           "DewAppleServicesID": "test.web",
                                                                           "DewAppleRedirectURL": ""])))
    XCTAssertEqual(server, DewBackendConfig.Server(api: URL(string: "https://api.example.test")!, appleServicesID: "test.web"))
    let own = DewBackendConfig(server: server, deviceID: "d")
    XCTAssertEqual(own.appleRedirectURL.absoluteString, "https://api.example.test/apple-sign-in")
    XCTAssertEqual(own.appleBrowserReturnURL?.absoluteString, "https://api.example.test/auth/apple/return")
    let items = try XCTUnwrap(URLComponents(url: own.appleAuthorizeRequestURL(nonceHash: "h"), resolvingAgainstBaseURL: false)?.queryItems)
    XCTAssertEqual(items.first { $0.name == "client_id" }?.value, "test.web")

    // `--dew-api`: a dev deployment signs in with Apple through the build's own registration; the mock with its stand-in.
    let dev = DewBackendConfig.custom(api: URL(string: "https://dev.example.test")!, deviceID: "d", server: server)
    XCTAssertEqual(dev.apiBase.absoluteString, "https://dev.example.test")
    XCTAssertEqual(dev.appleRedirectURL, own.appleRedirectURL, "the address registered on the Services ID")
    XCTAssertEqual(dev.appleClientID, "test.web")
    let mock = DewBackendConfig.custom(api: URL(string: "http://127.0.0.1:5000/mock-api")!, deviceID: "d", server: nil)
    XCTAssertEqual(mock.appleRedirectURL.absoluteString, "http://127.0.0.1:5000/mock-api/apple-sign-in")
    XCTAssertNil(mock.appleBrowserReturnURL)
  }
}
