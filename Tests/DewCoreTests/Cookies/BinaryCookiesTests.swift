import XCTest
@testable import DewCore

/// Files WebKit wrote itself on macOS 27.0 (26A5416b) through a synthetic probe app (docs/cookies.md). Synthetic
/// cookies only.
enum WebKitCookieFixtures {
  static func url(_ name: String, file: StaticString = #filePath) -> URL {
    URL(fileURLWithPath: "\(file)").deletingLastPathComponent().appendingPathComponent("Fixtures/\(name)")
  }

  /// A store laid out as SigmaOS's (a cookie file of its own, no partitioned cookies).
  static var sigmaOSStore: Data { get throws { try Data(contentsOf: url("webkit-macos27-sigmaos-store.binarycookies")) } }
  /// `WKWebsiteDataStore(forIdentifier:)` store (has a partitioned cookie).
  static var identifierStore: Data { get throws { try Data(contentsOf: url("webkit-macos27-identifier-store.binarycookies")) } }
  /// When the SigmaOS-style fixture was written (all its cookies were created then, except `api-created`).
  static let sigmaOSWrittenAt = Date(timeIntervalSinceReferenceDate: 812_282_169)
  static let identifierWrittenAt = Date(timeIntervalSinceReferenceDate: 812_283_064)
}

final class BinaryCookiesTests: XCTestCase {
  private func byName(_ cookies: [CookieRecord]) -> [String: CookieRecord] {
    Dictionary(cookies.map { ("\($0.domain)|\($0.name)", $0) }, uniquingKeysWith: { a, _ in a })
  }

  // MARK: WebKit → model (files written by WebKit on macOS 27)

  func testReadsWhatWebKitWroteForASigmaOSStore() throws {
    let cookies = try BinaryCookiesReader().parse(WebKitCookieFixtures.sigmaOSStore)
    XCTAssertEqual(cookies.count, 26, "session cookies are not persisted; the expired and the port-list cookie were refused")
    let c = byName(cookies)
    let created = WebKitCookieFixtures.sigmaOSWrittenAt

    let ip = try XCTUnwrap(c["127.0.0.1|api-ip"])
    XCTAssertTrue(ip.isHostOnly)
    XCTAssertEqual(ip.sameSite, .none, "set through the API without SameSite: stored as none")
    XCTAssertEqual(ip.creationDate, created)
    XCTAssertEqual(ip.expiresDate, Date(timeIntervalSinceReferenceDate: 814_874_169))

    let decade = try XCTUnwrap(c["127.0.0.1|hdr-decade"])
    XCTAssertEqual(decade.sameSite, .unspecified, "Set-Cookie without SameSite")
    XCTAssertEqual(decade.expiresDate!.timeIntervalSince(decade.creationDate!), 400 * 86_400, "Max-Age of 10 years capped to 400 days")

    XCTAssertEqual(c["127.0.0.1|hdr-lax"]?.sameSite, .lax)
    XCTAssertEqual(c["127.0.0.1|hdr-none-insecure"]?.sameSite, CookieRecord.SameSite.none)
    XCTAssertEqual(c["127.0.0.1|hdr-secure"]?.isSecure, true)
    XCTAssertEqual(c["127.0.0.1|hdr-httponly"]?.isHTTPOnly, true)
    XCTAssertEqual(c["127.0.0.1|hdr-httponly"]?.path, "/sub")
    XCTAssertEqual(c["127.0.0.1|js-decade"].map { $0.rawFlags & 0x40 }, 0x40, "set by JavaScript")
    XCTAssertNil(c["127.0.0.1|hdr-partitioned"]?.partitionKey, "a SigmaOS-style store: no partition key")

    let strict = try XCTUnwrap(c["probe.test|api-strict-httponly"])
    XCTAssertEqual(strict.sameSite, .strict)
    XCTAssertTrue(strict.isHTTPOnly && strict.isHostOnly && !strict.isSecure)
    let host = try XCTUnwrap(c["probe.test|__Host-api"])
    XCTAssertTrue(host.isSecure && host.isHostOnly)
    XCTAssertNil(host.prefixViolation)
    XCTAssertEqual(c[".probe.test|__Secure-api"]?.isSecure, true)
    XCTAssertEqual(c[".probe.test|api-secure-lax"]?.sameSite, .lax)
    XCTAssertEqual(c[".probe.test|api-created"]?.creationDate, Date(timeIntervalSinceReferenceDate: 621_692_800), "Created property kept")
    XCTAssertEqual(c[".probe.test|api-utf8"]?.value, "caf\u{e9}")
    XCTAssertEqual(c[".probe.test|api-value"]?.value, "a=b c;d")
    XCTAssertEqual(c[".probe.test|api-value"]?.path, "/deep/path")
    XCTAssertEqual(c[".probe.test|api-empty"]?.value, "")
    XCTAssertNotNil(c[".probe.test|api-case"], "domains are stored lowercased")
    XCTAssertEqual(c["host.probe.test|api-host"]?.isHostOnly, true)
    XCTAssertEqual(c[".localhost|hdr-dom-localhost"]?.isHostOnly, false, "Domain=localhost is kept as a domain cookie by WebKit")
    XCTAssertEqual(c["localhost|hdr-host-localhost"]?.isHostOnly, true)
    XCTAssertTrue(cookies.allSatisfy { $0.expiresDate != nil }, "no session cookies on disk")
  }

  func testReadsPartitionFromAnIdentifierStore() throws {
    let cookies = try BinaryCookiesReader().parse(WebKitCookieFixtures.identifierStore)
    XCTAssertEqual(cookies.count, 26)
    let partitioned = try XCTUnwrap(cookies.first { $0.name == "hdr-partitioned" })
    XCTAssertEqual(partitioned.partitionKey, "http://127.0.0.1")
    XCTAssertEqual(partitioned.rawFlags, 0x6C21)
    let access = try XCTUnwrap(partitioned.lastAccessDate)
    XCTAssertEqual(access.timeIntervalSince(WebKitCookieFixtures.identifierWrittenAt), 0, accuracy: 5)
    XCTAssertEqual(cookies.filter { $0.partitionKey != nil }.count, 1)
  }

  // MARK: model → WebKit

  func testWriterFlagsMatchWhatWebKitWrites() throws {
    for data in [try WebKitCookieFixtures.sigmaOSStore, try WebKitCookieFixtures.identifierStore] {
      for cookie in try BinaryCookiesReader().parse(data) {
        // Bit 6 (set by JavaScript) is not part of the model.
        XCTAssertEqual(BinaryCookiesWriter.flags(for: cookie), cookie.rawFlags & ~0x40, "\(cookie.name)")
      }
    }
  }

  func testWebKitStoreSurvivesRewrite() throws {
    for data in [try WebKitCookieFixtures.sigmaOSStore, try WebKitCookieFixtures.identifierStore] {
      let original = try BinaryCookiesReader().parse(data)
      let output = BinaryCookiesWriter().encode(original)
      XCTAssertEqual(output.written, original.count)
      let reread = try BinaryCookiesReader().parse(output.data)
      func normalized(_ list: [CookieRecord]) -> [CookieRecord] {
        list.map { var c = $0; c.rawFlags = 0; return c }.sorted { ($0.domain, $0.name) < ($1.domain, $1.name) }
      }
      XCTAssertEqual(normalized(reread), normalized(original))
    }
  }

  func testRoundTripOfEveryAttribute() throws {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    var cookies: [CookieRecord] = []
    for sameSite in CookieRecord.SameSite.allCases {
      for (secure, httpOnly) in [(false, false), (true, false), (false, true), (true, true)] {
        for domain in [".example.test", "host.example.test"] {
          cookies.append(CookieRecord(domain: domain, name: "c-\(sameSite)-\(secure)-\(httpOnly)-\(domain)", path: "/p/\(cookies.count)",
                                      value: "v\(cookies.count)", isSecure: secure, isHTTPOnly: httpOnly, sameSite: sameSite,
                                      expiresDate: now + Double(cookies.count) * 60, creationDate: now - 3600, lastAccessDate: now - 60))
        }
      }
    }
    cookies.append(CookieRecord(domain: "embed.example.test", name: "part", path: "/", value: "p", isSecure: true, sameSite: .none,
                                expiresDate: now + 60, creationDate: now - 10, lastAccessDate: now - 5, partitionKey: "https://top.example.test"))
    cookies.append(CookieRecord(domain: "unicode.example.test", name: "u", path: "/", value: "\u{1F36A} caf\u{e9}", expiresDate: now + 60,
                                creationDate: now, lastAccessDate: now, partitionKey: "https://\u{e9}t\u{e9}.example"))
    let output = BinaryCookiesWriter().encode(cookies, now: now)
    let back = try BinaryCookiesReader().parse(output.data)
    XCTAssertEqual(back.count, cookies.count)
    let expected = Dictionary(cookies.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
    for cookie in back {
      var copy = cookie
      copy.rawFlags = 0
      XCTAssertEqual(copy, expected[cookie.name], cookie.name)
    }
  }

  func testWriterSkipsSessionCookiesAndFillsMissingCreation() throws {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    let output = BinaryCookiesWriter().encode([
      CookieRecord(domain: ".a.test", name: "session", path: "/", value: "1"),
      CookieRecord(domain: ".a.test", name: "kept", path: "", value: "2", expiresDate: now + 60),
    ], now: now)
    XCTAssertEqual(output.skippedSession, 1)
    XCTAssertEqual(output.written, 1)
    let back = try BinaryCookiesReader().parse(output.data)
    XCTAssertEqual(back.map(\.name), ["kept"])
    XCTAssertEqual(back.first?.creationDate, now)
    XCTAssertEqual(back.first?.lastAccessDate, now, "CFNetwork records a last-access time on every cookie")
    XCTAssertEqual(back.first?.path, "/")
  }

  func testFileFramingChecksumAndFooter() throws {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    let cookies = (0..<5).map { CookieRecord(domain: $0 % 2 == 0 ? ".even.test" : ".odd.test", name: "n\($0)", path: "/", value: "v", expiresDate: now + 60) }
    let bytes = [UInt8](BinaryCookiesWriter().encode(cookies, now: now).data)
    XCTAssertEqual(Array(bytes[0..<4]), Array("cook".utf8))
    let pageCount = Int(BinaryCookiesBytes.uint32BE(bytes, 4))
    XCTAssertEqual(pageCount, 2, "one page per domain")
    var offset = 8 + pageCount * 4
    var checksum: UInt32 = 0
    for index in 0..<pageCount {
      let size = Int(BinaryCookiesBytes.uint32BE(bytes, 8 + index * 4))
      for i in stride(from: offset, to: offset + size, by: 4) { checksum &+= UInt32(bytes[i]) }
      offset += size
    }
    XCTAssertEqual(BinaryCookiesBytes.uint32BE(bytes, offset), checksum)
    XCTAssertEqual(Array(bytes[(offset + 4)..<(offset + 8)]), [0x07, 0x17, 0x20, 0x05])
    let plistLength = Int(BinaryCookiesBytes.uint32BE(bytes, offset + 8))
    XCTAssertEqual(bytes.count, offset + 12 + plistLength)
    let plist = try PropertyListSerialization.propertyList(from: Data(bytes[(offset + 12)...]), format: nil) as? [String: Int]
    XCTAssertEqual(plist, ["NSHTTPCookieAcceptPolicy": 2])
  }

  func testAttributesPlistMatchesCFNetworkBytes() throws {
    // The plists CFNetwork appended to records of the fixtures: {AccessTime} and {StoragePartition, AccessTime}.
    for data in [try WebKitCookieFixtures.sigmaOSStore, try WebKitCookieFixtures.identifierStore] {
      for cookie in try BinaryCookiesReader().parse(data) {
        let access = try XCTUnwrap(cookie.lastAccessDate, cookie.name)
        let ours = BinaryCookiesBytes.attributesPlist(partition: cookie.partitionKey, accessTime: access.timeIntervalSinceReferenceDate)
        XCTAssertNotNil([UInt8](data).firstRange(of: ours), "\(cookie.name): byte-identical to CFNetwork's encoding")
      }
    }
    let decoded = try PropertyListSerialization.propertyList(from: Data(BinaryCookiesBytes.attributesPlist(partition: "https://a.test", accessTime: 1)), format: nil)
    XCTAssertEqual((decoded as? [String: Any])?["StoragePartition"] as? String, "https://a.test")
  }

}
