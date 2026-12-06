import XCTest
@testable import DewCore

final class NativeMessagingHostRegistryTests: XCTestCase {
  private var root: URL!
  private var chrome: URL!
  private var edge: URL!
  private var system: URL!
  private var destination: URL!
  private var host: URL!
  private let origin = "chrome-extension://aeblfdkhhhdcdjpifhhbdiojplfjncoa/"

  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent("nmh-\(UUID().uuidString)", isDirectory: true)
    chrome = root.appendingPathComponent("Chrome/NativeMessagingHosts", isDirectory: true)
    edge = root.appendingPathComponent("Edge/NativeMessagingHosts", isDirectory: true)
    system = root.appendingPathComponent("System/NativeMessagingHosts", isDirectory: true)
    destination = root.appendingPathComponent("Dew/Chromium/NativeMessagingHosts", isDirectory: true)
    for dir in [chrome!, edge!, system!] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
    host = try makeExecutable("host")
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: root)
  }

  // MARK: Helpers

  private func registry(known: [NativeMessagingHostRegistry.KnownHost] = []) -> NativeMessagingHostRegistry {
    NativeMessagingHostRegistry(destination: destination,
                                sources: [.init(name: "Chrome", directory: chrome), .init(name: "Edge", directory: edge)],
                                systemDirectory: system, knownHosts: known)
  }

  private func makeExecutable(_ name: String) throws -> URL {
    let url = root.appendingPathComponent("bin/\(name)")
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("#!/bin/sh\n".utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    return url
  }

  private func manifest(_ name: String, path: String? = nil, description: String = "Test host", type: String = "stdio",
                        origins: [String]? = nil) -> [String: Any] {
    ["name": name, "description": description, "path": path ?? host.path, "type": type, "allowed_origins": origins ?? [origin]]
  }

  private func write(_ object: [String: Any], to dir: URL, file: String? = nil) throws {
    let data = try JSONSerialization.data(withJSONObject: object)
    try data.write(to: dir.appendingPathComponent((file ?? object["name"] as! String) + ".json"))
  }

  private func installed(_ name: String) -> [String: Any]? {
    guard let data = try? Data(contentsOf: destination.appendingPathComponent(name + ".json")) else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
  }

  // MARK: Tests

  func testCopiesTheFirstBrowsersRegistrationAndMarksItManaged() throws {
    try write(manifest("com.example.host", description: "from Chrome"), to: chrome)
    try write(manifest("com.example.host", description: "from Edge"), to: edge)
    let report = registry().sync()
    XCTAssertEqual(report.written, ["com.example.host"])
    let copy = try XCTUnwrap(installed("com.example.host"))
    XCTAssertEqual(copy["description"] as? String, "from Chrome", "earlier sources win")
    XCTAssertEqual(copy["path"] as? String, host.path, "the host runs from where its app installed it")
    XCTAssertEqual(copy["allowed_origins"] as? [String], [origin], "the vendor's extension list is kept as is")
    XCTAssertEqual(copy[NativeMessagingHostRegistry.managedKey] as? String, chrome.appendingPathComponent("com.example.host.json").path)
  }

  func testFallsBackToAnotherBrowserWhenTheExecutableIsGone() throws {
    try write(manifest("com.example.host", path: "/nonexistent/old-host", description: "stale"), to: chrome)
    try write(manifest("com.example.host", description: "current"), to: edge)
    let report = registry().sync()
    XCTAssertEqual(installed("com.example.host")?["description"] as? String, "current")
    XCTAssertTrue(report.skipped.isEmpty, "a host registered from some source isn't reported as skipped")
  }

  func testSkipsRegistrationsChromiumWouldRefuse() throws {
    try write(manifest("com.example.other"), to: chrome, file: "com.example.renamed")
    try write(manifest("com.example.relative", path: "bin/host"), to: chrome)
    try write(manifest("com.example.native", type: "native"), to: chrome)
    try write(manifest("com.example.nodesc", description: ""), to: chrome)
    try write(manifest("com.example.noorigins", origins: []), to: chrome)
    try write(manifest("com.example.web", origins: ["https://example.com/"]), to: chrome)
    try write(manifest("Com.Example.Upper"), to: chrome)  // found as com.example.upper, but its name must be lowercase
    try Data("not json".utf8).write(to: chrome.appendingPathComponent("com.example.garbage.json"))
    let report = registry().sync()
    XCTAssertTrue(report.registered.isEmpty, "\(report.registered)")
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), [])
    XCTAssertEqual(Set(report.skipped.keys), ["com.example.renamed", "com.example.relative", "com.example.native", "com.example.nodesc",
                                              "com.example.noorigins", "com.example.web", "com.example.garbage", "com.example.upper"])
    XCTAssertEqual(report.skipped["com.example.relative"], "Chrome: path is not absolute")
  }

  func testNeverTouchesFilesDewDidNotWrite() throws {
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    try write(manifest("com.example.host", description: "mine"), to: destination)
    try write(manifest("com.example.private", description: "only mine"), to: destination)
    try write(manifest("com.example.host", description: "from Chrome"), to: chrome)
    let report = registry().sync()
    XCTAssertEqual(report.userOwned, ["com.example.host"])
    XCTAssertEqual(report.written, [])
    XCTAssertEqual(installed("com.example.host")?["description"] as? String, "mine")
    XCTAssertEqual(installed("com.example.private")?["description"] as? String, "only mine", "unrelated files stay")
  }

  func testKeepsCopiesCurrentAndRemovesThemWithTheirSource() throws {
    try write(manifest("com.example.host"), to: chrome)
    XCTAssertEqual(registry().sync().written, ["com.example.host"])
    XCTAssertEqual(registry().sync().written, [], "unchanged: not rewritten")

    let updated = try makeExecutable("host-v2")
    try write(manifest("com.example.host", path: updated.path), to: chrome)
    XCTAssertEqual(registry().sync().written, ["com.example.host"])
    XCTAssertEqual(installed("com.example.host")?["path"] as? String, updated.path)

    try FileManager.default.removeItem(at: chrome.appendingPathComponent("com.example.host.json"))
    let report = registry().sync()
    XCTAssertEqual(report.removed, ["com.example.host"])
    XCTAssertNil(installed("com.example.host"))
  }

  func testACopyMarkedBeforeDewHadItsOwnNameIsStillDews() throws {
    try write(manifest("com.example.host"), to: chrome)
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    var old = manifest("com.example.host")
    let earlierKey = standIn("earlier_imported_from", for: EarlierNames.nativeHostImportedFromKey)
    old[earlierKey] = chrome.appendingPathComponent("com.example.host.json").path
    try write(old, to: destination)

    XCTAssertEqual(registry().sync().written, ["com.example.host"], "managed, so rewritten with the new marker")
    XCTAssertNotNil(installed("com.example.host")?[NativeMessagingHostRegistry.managedKey])
    XCTAssertNil(installed("com.example.host")?[earlierKey])

    try write(old, to: destination)
    try FileManager.default.removeItem(at: chrome.appendingPathComponent("com.example.host.json"))
    XCTAssertEqual(registry().sync().removed, ["com.example.host"], "and removed once its source goes")
  }

  func testRemovesTheCopyWhenTheHostIsUninstalled() throws {
    let exe = try makeExecutable("removable")
    try write(manifest("com.example.host", path: exe.path), to: chrome)
    _ = registry().sync()
    try FileManager.default.removeItem(at: exe)  // app deleted, its manifest left behind in Chrome's folder
    XCTAssertEqual(registry().sync().removed, ["com.example.host"])
    XCTAssertNil(installed("com.example.host"))
  }

  func testLeavesHostsChromiumAlreadyFindsInItsSystemFolder() throws {
    try write(manifest("com.example.host"), to: chrome)
    _ = registry().sync()
    try write(manifest("com.example.host", description: "admin"), to: system)
    let report = registry().sync()
    XCTAssertEqual(report.removed, ["com.example.host"], "the system registration takes over")
    XCTAssertNil(report.registered["com.example.host"])
    XCTAssertNil(installed("com.example.host"))
  }

  func testRegistersAKnownAppWhenNoBrowserHas() throws {
    let proxy = try makeExecutable("desktop_proxy")
    let known = NativeMessagingHostRegistry.KnownHost(name: "com.example.known", description: "Known bridge",
                                                      executables: ["/nonexistent/desktop_proxy", proxy.path], allowedOrigins: [origin])
    var report = registry(known: [known]).sync()
    XCTAssertEqual(report.registered["com.example.known"], "Dew built-in")
    XCTAssertEqual(installed("com.example.known")?["path"] as? String, proxy.path)
    XCTAssertEqual(installed("com.example.known")?["type"] as? String, "stdio")

    try write(manifest("com.example.known", description: "from Chrome"), to: chrome)
    report = registry(known: [known]).sync()
    XCTAssertEqual(installed("com.example.known")?["description"] as? String, "from Chrome", "the app's own registration wins")

    try FileManager.default.removeItem(at: chrome.appendingPathComponent("com.example.known.json"))
    try FileManager.default.removeItem(at: proxy)
    report = registry(known: [known]).sync()
    XCTAssertEqual(report.removed, ["com.example.known"], "not installed: nothing registered")
  }

  func testOtherSpellingsAndSymlinksInDewFolderAreTheUsers() throws {
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    // Chromium's lookup of com.example.upper.json opens Com.Example.Upper.JSON on a case-insensitive volume.
    try JSONSerialization.data(withJSONObject: manifest("com.example.upper", description: "mine"))
      .write(to: destination.appendingPathComponent("Com.Example.Upper.JSON"))
    let elsewhere = root.appendingPathComponent("elsewhere.json")
    var linked = manifest("com.example.linked", description: "linked")
    linked[NativeMessagingHostRegistry.managedKey] = "looks managed"
    try JSONSerialization.data(withJSONObject: linked).write(to: elsewhere)
    try FileManager.default.createSymbolicLink(at: destination.appendingPathComponent("com.example.linked.json"), withDestinationURL: elsewhere)
    try write(manifest("com.example.upper", description: "from Chrome"), to: chrome)
    try write(manifest("com.example.linked", description: "from Chrome"), to: chrome)

    let report = registry().sync()
    XCTAssertEqual(report.userOwned, ["com.example.linked", "com.example.upper"])
    XCTAssertEqual(report.written, [])
    XCTAssertEqual(report.removed, [])
    let files = try FileManager.default.contentsOfDirectory(atPath: destination.path).sorted()
    XCTAssertEqual(files, ["Com.Example.Upper.JSON", "com.example.linked.json"])
    let upper = try Data(contentsOf: destination.appendingPathComponent("Com.Example.Upper.JSON"))
    XCTAssertEqual(NativeMessagingHostRegistry.jsonObject(upper)?["description"] as? String, "mine")
    XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: destination.appendingPathComponent("com.example.linked.json").path),
                   elsewhere.path, "the symlink is left as it is")
  }

  func testOriginsAndNamesChromiumRejectsFallThroughToAWorkingSource() throws {
    try write(manifest("com.example.host", description: "wildcard", origins: ["chrome-extension://*/"]), to: chrome)
    try write(manifest("com.example.host", description: "valid"), to: edge)
    try write(manifest("com.example.nopath", origins: ["chrome-extension://aeblfdkhhhdcdjpifhhbdiojplfjncoa"]), to: chrome)
    try write(manifest("com.example..dots"), to: chrome)
    try write(manifest("com.example.trailing."), to: chrome)
    try write(manifest("com.example.paths", origins: ["chrome-extension://aeblfdkhhhdcdjpifhhbdiojplfjncoa/*"]), to: chrome)
    let report = registry().sync()
    XCTAssertEqual(installed("com.example.host")?["description"] as? String, "valid")
    XCTAssertEqual(report.skipped["com.example.nopath"], "Chrome: allowed_origins must list extension origins")
    XCTAssertNotNil(report.registered["com.example.paths"], "a path wildcard is a valid Chromium pattern")
    XCTAssertNil(report.registered["com.example..dots"])
    XCTAssertNil(report.registered["com.example.trailing."])
    XCTAssertFalse(NativeMessagingHostRegistry.isValidHostName(".com.example"))
    XCTAssertTrue(NativeMessagingHostRegistry.isValidHostName("com.example_host.v2"))
  }

  func testReadsManifestsWithCommentsLikeChromium() throws {
    let text = """
      // Written by hand.
      {
        "name": "com.example.commented", /* inline */ "description": "Commented host",
        "path": "\(host.path)", "type": "stdio",
        "allowed_origins": ["\(origin)"]
      }
      """
    try Data(text.utf8).write(to: chrome.appendingPathComponent("com.example.commented.json"))
    let report = registry().sync()
    XCTAssertEqual(report.written, ["com.example.commented"])
    XCTAssertEqual(installed("com.example.commented")?["description"] as? String, "Commented host")
  }

  func testAStaleSystemRegistrationDoesNotHideAWorkingOne() throws {
    try write(manifest("com.example.host", path: "/nonexistent/uninstalled", description: "stale admin"), to: system)
    try write(manifest("com.example.host", description: "from Chrome"), to: chrome)
    let report = registry().sync()
    XCTAssertEqual(report.written, ["com.example.host"], "Dew's folder is searched first, so the working copy wins")
    XCTAssertEqual(installed("com.example.host")?["description"] as? String, "from Chrome")
  }

  func testOriginsWithAPortOrOddHostAreRejected() {
    XCTAssertTrue(NativeMessagingHostRegistry.isValidOrigin("chrome-extension://aeblfdkhhhdcdjpifhhbdiojplfjncoa/"))
    XCTAssertTrue(NativeMessagingHostRegistry.isValidOrigin("chrome-extension://aeblfdkhhhdcdjpifhhbdiojplfjncoa/*"))
    for bad in ["chrome-extension://abc:123/", "chrome-extension://[/", "chrome-extension://*.abc/", "chrome-extension:///",
                "chrome-extension://abc", "https://abc/", "chrome-extension://192.168.0.257/", "chrome-extension://1.2.3.4.5/"] {
      XCTAssertFalse(NativeMessagingHostRegistry.isValidOrigin(bad), bad)
    }
  }

  func testTheExactSpellingWinsOverOtherSpellings() {
    let files = NativeMessagingHostRegistry.hostFiles(from: ["Com.Example.Host.json", "com.example.host.json", "com.example.other.JSON", "notes.txt"])
    XCTAssertEqual(files.map(\.name), ["com.example.host", "com.example.other"])
    XCTAssertEqual(files.map(\.file), ["com.example.host.json", "com.example.other.JSON"])
  }

  func testOnlyASystemRegistrationChromiumCanParseHidesTheImport() throws {
    // Trailing comma: JSON5 reads it, Chromium doesn't, so Chromium wouldn't use this system file.
    let trailing = "{\"name\": \"com.example.host\", \"description\": \"admin\", \"path\": \"\(host.path)\", \"type\": \"stdio\", \"allowed_origins\": [\"\(origin)\"],}"
    try Data(trailing.utf8).write(to: system.appendingPathComponent("com.example.host.json"))
    try write(manifest("com.example.host", description: "from Chrome"), to: chrome)
    XCTAssertEqual(registry().sync().written, ["com.example.host"])

    // Comments: Chromium reads those, so the system registration is used and Dew's copy goes.
    let commented = "// admin\n{\"name\": \"com.example.host\", \"description\": \"admin\", \"path\": \"\(host.path)\", \"type\": \"stdio\", \"allowed_origins\": [\"\(origin)\"]}"
    try Data(commented.utf8).write(to: system.appendingPathComponent("com.example.host.json"))
    XCTAssertEqual(registry().sync().removed, ["com.example.host"])
  }

  func testCommentStrippingKeepsStrings() throws {
    let text = #"{"a": "x//y", /* note */ "b": "/*z*/", "c": "q\"//"} // end"#
    let object = try XCTUnwrap(NativeMessagingHostRegistry.chromiumJSONObject(Data(text.utf8)))
    XCTAssertEqual(object["a"] as? String, "x//y")
    XCTAssertEqual(object["b"] as? String, "/*z*/")
    XCTAssertEqual(object["c"] as? String, "q\"//")
    XCTAssertNil(NativeMessagingHostRegistry.chromiumJSONObject(Data(#"{"a": 1} /* never closed"#.utf8)), "Chromium rejects it")
    XCTAssertNil(NativeMessagingHostRegistry.chromiumJSONObject(#"{"a": 1}"#.data(using: .utf16)!), "Chromium reads UTF-8 only")
    XCTAssertTrue(NativeMessagingHostRegistry.isValidOrigin("chrome-extension://127.0.0.1/"), "a valid IPv4 host parses")
  }

  func testStandardRegistryUsesTheEngineFolderAndChromeFirst() {
    let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)
    let r = NativeMessagingHostRegistry.standard(chromiumUserDataDirectory: URL(fileURLWithPath: "/data/Chromium", isDirectory: true), homeDirectory: home)
    XCTAssertEqual(r.destination.path, "/data/Chromium/NativeMessagingHosts")
    XCTAssertEqual(r.sources.first?.directory.path, "/Users/someone/Library/Application Support/Google/Chrome/NativeMessagingHosts")
    XCTAssertTrue(r.sources.contains { $0.directory.path == "/Library/Google/Chrome/NativeMessagingHosts" })
    XCTAssertEqual(r.systemDirectory?.path, "/Library/Application Support/Chromium/NativeMessagingHosts")
    let bitwarden = r.knownHosts.first { $0.name == "com.8bit.bitwarden" }
    XCTAssertEqual(bitwarden?.executables.first, "/Applications/Bitwarden.app/Contents/MacOS/desktop_proxy")
    XCTAssertTrue(bitwarden?.allowedOrigins.contains("chrome-extension://nngceckbapebfimnlniiiahkandclblb/") ?? false, "Chrome Web Store extension")
  }
}
