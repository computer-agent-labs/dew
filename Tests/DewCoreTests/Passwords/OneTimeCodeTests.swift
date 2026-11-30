import XCTest
@testable import DewCore

/// One-time codes (`OneTimeCodeSeed`): the codes are RFC 6238's, and what a person pastes or an export holds reads as
/// the seed it names, or not at all.
final class OneTimeCodeTests: XCTestCase {
  /// RFC 6238 appendix B: the three algorithms' keys ("12345678901234567890" repeated to 20, 32 and 64 bytes), 8 digits,
  /// 30-second steps.
  func testRFC6238TestVectors() throws {
    let base = Array("12345678901234567890".utf8)
    func key(_ length: Int) -> Data { Data((0..<length).map { base[$0 % base.count] }) }
    let rows: [(TimeInterval, String, String, String)] = [
      (59, "94287082", "46119246", "90693936"),
      (1_111_111_109, "07081804", "68084774", "25091201"),
      (1_111_111_111, "14050471", "67062674", "99943326"),
      (1_234_567_890, "89005924", "91819424", "93441116"),
      (2_000_000_000, "69279037", "90698825", "38618901"),
      (20_000_000_000, "65353130", "77737706", "47863826"),
    ]
    let sha1 = try XCTUnwrap(OneTimeCodeSeed(secret: key(20), algorithm: .sha1, digits: 8))
    let sha256 = try XCTUnwrap(OneTimeCodeSeed(secret: key(32), algorithm: .sha256, digits: 8))
    let sha512 = try XCTUnwrap(OneTimeCodeSeed(secret: key(64), algorithm: .sha512, digits: 8))
    for (time, one, two, five) in rows {
      let date = Date(timeIntervalSince1970: time)
      XCTAssertEqual(sha1.code(at: date), one, "SHA1 at \(time)")
      XCTAssertEqual(sha256.code(at: date), two, "SHA256 at \(time)")
      XCTAssertEqual(sha512.code(at: date), five, "SHA512 at \(time)")
    }
    // Six digits are the last six of the same value; a 60-second period counts its own steps.
    let six = try XCTUnwrap(OneTimeCodeSeed(secret: key(20)))
    XCTAssertEqual(six.code(at: Date(timeIntervalSince1970: 59)), "287082")
    XCTAssertEqual(six.secondsLeft(at: Date(timeIntervalSince1970: 59)), 1)
    XCTAssertEqual(six.secondsLeft(at: Date(timeIntervalSince1970: 60)), 30)
    let minute = try XCTUnwrap(OneTimeCodeSeed(secret: key(20), period: 60))
    XCTAssertEqual(minute.code(at: Date(timeIntervalSince1970: 119)), six.code(at: Date(timeIntervalSince1970: 59)), "step 1 either way")
  }

  func testLinksAndSetupKeys() throws {
    struct Row { var text: String; var issuer: String?; var account: String = ""; var algorithm: OneTimeCodeSeed.Algorithm = .sha1; var digits = 6; var period = 30 }
    let rows = [
      // The Passwords app / Google's format; the query's issuer wins over the label's.
      Row(text: "otpauth://totp/GitHub:ana%40example.com?secret=JBSWY3DPEHPK3PXP&issuer=GitHub", issuer: "GitHub", account: "ana@example.com"),
      Row(text: "otpauth://totp/Old%20Name:ana?secret=JBSWY3DPEHPK3PXP&issuer=New%20Name", issuer: "New Name", account: "ana"),
      Row(text: "OTPAUTH://TOTP/ana?SECRET=jbswy3dpehpk3pxp&Algorithm=sha256&digits=8&period=60", issuer: "", account: "ana",
          algorithm: .sha256, digits: 8, period: 60),
      Row(text: "otpauth://totp/?secret=JBSWY3DPEHPK3PXP===&algorithm=SHA512", issuer: "", algorithm: .sha512),
      // A setup key as sites show it: spaced, any case.
      Row(text: "  jbsw y3dp ehpk 3pxp  ", issuer: ""),
      Row(text: "JBSW-Y3DP-EHPK-3PXP", issuer: ""),
      // Not a time-based code Dew can keep.
      Row(text: "otpauth://hotp/ana?secret=JBSWY3DPEHPK3PXP&counter=1", issuer: nil),
      Row(text: "otpauth://totp/ana?secret=JBSWY3DPEHPK3PXP&algorithm=MD5", issuer: nil),
      Row(text: "otpauth://totp/ana?secret=JBSWY3DPEHPK3PXP&digits=5", issuer: nil),
      Row(text: "otpauth://totp/ana?secret=JBSWY3DPEHPK3PXP&period=abc", issuer: nil),
      Row(text: "otpauth://totp/ana?issuer=X", issuer: nil),
      Row(text: "otpauth://totp/ana?secret=NOT*BASE32", issuer: nil),
      Row(text: "JBSWY3DP", issuer: nil),
      Row(text: "https://github.com/settings/two_factor", issuer: nil),
      Row(text: "", issuer: nil),
    ]
    for row in rows {
      let seed = OneTimeCodeSeed.parse(row.text)
      guard let issuer = row.issuer else {
        XCTAssertNil(seed, "refused: \(row.text)")
        continue
      }
      let parsed = try XCTUnwrap(seed, "read: \(row.text)")
      XCTAssertEqual(parsed.secret, Data("Hello!\u{de}\u{ad}\u{be}\u{ef}".unicodeScalars.map { UInt8($0.value) }), row.text)
      XCTAssertEqual(parsed.issuer, issuer, row.text)
      XCTAssertEqual(parsed.accountName, row.account, row.text)
      XCTAssertEqual(parsed.algorithm, row.algorithm, row.text)
      XCTAssertEqual(parsed.digits, row.digits, row.text)
      XCTAssertEqual(parsed.period, row.period, row.text)
      // What Dew Keychain stores reads back as the same seed.
      XCTAssertEqual(OneTimeCodeSeed.parse(parsed.link), parsed, row.text)
    }
    XCTAssertEqual(Base32.encode(Data("foobar".utf8)), "MZXW6YTBOI")
    XCTAssertEqual(Base32.decode("MZXW6YTBOI======"), Data("foobar".utf8))
    XCTAssertEqual(OneTimeCodeSeed.spaced("123456"), "123 456")
    XCTAssertEqual(OneTimeCodeSeed.spaced("12345678"), "1234 5678")
  }
}
