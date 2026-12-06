import XCTest
@testable import DewCore

final class SigmaOSCookieParserTests: XCTestCase {
  private struct RawCookie {
    var domain: String
    var name: String
    var path = "/"
    var value = "v"
    var flags: UInt32
    var expires: Date? = Date(timeIntervalSinceReferenceDate: 900_000_000)
    var created = Date(timeIntervalSinceReferenceDate: 800_000_000)
  }

  private func le32(_ value: UInt32) -> [UInt8] { withUnsafeBytes(of: value.littleEndian, Array.init) }
  private func be32(_ value: UInt32) -> [UInt8] { withUnsafeBytes(of: value.bigEndian, Array.init) }
  private func le64(_ value: Double) -> [UInt8] { withUnsafeBytes(of: value.bitPattern.littleEndian, Array.init) }

  /// Record layout as written by CFNetwork (header 56 bytes, then NUL-terminated strings).
  private func record(_ cookie: RawCookie) -> [UInt8] {
    let strings = [cookie.domain, cookie.name, cookie.path, cookie.value].map { Array($0.utf8) + [0] }
    var offsets: [UInt32] = []
    var cursor: UInt32 = 56
    for string in strings {
      offsets.append(cursor)
      cursor += UInt32(string.count)
    }
    var bytes = le32(cursor) + le32(0) + le32(cookie.flags) + le32(0)
    bytes += offsets.flatMap(le32) + [UInt8](repeating: 0, count: 8)
    bytes += le64(cookie.expires?.timeIntervalSinceReferenceDate ?? 0) + le64(cookie.created.timeIntervalSinceReferenceDate)
    return bytes + strings.flatMap { $0 }
  }

  private func page(_ records: [[UInt8]]) -> [UInt8] {
    var header = [0x00, 0x00, 0x01, 0x00] + le32(UInt32(records.count))
    var offset = UInt32(8 + records.count * 4 + 4)
    for record in records {
      header += le32(offset)
      offset += UInt32(record.count)
    }
    return header + le32(0) + records.flatMap { $0 }
  }

  private func file(_ pages: [[UInt8]]) -> Data {
    var bytes = Array("cook".utf8) + be32(UInt32(pages.count))
    bytes += pages.flatMap { be32(UInt32($0.count)) }
    bytes += pages.flatMap { $0 }
    bytes += be32(0x1234) + [0x07, 0x17, 0x20, 0x05] + be32(0)
    return Data(bytes)
  }

  /// Flag words observed in files written by `HTTPCookieStorage` (see `BinaryCookiesReader` docs).
  func testFlagsSameSiteAndDates() throws {
    let data = file([
      page([
        record(RawCookie(domain: ".example.test", name: "plain", flags: 0x4210)),
        record(RawCookie(domain: ".example.test", name: "secure", flags: 0x4211)),
        record(RawCookie(domain: ".example.test", name: "httponly", flags: 0x4214)),
        record(RawCookie(domain: ".example.test", name: "lax", flags: 0x4208)),
      ]),
      page([
        record(RawCookie(domain: ".example.test", name: "strict", path: "/app", value: "s=1", flags: 0x421D)),
        record(RawCookie(domain: "h.example.test", name: "none", flags: 0x4225)),
        record(RawCookie(domain: ".example.test", name: "session", flags: 0x4210, expires: nil)),
      ]),
    ])
    let cookies = try BinaryCookiesReader().parse(data)
    XCTAssertEqual(cookies.map(\.name), ["plain", "secure", "httponly", "lax", "strict", "none", "session"])
    XCTAssertEqual(cookies.map(\.isSecure), [false, true, false, false, true, true, false])
    XCTAssertEqual(cookies.map(\.isHTTPOnly), [false, false, true, false, true, true, false])
    XCTAssertEqual(cookies.map(\.sameSite), [.unspecified, .unspecified, .unspecified, .lax, .strict, .none, .unspecified])
    XCTAssertEqual(cookies.map(\.isHostOnly), [false, false, false, false, false, true, false])

    let strict = cookies[4]
    XCTAssertEqual(strict.domain, ".example.test")
    XCTAssertEqual(strict.path, "/app")
    XCTAssertEqual(strict.value, "s=1")
    XCTAssertEqual(strict.expiresDate, Date(timeIntervalSinceReferenceDate: 900_000_000))
    XCTAssertEqual(strict.creationDate, Date(timeIntervalSinceReferenceDate: 800_000_000))
    XCTAssertNil(cookies[6].expiresDate)

    let httpCookie = try XCTUnwrap(strict.httpCookie)
    XCTAssertTrue(httpCookie.isHTTPOnly)
    XCTAssertTrue(httpCookie.isSecure)
    XCTAssertEqual(httpCookie.sameSitePolicy, .sameSiteStrict)
    XCTAssertNotNil(httpCookie.expiresDate, "persistent cookie (CFNetwork may cap the lifetime at 400 days)")
    XCTAssertEqual(cookies[3].httpCookie?.sameSitePolicy, .sameSiteLax)
  }

  func testMalformedInputIsRejectedOrSkipped() throws {
    XCTAssertThrowsError(try BinaryCookiesReader().parse(Data("nope".utf8))) { error in
      XCTAssertEqual(error as? BinaryCookiesError, .invalidFormat)
    }
    XCTAssertThrowsError(try BinaryCookiesReader().parse(Data("cook".utf8) + Data([0, 0, 0, 9])))

    // A record whose string offsets point outside it is skipped; the good one survives.
    var broken = record(RawCookie(domain: ".bad.test", name: "bad", flags: 0))
    broken.replaceSubrange(16..<20, with: le32(10_000))
    let good = record(RawCookie(domain: ".good.test", name: "good", flags: 0x4210))
    let cookies = try BinaryCookiesReader().parse(file([page([broken, good])]))
    XCTAssertEqual(cookies.map(\.name), ["good"])

    // A truncated file keeps the pages that fit.
    var truncated = file([page([good]), page([good])])
    truncated.removeLast(20)
    XCTAssertEqual(try BinaryCookiesReader().parse(truncated).count, 1)
  }
}
