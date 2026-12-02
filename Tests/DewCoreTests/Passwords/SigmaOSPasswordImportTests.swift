import XCTest
@testable import DewCore

final class SigmaOSPasswordImportTests: XCTestCase {
  private func payload(_ json: String) -> Data { Data(json.utf8) }

  func testHelperReplyBecomesImportRows() throws {
    let rows = try SigmaOSPasswordImport.rows(fromHelperPayload: payload("""
      {"logins":[
        {"host":"github.com","username":"octocat","password":"pw","otpauth":"otpauth://totp/x?secret=JBSWY3DPEHPK3PXP"},
        {"host":" linear.app ","username":"me","password":"s3cret","otpauth":null},
        {"host":"","username":"nohost","password":"pw","otpauth":null},
        {"host":"example.com","username":"nopass","password":"","otpauth":null}
      ]}
      """))
    XCTAssertEqual(rows.map(\.host), ["github.com", "linear.app"], "a login with no host or no password is dropped; the host is trimmed")
    XCTAssertEqual(rows.map(\.username), ["octocat", "me"])
    XCTAssertEqual(rows.map(\.password), ["pw", "s3cret"])
    XCTAssertNotNil(rows.first?.oneTimeCode, "a one-time code comes along when the helper carried one")
    XCTAssertNil(rows.last?.oneTimeCode)
  }

  func testEmptyReplyIsNoRowsNotAnError() throws {
    XCTAssertEqual(try SigmaOSPasswordImport.rows(fromHelperPayload: payload(#"{"logins":[]}"#)).count, 0)
  }

  func testTheHelperRequirementPinsSigmaOSTeamAndBundleId() {
    let req = SigmaOSPasswordImport.helperRequirement
    XCTAssertTrue(req.contains(#"identifier "com.sigmaos.passwords-export""#), req)
    XCTAssertTrue(req.contains("anchor apple generic"), req)
    XCTAssertTrue(req.contains(#"certificate leaf[subject.OU] = "R4ZAXU7N3C""#), req)
    // Developer ID specifically, not just the team OU: a SigmaOS Apple Development or Distribution cert would satisfy
    // subject.OU alone, so the intermediate + leaf Developer ID markers must both be pinned.
    XCTAssertTrue(req.contains("certificate 1[field.1.2.840.113635.100.6.2.6] exists"), req)
    XCTAssertTrue(req.contains("certificate leaf[field.1.2.840.113635.100.6.1.13] exists"), req)
  }

  func testSummaryNoneFoundIsCalmNotAnError() {
    let s = SigmaOSPasswordImport.summary(found: 0, saved: 0, kept: 0, failed: 0)
    XCTAssertEqual(s.title, "No SigmaOS passwords found on this Mac")
    XCTAssertEqual(s.text, "They may be on the Mac where you used SigmaOS.")
    XCTAssertEqual(s.kind, .neutral)
  }

  func testSummaryBroughtOverWithAlreadyPresentCount() {
    let s = SigmaOSPasswordImport.summary(found: 36, saved: 24, kept: 12, failed: 0)
    XCTAssertEqual(s.title, "Brought over 24 passwords from SigmaOS")
    XCTAssertEqual(s.text, "12 were already in Dew")
    XCTAssertEqual(s.kind, .success)
  }

  func testSummarySingularsAndFailedSubline() {
    let s = SigmaOSPasswordImport.summary(found: 3, saved: 1, kept: 1, failed: 1)
    XCTAssertEqual(s.title, "Brought over 1 password from SigmaOS")
    XCTAssertEqual(s.text, "1 was already in Dew · 1 couldn't come over")
    XCTAssertEqual(s.kind, .success)
  }

  func testSummaryAllAlreadyInDew() {
    let s = SigmaOSPasswordImport.summary(found: 4, saved: 0, kept: 4, failed: 0)
    XCTAssertEqual(s.title, "Your SigmaOS passwords are already in Dew")
    XCTAssertEqual(s.text, "")
    XCTAssertEqual(s.kind, .success)
  }

  func testSummaryAllFailedIsAFailure() {
    let s = SigmaOSPasswordImport.summary(found: 2, saved: 0, kept: 0, failed: 2, reason: "Keychain error")
    XCTAssertEqual(s.title, "Couldn't bring over your SigmaOS passwords")
    XCTAssertEqual(s.text, "Keychain error")
    XCTAssertEqual(s.kind, .failure)
  }

  /// End to end: the helper's reply, imported keeping Dew's own — a (site, username) already in Dew stays, a new one is
  /// saved. (The import layer's dedupe itself is covered in PasswordsCoreTests; this pins the SigmaOS shape.)
  func testSigmaOSRowsKeepPasswordsAlreadyInDew() throws {
    let rows = try SigmaOSPasswordImport.rows(fromHelperPayload: payload("""
      {"logins":[
        {"host":"github.com","username":"me","password":"from-sigmaos","otpauth":null},
        {"host":"linear.app","username":"a@b.c","password":"new-here","otpauth":null}
      ]}
      """))
    let store = InMemoryPasswordStore([(SavedCredential(host: "github.com", username: "me", label: "work"), "changed in Dew")])
    XCTAssertEqual(store.importLogins(rows, keepingSaved: true), PasswordImportResult(saved: 1, kept: 1))
    XCTAssertEqual(try store.password(host: "github.com", username: "me"), "changed in Dew", "a password changed in Dew isn't clobbered")
    XCTAssertEqual(try store.password(host: "linear.app", username: "a@b.c"), "new-here")
  }
}
