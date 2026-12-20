import XCTest
@testable import DewCore

final class CookieConversionTests: XCTestCase {
  private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
  private let day: TimeInterval = 86_400

  private func cookie(_ name: String, domain: String = ".example.test", path: String = "/", value: String = "v", secure: Bool = false,
                      sameSite: CookieRecord.SameSite = .lax, expires: TimeInterval? = 86_400, created: TimeInterval? = -60,
                      partition: String? = nil) -> CookieRecord {
    CookieRecord(domain: domain, name: name, path: path, value: value, isSecure: secure, sameSite: sameSite,
                 expiresDate: expires.map { now + $0 }, creationDate: created.map { now + $0 }, partitionKey: partition)
  }

  // MARK: model → Chromium

  func testChromiumSkipsExpiredPartitionedInvalidAndPrefixViolations() {
    let input = [
      cookie("ok"),
      cookie("session", expires: nil),
      cookie("expired", expires: -1),
      cookie("expired-now", expires: 0),
      cookie("part", secure: true, sameSite: .none, partition: "https://top.test"),
      cookie("semicolon", value: "a;b"),
      cookie("control", value: "a\u{7}b"),
      cookie("eq=name"),
      cookie(" padded"),
      cookie("padded-value", value: "v "),
      cookie("", value: ""),
      cookie("", value: "__Host-x=1"),
      cookie("big", value: String(repeating: "x", count: 4096)),
      cookie("__Secure-nope"),
      cookie("__Host-domain", secure: true),
      cookie("__host-case", domain: "example.test", secure: false),
      cookie("__Host-path", domain: "example.test", path: "/sub", secure: true),
      cookie("__Host-ok", domain: "example.test", secure: true),
      cookie("unicode", value: "caf\u{e9} \u{1F36A}"),
      cookie("empty-value", value: ""),
      cookie("", value: "nameless"),
    ]
    let (out, report) = ChromiumCookieRules.prepare(input, now: now)
    XCTAssertEqual(out.map(\.name), ["ok", "session", "__Host-ok", "unicode", "empty-value", ""])
    XCTAssertEqual(report.input, input.count)
    XCTAssertEqual(report.accepted, 6)
    XCTAssertEqual(report.skippedExpired, 2)
    XCTAssertEqual(report.skippedPartitioned, 1)
    XCTAssertEqual(report.skippedInvalid, 8)
    XCTAssertEqual(report.skippedPrefix, 4)
    XCTAssertEqual(report.skipped + report.accepted, report.input)
    XCTAssertEqual(ChromiumCookieRules.prepare([input[4]], now: now, supportsPartitioned: true).cookies.count, 1)
  }

  func testChromiumSameSiteMapping() {
    let (out, report) = ChromiumCookieRules.prepare([
      cookie("none-insecure", sameSite: .none),
      cookie("none-secure", secure: true, sameSite: .none),
      cookie("unspecified", sameSite: .unspecified),
      cookie("lax", sameSite: .lax),
      cookie("strict", sameSite: .strict),
    ], now: now)
    XCTAssertEqual(out.map(\.sameSite), [.unspecified, .none, .unspecified, .lax, .strict])
    XCTAssertEqual(report.adjustedSameSite, 1)
  }

  func testChromiumLifetimeKeepsTheOriginalExpiry() throws {
    // Created 2 years ago, expires in 30 days: Chromium's cap (creation + 400 days) would have expired it.
    var old = cookie("old", expires: 30 * day, created: -730 * day)
    XCTAssertTrue(ChromiumCookieRules.adjustLifetime(&old, now: now))
    XCTAssertEqual(old.expiresDate, now + 30 * day)
    XCTAssertEqual(old.creationDate, now + 30 * day - ChromiumCookieRules.maxLifetime)
    XCTAssertLessThanOrEqual(try XCTUnwrap(old.creationDate), now)

    // Expires in 10 years: capped at now + 400 days, created now.
    var far = cookie("far", expires: 3650 * day, created: -day)
    XCTAssertTrue(ChromiumCookieRules.adjustLifetime(&far, now: now))
    XCTAssertEqual(far.creationDate, now)
    XCTAssertEqual(far.expiresDate, now + ChromiumCookieRules.maxLifetime)

    // Within the cap: untouched.
    var fine = cookie("fine", expires: 30 * day, created: -day)
    XCTAssertFalse(ChromiumCookieRules.adjustLifetime(&fine, now: now))
    XCTAssertEqual(fine.creationDate, now - day)

    // Creation in the future (clock skew): now. Last access before creation: moved with it.
    var future = cookie("future", created: 3600)
    future.lastAccessDate = now - 7200
    XCTAssertTrue(ChromiumCookieRules.adjustLifetime(&future, now: now))
    XCTAssertEqual(future.creationDate, now)
    XCTAssertEqual(future.lastAccessDate, now)

    // No creation time and a short lifetime: stays nil (the engine uses "now").
    var unknown = cookie("unknown", created: nil)
    XCTAssertFalse(ChromiumCookieRules.adjustLifetime(&unknown, now: now))
    XCTAssertNil(unknown.creationDate)

    let (_, report) = ChromiumCookieRules.prepare([cookie("old", expires: 30 * day, created: -730 * day), cookie("fine")], now: now)
    XCTAssertEqual(report.adjustedLifetime, 1)
  }

  func testChromiumDuplicatesAndExisting() {
    let older = cookie("dup", value: "old", created: -600)
    let newer = cookie("dup", value: "new", created: -60)
    let otherPath = cookie("dup", path: "/other")
    let upper = cookie("dup", domain: ".EXAMPLE.test", value: "upper", created: -6000)
    let existing = cookie("mine", domain: ".example.test")
    let (out, report) = ChromiumCookieRules.prepare([older, newer, otherPath, upper, existing], now: now, existing: [existing.key])
    XCTAssertEqual(out.map(\.value), ["new", "v"])
    XCTAssertEqual(out.map(\.path), ["/", "/other"])
    XCTAssertEqual(report.skippedDuplicate, 2)
    XCTAssertEqual(report.skippedExisting, 1)
    XCTAssertEqual(out.first?.domain, ".example.test")
  }

  func testChromiumSetURL() {
    func url(_ c: CookieRecord) -> String? { ChromiumCookieRules.setURL(for: c)?.absoluteString }
    XCTAssertEqual(url(cookie("a", domain: ".example.test", path: "/p")), "https://example.test/p")
    XCTAssertEqual(url(cookie("a", domain: "www.example.test", secure: true)), "https://www.example.test/")
    XCTAssertEqual(url(cookie("a", domain: "127.0.0.1")), "http://127.0.0.1/")
    XCTAssertEqual(url(cookie("a", domain: "localhost")), "http://localhost/")
    XCTAssertEqual(url(cookie("a", domain: ".app.localhost")), "http://app.localhost/")
    XCTAssertEqual(url(cookie("a", domain: "localhost", secure: true)), "https://localhost/")
  }

  func testRealWebKitStoreForChromium() throws {
    let cookies = try BinaryCookiesReader().parse(WebKitCookieFixtures.sigmaOSStore)
    let (out, report) = ChromiumCookieRules.prepare(cookies, now: WebKitCookieFixtures.sigmaOSWrittenAt + 60)
    XCTAssertEqual(report.input, 26)
    XCTAssertEqual(report.skippedInvalid, 1, "the value with a ';' (WebKit took it through the API)")
    XCTAssertEqual(report.accepted, 25)
    XCTAssertEqual(report.adjustedLifetime, 1, "the cookie created in 2020")
    XCTAssertTrue(out.allSatisfy { !($0.sameSite == .none && !$0.isSecure) })
    XCTAssertTrue(out.allSatisfy { $0.prefixViolation == nil })
    // Later: the one-day cookies have expired.
    let (_, later) = ChromiumCookieRules.prepare(cookies, now: WebKitCookieFixtures.sigmaOSWrittenAt + 2 * day)
    XCTAssertEqual(later.skippedExpired, 10)
  }

  // MARK: model → WebKit

  // MARK: CookieRecord

  func testRecordBasics() throws {
    let c = cookie("__HOST-x", domain: "Example.Test", path: "", secure: true)
    XCTAssertEqual(c.namePrefix, .host, "prefixes match case-insensitively")
    XCTAssertEqual(c.host, "example.test")
    XCTAssertEqual(c.key, CookieRecord.Key(name: "__HOST-x", domain: "example.test", path: "/", partitionKey: nil))
    XCTAssertNotNil(c.prefixViolation, "__Host- needs path /")
    XCTAssertEqual(cookie("__Secure-x").prefixViolation, "__Secure- without Secure")
    XCTAssertTrue(cookie("x", expires: 0).isExpired(at: now))
    XCTAssertFalse(cookie("x", expires: nil).isExpired(at: now))

    // Foundation / WKHTTPCookieStore path keeps the creation time.
    let original = cookie("f", domain: "host.example.test", secure: true, sameSite: .strict, created: -3600)
    let http = try XCTUnwrap(original.httpCookie)
    XCTAssertEqual(http.properties?[HTTPCookiePropertyKey("Created")] as? Double, (now - 3600).timeIntervalSinceReferenceDate)
    let back = CookieRecord(httpCookie: http)
    XCTAssertEqual(back.creationDate, original.creationDate)
    XCTAssertEqual(back.sameSite, .strict)
    XCTAssertTrue(back.isHostOnly && back.isSecure)
    XCTAssertNil(back.partitionKey)

    // A partitioned one (CFNetwork's `StoragePartition`, as WebKit's store gives it on macOS 26 and later) keeps its
    // partition, so it's never taken for an ordinary cookie of its site.
    var properties = try XCTUnwrap(http.properties)
    properties[HTTPCookiePropertyKey("StoragePartition")] = "https://top.test"
    XCTAssertEqual(CookieRecord(httpCookie: try XCTUnwrap(HTTPCookie(properties: properties))).partitionKey, "https://top.test")
    XCTAssertNil(CookieRecord.partition(of: [HTTPCookiePropertyKey("StoragePartition"): ""]), "an empty one is none")
  }

  func testDecodesRecordsWithoutTheNewFields() throws {
    let json = #"{"domain":".a.test","name":"n","path":"/","value":"v","isSecure":true,"isHTTPOnly":false,"sameSite":"lax","rawFlags":0}"#
    let decoded = try JSONDecoder().decode(CookieRecord.self, from: Data(json.utf8))
    XCTAssertEqual(decoded.priority, .medium)
    XCTAssertNil(decoded.partitionKey)
    XCTAssertEqual(decoded.sameSite, .lax)
    let roundTrip = try JSONDecoder().decode(CookieRecord.self, from: JSONEncoder().encode(decoded))
    XCTAssertEqual(roundTrip, decoded)
  }
}
