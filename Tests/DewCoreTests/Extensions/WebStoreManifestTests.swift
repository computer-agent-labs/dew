import XCTest
@testable import DewCore

final class WebStoreManifestTests: XCTestCase {
  private var dir: URL!

  override func setUpWithError() throws {
    dir = FileManager.default.temporaryDirectory.appendingPathComponent("WebStoreManifestTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: dir)
  }

  private let manifest = #"{"name":"Fixture","version":"2.0","manifest_version":3,"host_permissions":["<all_urls>"],"#
    + #""description":"\#(String(repeating: "padding so zip deflates it ", count: 40))"}"#

  /// A zip of a manifest (and another file before it), deflated or stored (`zip -0`).
  private func zip(stored: Bool) throws -> Data {
    let files = dir.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: files.appendingPathComponent("js"), withIntermediateDirectories: true)
    try Data(String(repeating: "console.log(1)\n", count: 50).utf8).write(to: files.appendingPathComponent("js/a.js"))
    try Data(manifest.utf8).write(to: files.appendingPathComponent("manifest.json"))
    let out = dir.appendingPathComponent("\(UUID().uuidString).zip")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
    process.arguments = ["-q", "-X", "-r"] + (stored ? ["-0"] : []) + [out.path, "js", "manifest.json"]
    process.currentDirectoryURL = files
    try process.run()
    process.waitUntilExit()
    XCTAssertEqual(process.terminationStatus, 0)
    return try Data(contentsOf: out)
  }

  private func le32(_ n: Int) -> Data { withUnsafeBytes(of: UInt32(n).littleEndian) { Data($0) } }

  func testReadsTheManifestOfACRX3DeflatedOrStored() throws {
    for stored in [false, true] {
      let header = Data((0..<300).map { UInt8($0 % 251) })
      let crx = Data("Cr24".utf8) + le32(3) + le32(header.count) + header + (try zip(stored: stored))
      XCTAssertEqual(try WebStoreManifest.manifest(fromPackage: crx), manifest, "stored: \(stored)")
    }
  }

  func testReadsACRX2AndAPlainZip() throws {
    let key = Data(repeating: 1, count: 162), signature = Data(repeating: 2, count: 128)
    let crx2 = Data("Cr24".utf8) + le32(2) + le32(key.count) + le32(signature.count) + key + signature + (try zip(stored: false))
    XCTAssertEqual(try WebStoreManifest.manifest(fromPackage: crx2), manifest)
    XCTAssertEqual(try WebStoreManifest.manifest(fromPackage: try zip(stored: false)), manifest)
  }

  func testSomethingElseIsUnreadable() {
    XCTAssertThrowsError(try WebStoreManifest.manifest(fromPackage: Data("<html>not found</html>".utf8)))
    XCTAssertThrowsError(try WebStoreManifest.manifest(fromPackage: Data("Cr24".utf8) + le32(9) + le32(0) + le32(0)))
  }

  /// A header length running past the package (a cut-off download, a bad server) is unreadable, not a crash.
  func testAHeaderLongerThanThePackageIsUnreadable() throws {
    let body = try zip(stored: false)
    XCTAssertThrowsError(try WebStoreManifest.manifest(fromPackage: Data("Cr24".utf8) + le32(3) + le32(0xFFFF_FFF0) + body))
    XCTAssertThrowsError(try WebStoreManifest.manifest(fromPackage: Data("Cr24".utf8) + le32(3) + le32(body.count + 1) + body))
    XCTAssertThrowsError(try WebStoreManifest.manifest(fromPackage: Data("Cr24".utf8) + le32(2) + le32(4) + le32(0xFFFF_FFF0) + body))
    XCTAssertThrowsError(try WebStoreManifest.manifest(fromPackage: Data("Cr24".utf8) + le32(3) + le32(4)))
  }

  /// Every byte cut off the end of a real package: never a crash.
  func testATruncatedPackageNeverCrashes() throws {
    let header = Data(repeating: 7, count: 40)
    let crx = Data("Cr24".utf8) + le32(3) + le32(header.count) + header + (try zip(stored: false))
    for length in stride(from: 0, to: crx.count, by: 7) {
      _ = try? WebStoreManifest.manifest(fromPackage: crx.prefix(length))
    }
  }

  func testTheChromeVersionComesFromTheEngine() {
    XCTAssertEqual(WebStoreManifest.chromeVersion(fromEngineDescription: "Chromium 154.0.8037.58 (CEF 154.0.3+g1+chromium-154)"),
                   "154.0.8037.58")
    XCTAssertNil(WebStoreManifest.chromeVersion(fromEngineDescription: "Mock engine"))
    XCTAssertTrue(WebStoreManifest.packageURL("abc", chromeVersion: "155.0.1.2").absoluteString.contains("prodversion=155.0.1.2&"))
  }

  func testPackageURLAsksTheUpdateServiceForARedirect() {
    let url = WebStoreManifest.packageURL("ddkjiahejlhfcafbddmgiahcphecmpfh").absoluteString
    XCTAssertTrue(url.hasPrefix("https://clients2.google.com/service/update2/crx?response=redirect&"), url)
    XCTAssertTrue(url.hasSuffix("&x=id%3Dddkjiahejlhfcafbddmgiahcphecmpfh%26uc"), url)
  }
}
