import AppKit
import ImageIO
import os
import XCTest
@testable import DewCore

/// A workspace's icon between Macs, whatever kind it is: an emoji, a symbol, a link, or a picture from a file, which
/// goes as a small copy (`WorkspaceIconPictures`).
@MainActor
final class LiveSyncWorkspaceIconTests: XCTestCase {
  private var server: FakeLiveServer!
  private var a: LiveMac!
  private var b: LiveMac!
  private var picked: URL!

  override func setUp() async throws {
    server = FakeLiveServer()
    a = await LiveMac("mac-a", server: server)
    b = await LiveMac("mac-b", server: server)
    picked = FileManager.default.temporaryDirectory.appendingPathComponent("picked-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: picked, withIntermediateDirectories: true)
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: picked)
  }

  // MARK: Pictures

  /// A `pixels` square in `color`; with `noise`, every pixel its own (nothing compresses it); `clear`: see-through
  /// around the middle.
  private func image(_ color: NSColor = .systemRed, pixels: Int = 256, noise: Bool = false, clear: Bool = false, as type: String = "public.png") throws -> Data {
    var bytes = [UInt8](repeating: 0, count: pixels * pixels * 4)
    let rgb = try XCTUnwrap(color.usingColorSpace(.sRGB))
    var random = UInt64(7)
    for i in 0..<pixels * pixels {
      if clear, i % pixels < pixels / 4 { continue }
      for (c, value) in [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].enumerated() {
        random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        bytes[i * 4 + c] = noise ? UInt8(random >> 56) : UInt8(value * 255)
      }
      bytes[i * 4 + 3] = 255
    }
    let made = bytes.withUnsafeMutableBytes { raw in
      CGContext(data: raw.baseAddress, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: pixels * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
    }
    let out = NSMutableData()
    let destination = try XCTUnwrap(CGImageDestinationCreateWithData(out, type as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try XCTUnwrap(made), nil)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    return out as Data
  }

  private func file(_ data: Data) throws -> URL {
    let url = picked.appendingPathComponent("\(UUID().uuidString).png")
    try data.write(to: url)
    return url
  }

  private func fields(_ ws: Workspace) -> [String: Any] { server.row(LiveSyncRecords.workspace, ws.id.uuidString)?.fields ?? [:] }

  private func rounds(_ macs: LiveMac..., times: Int = 2) async throws {
    for _ in 0..<times { for mac in macs { try await mac.round() } }
  }

  /// `there` shows the picture the server has for it: a file of its own, with those very bytes.
  private func assertShowsThePicture(_ there: Workspace?, _ name: String, line: UInt = #line) throws {
    let there = try XCTUnwrap(there, name, line: line)
    guard case .image(let url, _) = there.workspaceIcon, url.isFileURL else {
      return XCTFail("\(name): shows \(there.workspaceIcon), not the picture", line: line)
    }
    let sent = try XCTUnwrap(fields(there)["iconImage"] as? String, "\(name): the picture is on the server", line: line)
    XCTAssertEqual(try Data(contentsOf: url).base64EncodedString(), sent, name, line: line)
    XCTAssertNotNil(IconDecoding.image(from: try Data(contentsOf: url)), "\(name): it can be drawn", line: line)
  }

  // MARK: Between Macs

  private struct Kind {
    let name: String
    let icon: String?
    let image: () throws -> URL?
  }

  private var kinds: [Kind] {
    [
      Kind(name: "Letter", icon: nil, image: { nil }),
      Kind(name: "Emoji", icon: "🚀", image: { nil }),
      Kind(name: "Symbol", icon: "books.vertical.fill", image: { nil }),
      Kind(name: "Link", icon: "🏠", image: { URL(string: "https://example.com/icon.png") }),
      Kind(name: "Site icon", icon: "🏠", image: { FaviconLoader.faviconURL(forSite: URL(string: "https://example.com/")!) }),
      Kind(name: "File", icon: "🏠", image: { [unowned self] in try file(image()) }),
    ]
  }

  private func assertAllShow(on mac: LiveMac, _ when: String) throws {
    for kind in kinds {
      let here = try XCTUnwrap(a.workspace(kind.name)), there = try XCTUnwrap(mac.workspace(kind.name), "\(kind.name), \(when)")
      XCTAssertEqual(there.icon, kind.icon, "\(kind.name), \(when)")
      if here.iconURL?.isFileURL == true { try assertShowsThePicture(there, "\(kind.name), \(when)") } else {
        XCTAssertEqual(there.workspaceIcon, here.workspaceIcon, "\(kind.name), \(when)")
      }
    }
  }

  func testEveryKindOfIconShowsAtTheFirstSync() async throws {
    for kind in kinds {
      let ws = Fixture.workspace(kind.name, in: a.library)
      ws.icon = kind.icon
      ws.iconURL = try kind.image()
    }
    try await a.start()
    try await a.round()
    try await b.start()
    try assertAllShow(on: b, "first sync")
  }

  func testEveryKindOfIconShowsLiveAndOnAMacThatJoinsLater() async throws {
    for sealed in [false, true] {
      server = FakeLiveServer()
      a = await LiveMac("mac-a", server: server)
      b = await LiveMac("mac-b", server: server)
      let keys = MemorySyncKeyStore()
      if sealed {
        a.configureLive = { live in live.keyStore = keys; live.sealsHistory = true }
        b.configureLive = { live in live.keyStore = keys }
      }
      for kind in kinds { Fixture.workspace(kind.name, in: a.library).icon = "🏠" }
      try await a.start()
      try await a.round()
      try await b.start()
      try await b.round()
      for kind in kinds {
        let ws = try XCTUnwrap(a.workspace(kind.name))
        ws.icon = kind.icon
        ws.iconURL = try kind.image()
      }
      try await rounds(a, b)
      guard sealed else {
        try assertAllShow(on: b, "live")
        let c = await LiveMac("mac-c", server: server)
        try await c.start()
        try assertAllShow(on: c, "joined later")
        continue
      }
      let ws = try XCTUnwrap(b.workspace("File"))
      guard case .image(let url, _) = ws.workspaceIcon, url.isFileURL else { XCTFail("sealed: shows \(ws.workspaceIcon)"); continue }
      XCTAssertNotNil(IconDecoding.image(from: try Data(contentsOf: url)))
      XCTAssertTrue((fields(ws)["iconImage"] as? String).map { SyncKey.isSealed(.string($0)) } == true, "the server can't read it")
    }
  }

  /// Whatever is picked last shows on both Macs, from either one.
  func testAPictureAndAnyOtherIconReplaceEachOtherFromEitherMac() async throws {
    let here = Fixture.workspace("Work", in: a.library)
    here.icon = "🏠"
    try await a.start()
    try await b.start()
    let there = try XCTUnwrap(b.workspace("Work"))
    let link = URL(string: "https://example.org/other.png")!
    for (mac, ws, other, seen) in [(a!, here, b!, there), (b!, there, a!, here)] {
      let who = mac.deviceID
      func pick(_ icon: String?, _ url: URL?) async throws {
        ws.icon = icon
        ws.iconURL = url
        try await rounds(mac, other)
      }
      try await pick("🏠", file(image(.systemRed)))
      try assertShowsThePicture(seen, "\(who) picks a picture")
      try await pick("🚀", nil)
      XCTAssertEqual(seen.workspaceIcon, .symbolOrEmoji("🚀"), "\(who) picks an emoji")
      XCTAssertNil(ws.iconURL)
      try await pick("🚀", file(image(.systemBlue)))
      try assertShowsThePicture(seen, "\(who) picks a picture over an emoji")
      try await pick("🚀", file(image(.systemGreen)))
      try assertShowsThePicture(seen, "\(who) picks another picture")
      XCTAssertEqual(fields(ws)["iconImage"] as? String, WorkspaceIconPictures.smallCopy(of: try image(.systemGreen))?.base64EncodedString())
      try await pick("🚀", link)
      XCTAssertEqual(seen.iconURL, link, "\(who) picks a link")
      XCTAssertTrue(fields(ws)["iconImage"] is NSNull, "the picture is gone from the server")
      try await pick("🚀", file(image(.systemRed)))
      try assertShowsThePicture(seen, "\(who) picks a picture over a link")
      // The other Mac takes it away again.
      seen.icon = "📎"
      seen.iconURL = nil
      try await rounds(other, mac)
      XCTAssertEqual(ws.workspaceIcon, .symbolOrEmoji("📎"), "\(other.deviceID) replaces \(who)'s picture")
    }
  }

  /// A picture picked while the one before it is on its way up: the last one stays, on both, also when its small copy is
  /// made before the first one's answer is in.
  func testAPicturePickedWhileAnotherIsGoingUpStays() async throws {
    for copied in [false, true] {
      let here = Fixture.workspace("Work \(copied)", in: a.library)
      if copied { try await rounds(a, b) } else {
        try await a.start()
        try await b.start()
      }
      let last = try file(image(.systemBlue))
      here.iconURL = try file(image(.systemRed))
      let fired = OSAllocatedUnfairLock(initialState: false)
      server.beforePushChanges = { [a] _, changes in
        guard changes.contains(where: { ($0["set"] as? [String: Any])?["iconImage"] is [Any] }), !fired.withLock({ let was = $0; $0 = true; return was }) else { return }
        await MainActor.run { here.iconURL = last }
        guard copied, let a else { return }
        await a.session.flush()
        await a.library.workspaceIconPictures?.finishMaking()
        await a.session.flush()
      }
      try await rounds(a, b, times: 3)
      server.beforePushChanges = nil
      XCTAssertTrue(fired.withLock { $0 })
      XCTAssertEqual(here.iconURL, last, "copied: \(copied)")
      try assertShowsThePicture(b.workspace(here.title ?? ""), "the last one picked, copied: \(copied)")
      XCTAssertEqual(fields(here)["iconImage"] as? String, WorkspaceIconPictures.smallCopy(of: try image(.systemBlue))?.base64EncodedString())
    }
  }

  /// A picture set before pictures synced goes up once its Mac updates, without being picked again, and once: neither
  /// Mac makes or sends it again, at a later sync or launch.
  func testAPictureSetBeforePicturesSyncedGoesUpOnce() async throws {
    a.syncsIconPictures = false
    let here = Fixture.workspace("Work", in: a.library)
    here.icon = "🏠"
    let original = try file(image(noise: true, clear: true))
    here.iconURL = original
    try await a.start()
    try await b.start()
    try await rounds(a, b)
    XCTAssertEqual(b.workspace("Work")?.workspaceIcon, .symbolOrEmoji("🏠"), "not sent by the build before")

    a.syncsIconPictures = true
    try await a.relaunch()
    try await rounds(a, b)
    try assertShowsThePicture(b.workspace("Work"), "after the update")
    XCTAssertEqual(a.workspace("Work")?.iconURL, original, "the Mac it was picked on keeps the file itself")
    XCTAssertEqual(a.library.workspaceIconPictures?.made, 1)

    let seq = server.row(LiveSyncRecords.workspace, here.id.uuidString)?.seq
    for mac in [a!, b!] {
      try await mac.relaunch()
      try await rounds(a, b)
      XCTAssertEqual(mac.library.workspaceIconPictures?.made, 0, "\(mac.deviceID) has its small copy")
    }
    XCTAssertEqual(server.row(LiveSyncRecords.workspace, here.id.uuidString)?.seq, seq, "nothing was written again")
    XCTAssertEqual(a.workspace("Work")?.iconURL, original)
  }

  /// A Mac on an earlier build says nothing of pictures: its whole record, or one made without the field, takes none away.
  /// A link picked there replaces the picture, everywhere.
  func testAnEarlierBuildsRecordLeavesThePicture() async throws {
    let here = Fixture.workspace("Work", in: a.library)
    here.icon = "🏠"
    let original = try file(image())
    here.iconURL = original
    try await a.start()
    try await a.round()
    try await b.start()
    let there = try XCTUnwrap(b.workspace("Work"))
    try assertShowsThePicture(there, "to begin with")

    var old = fields(here)
    old["iconImage"] = nil
    old["title"] = "Renamed"
    old["icon"] = "🚀"
    server.inject(LiveSyncRecords.workspace, here.id.uuidString, device: "mac-old", create: true, fields: old, at: a.clock * 1000 + 500)
    try await rounds(a, b)
    XCTAssertEqual([here.title, there.title], ["Renamed", "Renamed"])
    XCTAssertEqual(here.iconURL, original)
    try assertShowsThePicture(there, "after an earlier build's whole record")

    // Deleted and made again by that build: the row has no picture field at all.
    server.injectDelete(LiveSyncRecords.workspace, here.id.uuidString, device: "mac-old", at: a.clock * 1000 + 600)
    server.inject(LiveSyncRecords.workspace, here.id.uuidString, device: "mac-old", create: true, fields: old, at: a.clock * 1000 + 700)
    XCTAssertNil(fields(here)["iconImage"])
    try await rounds(a, b)
    XCTAssertEqual(here.iconURL, original)
    try assertShowsThePicture(there, "and it's on the server again")

    server.inject(LiveSyncRecords.workspace, here.id.uuidString, device: "mac-old", fields: ["iconUrl": "https://example.com/new.png"],
                  at: a.clock * 1000 + 500)
    try await rounds(a, b)
    XCTAssertEqual([here, there].map { $0.iconURL?.absoluteString }, ["https://example.com/new.png", "https://example.com/new.png"])
    XCTAssertTrue(fields(here)["iconImage"] is NSNull)
  }

  /// What comes isn't trusted: anything but a small PNG or JPEG shows the emoji instead, is never saved, and stays on the
  /// server for the Macs that can show it.
  func testAPictureThatCantBeShownFallsBackToTheEmoji() async throws {
    let here = Fixture.workspace("Work", in: a.library)
    here.icon = "🏠"
    try await a.start()
    try await b.start()
    let there = try XCTUnwrap(b.workspace("Work"))
    let small = try image(pixels: 32)
    let bad: [(name: String, value: Any)] = [
      ("not base64", "not base64!"),
      ("text", Data("hello".utf8).base64EncodedString()),
      ("cut short", small.prefix(small.count / 2).base64EncodedString()),
      ("too many pixels in few bytes", try image(pixels: 300).base64EncodedString()),
      ("too many bytes", try image(pixels: 64, noise: true).base64EncodedString()),
      ("another format", try image(pixels: 32, as: "com.compuserve.gif").base64EncodedString()),
      ("not text at all", 7),
    ]
    XCTAssertLessThan(try image(pixels: 300).count, WorkspaceIconPictures.maxBytes, "only its pixels are over")
    for (name, value) in bad {
      server.inject(LiveSyncRecords.workspace, here.id.uuidString, device: "mac-c", fields: ["iconImage": small.base64EncodedString()], at: b.clock * 1000 + 100)
      try await rounds(b)
      try assertShowsThePicture(there, "before \(name)")
      let files = try FileManager.default.contentsOfDirectory(atPath: b.iconsFolder.path)
      server.inject(LiveSyncRecords.workspace, here.id.uuidString, device: "mac-c", fields: ["iconImage": value], at: b.clock * 1000 + 100)
      if let text = value as? String { XCTAssertEqual(fields(here)["iconImage"] as? String, text, "\(name): the server took it") }
      try await rounds(b)
      XCTAssertEqual(there.workspaceIcon, .symbolOrEmoji("🏠"), name)
      XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: b.iconsFolder.path), files, "\(name): nothing saved")
      XCTAssertFalse(fields(here)["iconImage"] is NSNull, "\(name): not taken from the other Macs")
    }
    there.iconURL = try file(image(.systemBlue))
    try await rounds(b, a)
    try assertShowsThePicture(here, "a picture picked over one that can't be shown")
  }

  /// A workspace that turns incognito leaves no picture on the server.
  func testAnIncognitoWorkspacesPictureLeavesTheServer() async throws {
    let here = Fixture.workspace("Work", in: a.library)
    here.iconURL = try file(image())
    try await a.start()
    try await a.round()
    XCTAssertTrue(fields(here)["iconImage"] is String)
    here.isPrivate = true
    try await rounds(a)
    XCTAssertEqual(fields(here)["incognito"] as? Bool, true)
    XCTAssertTrue(fields(here)["iconImage"] is NSNull)
  }

  // MARK: The small copy

  func testASmallCopyFitsWhateverWasPicked() throws {
    let limit = WorkspaceIconPictures.maxBytes
    let cases: [(name: String, data: Data, type: String)] = [
      ("a plain picture", try image(pixels: 1024), "png"),
      ("a photo", try image(pixels: 1024, noise: true), "jpg"),
      ("see-through, and nothing compresses it", try image(pixels: 1024, noise: true, clear: true), "png"),
    ]
    for c in cases {
      let small = try XCTUnwrap(WorkspaceIconPictures.smallCopy(of: c.data), c.name)
      XCTAssertLessThanOrEqual(small.count, limit, c.name)
      XCTAssertEqual(WorkspaceIconPictures.pictureType(small), c.type, c.name)
    }
    XCTAssertNil(WorkspaceIconPictures.smallCopy(of: Data("hello".utf8)))
  }

  /// Only the picture goes, not what its file says of it (where a photo was taken, a comment), a small file's either.
  func testNothingElseOfTheFileGoes() async throws {
    let source = try XCTUnwrap(CGImageSourceCreateWithData(try image(pixels: 32) as CFData, nil))
    let here = Fixture.workspace("Work", in: a.library)
    try await a.start()
    for type in ["public.jpeg", "public.png"] {
      let out = NSMutableData()
      let destination = try XCTUnwrap(CGImageDestinationCreateWithData(out, type as CFString, 1, nil))
      CGImageDestinationAddImageFromSource(destination, source, 0, [
        kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 12.5, kCGImagePropertyGPSLatitudeRef: "N"],
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "a private note"],
      ] as CFDictionary)
      XCTAssertTrue(CGImageDestinationFinalize(destination))
      func said(_ data: Data) throws -> (place: Any?, note: Any?) {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let all = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        return (all?[kCGImagePropertyGPSDictionary], (all?[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifUserComment])
      }
      XCTAssertNotNil(WorkspaceIconPictures.pictureType(out as Data), "\(type): small enough to go as it is")
      XCTAssertNotNil(try said(out as Data).note, type)
      here.iconURL = try file(out as Data)
      try await rounds(a)
      let sent = try XCTUnwrap((fields(here)["iconImage"] as? String).flatMap { Data(base64Encoded: $0) }, type)
      XCTAssertNil(try said(sent).place, type)
      XCTAssertNil(try said(sent).note, type)
    }
  }
}
