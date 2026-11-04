import XCTest
@testable import DewCore

/// The client against a real Dew server — anonymous, read-only calls only (no account is made, signed in to or
/// changed). Skipped unless `DEW_LIVE_API` names the server (run with `TEST_RUNNER_DEW_LIVE_API=https://… xcodebuild …
/// test -only-testing:DewCoreTests/DewLiveTests`).
final class DewLiveTests: XCTestCase {
  var client: DewAPIClient!

  override func setUpWithError() throws {
    let base = ProcessInfo.processInfo.environment["DEW_LIVE_API"].flatMap(URL.init(string:))
    try XCTSkipUnless(base != nil, "live server tests are opt-in (DEW_LIVE_API=<url>)")
    client = DewAPIClient(config: .custom(api: base!, deviceID: "live-test"))
  }

  func testRefusedTokensAreReportedAsErrors() async throws {
    do {
      _ = try await client.me(token: "dew_not-a-real-session")
      XCTFail("an unknown token must not succeed")
    } catch let error as DewAPIError {
      XCTAssertEqual(error, .http(status: 401, message: "Sign in again."))
    }
  }
}
