import XCTest
@testable import DewCore

/// Whether Apple's iCloud Passwords helper starts for Dew, read from its parent launch constraint: the passkey
/// entitlement or Dew's own id accepts, a list without either refuses, and anything unreadable is unknown.
final class ApplePasswordsHelperRouteTests: XCTestCase {
  private let dew = "com.dewbrowser.macos"

  /// A thin arm64 Mach-O whose code signature holds `slots` (type, blob), in a superblob.
  private func executable(slots: [(UInt32, Data)], cpu: UInt32 = 0x0100_000c) -> Data {
    func le(_ v: UInt32) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    func be(_ v: UInt32) -> Data { withUnsafeBytes(of: v.bigEndian) { Data($0) } }
    let signatureAt: UInt32 = 64
    var file = le(0xfeed_facf) + le(cpu) + le(0) + le(2) + le(1) + le(16) + le(0) + le(0)
    file += le(0x1d) + le(16) + le(signatureAt) + le(0)  // LC_CODE_SIGNATURE
    file += Data(count: Int(signatureAt) - file.count)
    var index = Data(), blobs = Data()
    let headerSize = 12 + 8 * slots.count
    for (type, blob) in slots {
      index += be(type) + be(UInt32(headerSize + blobs.count))
      blobs += blob
    }
    return file + be(0xfade_0cc0) + be(UInt32(headerSize + blobs.count)) + be(UInt32(slots.count)) + index + blobs
  }

  /// A launch constraint blob holding `strings` as DER UTF8Strings, as Apple's do.
  private func constraint(_ strings: [String]) -> Data {
    func be(_ v: UInt32) -> Data { withUnsafeBytes(of: v.bigEndian) { Data($0) } }
    let body = strings.reduce(Data([0x30, 0x00])) { $0 + ApplePasswordsHelperRoute.derString($1) }
    return be(0xfade_8181) + be(UInt32(8 + body.count)) + body
  }

  func testTheParentConstraintDecides() {
    let chrome = ["signing-identifier", "com.google.Chrome", "team-identifier", "EQHXZ8M8AV"]
    let cases: [(String, [(UInt32, Data)], ApplePasswordsHelperRoute)] = [
      ("the passkey entitlement (macOS 26 and later)", [(0, Data([1])), (9, constraint(chrome + ["$query", ApplePasswordsHelperRoute.entitlement]))], .accepts),
      ("Dew on Apple's list", [(9, constraint(chrome + [dew, "KCPV2SWSWP"]))], .accepts),
      ("a list without Dew (macOS 15, Safari 18)", [(0, Data([1])), (9, constraint(chrome))], .refuses),
      ("another id that starts with Dew's", [(9, constraint(chrome + [dew + ".dev"]))], .refuses),
      ("only a self constraint", [(8, constraint([ApplePasswordsHelperRoute.entitlement]))], .unknown),
      ("a parent slot that isn't a constraint", [(9, Data([0xde, 0xad, 0xbe, 0xef, 0, 0, 0, 8]))], .unknown),
    ]
    for (name, slots, route) in cases {
      XCTAssertEqual(ApplePasswordsHelperRoute.of(executable: executable(slots: slots), bundleID: dew), route, name)
    }
    XCTAssertEqual(ApplePasswordsHelperRoute.of(executable: Data("not a Mach-O".utf8), bundleID: dew), .unknown)
    XCTAssertEqual(ApplePasswordsHelperRoute.of(executable: Data(), bundleID: dew), .unknown)
  }

  /// An id is looked for whole, as DER writes it: its length in one byte under 128, else in long form.
  func testDERStringLengths() {
    for (count, header) in [(5, [0x0c, 5]), (127, [0x0c, 127]), (200, [0x0c, 0x81, 200]), (300, [0x0c, 0x82, 0x01, 0x2c])] {
      let s = String(repeating: "a", count: count)
      XCTAssertEqual(ApplePasswordsHelperRoute.derString(s), Data(header.map(UInt8.init)) + Data(s.utf8), "\(count) bytes")
    }
  }

  /// A universal binary: this Mac's slice is read, whatever its order.
  func testAUniversalBinaryReadsThisMacsSlice() {
    func be(_ v: UInt32) -> Data { withUnsafeBytes(of: v.bigEndian) { Data($0) } }
    #if arch(arm64)
    let (mine, other): (UInt32, UInt32) = (0x0100_000c, 0x0100_0007)
    #else
    let (mine, other): (UInt32, UInt32) = (0x0100_0007, 0x0100_000c)
    #endif
    let refusing = executable(slots: [(9, constraint(["com.google.Chrome"]))], cpu: other)
    let accepting = executable(slots: [(9, constraint([ApplePasswordsHelperRoute.entitlement]))], cpu: mine)
    var fat = Data()
    for word in [0xcafe_babe, 2, other, 0, 4096, UInt32(refusing.count), 12, mine, 0, 8192, UInt32(accepting.count), 12] {
      fat.append(be(word))
    }
    fat.append(Data(count: 4096 - fat.count))
    fat.append(refusing)
    fat.append(Data(count: 8192 - fat.count))
    fat.append(accepting)
    XCTAssertEqual(ApplePasswordsHelperRoute.of(executable: fat, bundleID: dew), .accepts)
  }

  /// This Mac's own helper, where there is one: macOS 26 and later carry the entitlement branch.
  func testThisMacsHelper() throws {
    guard FileManager.default.fileExists(atPath: ApplePasswordsHelperRoute.helperExecutable) else {
      throw XCTSkip("no iCloud Passwords helper on this Mac")
    }
    let route = ApplePasswordsHelperRoute.current(bundleID: dew)
    XCTAssertNotEqual(route, .unknown, "its signature reads")
    if ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26 { XCTAssertEqual(route, .accepts) }
  }
}
