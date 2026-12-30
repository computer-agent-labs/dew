import XCTest
@testable import DewCore

/// Help's reports: the wire shapes, the person's words for each status, what a crash report loses before it's sent, and
/// the store's notices.
@MainActor
final class ReportsTests: XCTestCase {
  static func reportJSON(number: Int = 1, kind: String = "problem", status: String = "received", updatedAt: Double = 1_000,
                         unread: Bool = false, fixedInBuild: Int? = nil, closedReason: String? = nil) -> [String: Any] {
    ["id": "tk_\(number)", "code": code(number), "number": number, "kind": kind, "title": "Pages go blank", "text": "Pages go blank after the Mac wakes.", "status": status,
     "closedReason": closedReason as Any? ?? NSNull(), "fixedInBuild": fixedInBuild as Any? ?? NSNull(), "createdAt": 500.0 + Double(number),
     "updatedAt": updatedAt, "unread": unread, "app": ["version": "0.0.40 (41)", "build": 41],
     "mac": ["model": "Mac14,6, Apple M3 Pro, 36 GB", "macOS": "26.1"], "attachments": [] as [Any]]
  }

  /// Report `n`'s code in these tests: DEW-0007 for 7 (digits are code characters too).
  static func code(_ n: Int) -> String { "DEW-" + String(format: "%04d", n) }
  private func c(_ n: Int) -> String { Self.code(n) }

  private func makeStore(_ transport: FakeDewTransport, token: String? = "dew_t", account: String? = "u_1",
                         defaults: UserDefaults? = nil) -> (ReportsStore, UserDefaults) {
    let defaults = defaults ?? UserDefaults(suiteName: TestDefaults.name("ReportsTests-"))!
    let api = DewAPIClient(config: DewTestConfig.config, transport: transport)
    return (ReportsStore(api: api, token: { token }, accountID: { account }, defaults: defaults), defaults)
  }

  // MARK: Kept for Try again

  /// A report or answer that didn't go keeps its pictures' copies on disk for Try again: handed over once, gone when its
  /// toast goes (`dropKept`), when another keep takes its key, and when the account goes (`clear`).
  func testKeptCopiesAreHandedOverOnceAndGoWithTheirToastOrTheAccount() throws {
    let (store, _) = makeStore(FakeDewTransport())
    var cleared = 0
    store.onCleared = { cleared += 1 }
    func copy(_ name: String) throws -> DewReportMedia {
      let folder = DewReportMediaPrep.newFolder()
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let file = folder.appendingPathComponent(name)
      try Data([1, 2, 3]).write(to: file)
      return DewReportMedia(kind: .picture, name: name, contentType: "image/png", file: file, bytes: 3, sha256: String(repeating: "a", count: 64))
    }
    func exists(_ media: DewReportMedia) -> Bool { FileManager.default.fileExists(atPath: media.file.path) }

    let taken = try copy("taken.png")
    store.keepMedia([taken], for: "problem")
    XCTAssertEqual(store.takeKept("problem").map(\.file), [taken.file], "handed over")
    XCTAssertTrue(exists(taken), "with its copy, now the taker's")
    XCTAssertTrue(store.takeKept("problem").isEmpty, "once")
    DewReportMediaPrep.removeFolder(taken.file.deletingLastPathComponent())

    let dropped = try copy("dropped.png")
    store.keepMedia([dropped], for: "thread.DEW-0001")
    store.dropKept("thread.DEW-0001")
    XCTAssertFalse(exists(dropped), "its toast went: the copy goes")

    let first = try copy("first.png"), second = try copy("second.png")
    store.keepMedia([first], for: "idea")
    store.keepMedia([second], for: "idea")
    XCTAssertFalse(exists(first), "kept again under its key: the earlier copy goes")

    store.clear()
    XCTAssertFalse(exists(second), "signed out: what was kept goes")
    XCTAssertTrue(store.keptMedia.isEmpty)
    XCTAssertEqual(cleared, 1, "and the app's part is told")
  }

  // MARK: Wire

  func testSendPostsExactlyWhatTheSheetShowed() async throws {
    let transport = FakeDewTransport()
    transport.set("POST", "/v1/tickets", .json(["ticket": Self.reportJSON(number: 7)], status: 201))
    let (store, _) = makeStore(transport)
    store.drafts[.problem] = "draft"
    let submission = DewReportSubmission(kind: .problem, text: "Pages go blank", app: .init(version: "0.0.40 (41)", build: 41),
                                         mac: .init(model: "Mac14,6", macOS: "26.1"),
                                         attachments: [DewReportAttachment(kind: .crash, name: "Dew.ips", text: "{}"),
                                                       DewReportAttachment(kind: .minidump, name: "a.dmp", data: Data([0, 1, 2]))])
    let report = try await store.send(submission)
    XCTAssertEqual(report.code, "DEW-0007")
    XCTAssertNil(store.drafts[.problem], "a sent report's draft goes")
    XCTAssertEqual(store.reports.map(\.code), [c(7)])
    let request = try XCTUnwrap(transport.requests("POST", "/v1/tickets").first)
    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer dew_t")
    let body = try XCTUnwrap(request.jsonBody)
    XCTAssertEqual(Set(body.keys), ["kind", "text", "app", "mac", "attachments"])
    XCTAssertEqual(body["kind"] as? String, "problem")
    let attachments = try XCTUnwrap(body["attachments"] as? [[String: Any]])
    XCTAssertEqual(attachments.map { $0["kind"] as? String }, ["crash", "minidump"])
    XCTAssertEqual(attachments[0]["name"] as? String, "Dew.ips")
    XCTAssertEqual(attachments[0]["text"] as? String, "{}")
    XCTAssertNil(attachments[0]["base64"])
    XCTAssertEqual(attachments[1]["base64"] as? String, "AAEC", "a crash dump goes as base64")
    XCTAssertNil(attachments[1]["text"])
  }

  func testAnIdeaSendsNoFiles() async throws {
    let transport = FakeDewTransport()
    transport.set("POST", "/v1/tickets", .json(["ticket": Self.reportJSON(kind: "idea")], status: 201))
    let (store, _) = makeStore(transport)
    _ = try await store.send(DewReportSubmission(kind: .idea, text: "Pin a page everywhere", app: .init(version: "Development", build: 0),
                                                 mac: .init(model: "Mac", macOS: "26.1")))
    let body = try XCTUnwrap(transport.requests("POST", "/v1/tickets").first?.jsonBody)
    XCTAssertNil(body["crashReport"])
    XCTAssertEqual((body["attachments"] as? [Any])?.count, 0)
  }

  func testSignedOutSendsNothing() async {
    let transport = FakeDewTransport()
    let (store, _) = makeStore(transport, token: nil)
    do {
      _ = try await store.send(DewReportSubmission(kind: .idea, text: "x", app: .init(version: "v", build: 1), mac: .init(model: "m", macOS: "26")))
      XCTFail("sent while signed out")
    } catch {}
    await store.refresh()
    XCTAssertTrue(transport.requests.isEmpty)
  }

  func testAReportIsNamedByItsCodeAndAServerBeforeCodesStillReads() throws {
    let coded = try JSONDecoder().decode(DewReport.self, from: JSONSerialization.data(withJSONObject: Self.reportJSON(number: 7)))
    XCTAssertEqual(coded.code, "DEW-0007")
    XCTAssertEqual(coded.ref, "DEW-0007")
    XCTAssertEqual(coded.key, "tk_7")
    // A server from before codes: no code, no id.
    var old = Self.reportJSON(number: 12)
    old["code"] = nil
    old["id"] = nil
    let numbered = try JSONDecoder().decode(DewReport.self, from: JSONSerialization.data(withJSONObject: old))
    XCTAssertEqual(numbered.code, "DEW-12")
    XCTAssertEqual(numbered.ref, "12")
    XCTAssertEqual(numbered.key, "DEW-12")
  }

  /// A server that hasn't yet given an old report its code: it comes with `code: null` and its number.
  static func unmigratedJSON(_ number: Int, updatedAt: Double = 1_000, unread: Bool = false, status: String = "received") -> [String: Any] {
    var json = reportJSON(number: number, status: status, updatedAt: updatedAt, unread: unread)
    json["code"] = NSNull()
    return json
  }

  func testAReportTheMigrationHasntReachedIsAskedForByItsNumber() async throws {
    let transport = FakeDewTransport()
    transport.set("GET", "/v1/tickets", .json(["tickets": [Self.unmigratedJSON(12, updatedAt: 2_000, unread: true)], "unread": 1]))
    transport.set("GET", "/v1/tickets/12", .json(["ticket": Self.unmigratedJSON(12, updatedAt: 2_000, unread: true),
                                                  "messages": [["author": "dew", "text": "Which site?", "at": 2_000.0]]]))
    transport.set("POST", "/v1/tickets/12/seen", .json(["ticket": Self.unmigratedJSON(12, updatedAt: 2_000)]))
    transport.set("POST", "/v1/tickets/12/messages", .json(["ticket": Self.unmigratedJSON(12, updatedAt: 3_000), "messages": [] as [Any]]))
    transport.set("DELETE", "/v1/tickets/12/attachments", .json(["ticket": Self.unmigratedJSON(12, updatedAt: 3_000)]))
    let (store, _) = makeStore(transport)
    await store.refresh()
    XCTAssertEqual(store.reports.map(\.code), ["DEW-12"])
    XCTAssertEqual(store.reports.map(\.key), ["tk_12"])
    let thread = try await store.thread("DEW-12")
    XCTAssertEqual(thread.messages.map(\.text), ["Which site?"])
    XCTAssertFalse(thread.ticket.unread)
    XCTAssertEqual(transport.requests("POST", "/v1/tickets/12/seen").count, 1)
    _ = try await store.reply("DEW-12", text: "On wake.")
    XCTAssertEqual(transport.requests("POST", "/v1/tickets/12/messages").count, 1)
    _ = try await store.deleteAttachments("DEW-12")
    XCTAssertEqual(transport.requests("DELETE", "/v1/tickets/12/attachments").count, 1)
  }

  func testTheMigrationRaisesNoNoticeForAReportAlreadyNoticed() async {
    let transport = FakeDewTransport()
    let (store, _) = makeStore(transport)
    var notices: [String] = []
    store.onNotice = { notices.append($0.code) }
    // A look before the migration, then a change, noticed once.
    transport.set("GET", "/v1/tickets", .json(["tickets": [Self.unmigratedJSON(12)], "unread": 0]))
    await store.refresh()
    transport.set("GET", "/v1/tickets", .json(["tickets": [Self.unmigratedJSON(12, updatedAt: 2_000, unread: true, status: "needs_info")], "unread": 1]))
    await store.refresh()
    XCTAssertEqual(notices, ["DEW-12"])
    // The migration gives it a code (and a new number); the id stays.
    var migrated = Self.reportJSON(number: 12, status: "needs_info", updatedAt: 2_000, unread: true)
    migrated["code"] = "DEW-7K2M"
    migrated["number"] = 248_916
    transport.set("GET", "/v1/tickets", .json(["tickets": [migrated], "unread": 1]))
    await store.refresh()
    XCTAssertEqual(store.reports.map(\.code), ["DEW-7K2M"])
    XCTAssertEqual(notices, ["DEW-12"], "the new name isn't a new change")
  }

  func testTheFirstLookAfterCodesIsQuietWhateverWasNoticedByNumber() async {
    let transport = FakeDewTransport()
    let defaults = UserDefaults(suiteName: TestDefaults.name("ReportsTests-"))!
    // What a Mac noticed before codes: by number, under the old key.
    defaults.set(["1": 1_000.0], forKey: "reports.noticed.u_1")
    transport.set("GET", "/v1/tickets", .json(["tickets": [Self.reportJSON(number: 1, status: "needs_info", updatedAt: 1_000, unread: true)], "unread": 1]))
    let (store, _) = makeStore(transport, defaults: defaults)
    var notices: [String] = []
    store.onNotice = { notices.append($0.code) }
    await store.refresh()
    XCTAssertEqual(notices, [], "every report's name changed with codes: no toast for each")
    XCTAssertEqual((defaults.dictionary(forKey: "reports.noticedIDs.u_1") as? [String: Double])?["tk_1"], 1_000)
  }

  func testAnUnknownStatusStillShows() throws {
    var json = Self.reportJSON()
    json["status"] = "triaged_by_robot"
    let data = try JSONSerialization.data(withJSONObject: json)
    let report = try JSONDecoder().decode(DewReport.self, from: data)
    XCTAssertEqual(report.status, .received)
  }

  // MARK: The person's words

  func testStatusWords() throws {
    func report(_ status: String, fixedIn: Int? = nil, reason: String? = nil) throws -> DewReport {
      try JSONDecoder().decode(DewReport.self, from: JSONSerialization.data(withJSONObject: Self.reportJSON(status: status, fixedInBuild: fixedIn, closedReason: reason)))
    }
    XCTAssertEqual(try report("investigating").statusTitle(currentBuild: 41), "Looking into it")
    XCTAssertEqual(try report("needs_info").statusTitle(currentBuild: 41), "Needs your help")
    XCTAssertEqual(try report("fixing").statusTitle(currentBuild: 41), "Being fixed")
    let later = try report("fixed", fixedIn: 44)
    XCTAssertTrue(later.fixArrivesLater(currentBuild: 41))
    XCTAssertFalse(try report("investigating", fixedIn: 44).hasFix(currentBuild: 44), "only a fixed report has the fix")
    XCTAssertEqual(later.statusDetail(currentBuild: 41), "It arrives with your next update.")
    XCTAssertEqual(later.statusDetail(currentBuild: 44), "You have the fix.")
    XCTAssertEqual(try report("closed", reason: "duplicate").statusTitle(currentBuild: 41), "Reported already")
    XCTAssertEqual(try report("closed", reason: "works_as_designed").statusDetail(currentBuild: 41), "This is how Dew works.")
  }

  // MARK: Crash reports

  func testRedactionTakesOutTheHomeFolderUserNameAndMacIds() {
    let ips = """
    {"app_name":"Dew","bundleID":"com.dewbrowser.macos"}
    {"crashReporterKey" : "8A1B-SECRET", "sleepWakeUUID":"WAKE-ID", "bootSessionUUID" : "BOOT-ID", "procPath" : "\\/Users\\/ada\\/Applications\\/Dew.app",
     "path":"/Users/ada/Library/Application Support/Dew", "other":"/Users/adam/x", "owner":"Ada Lovelace",
     "disk":"/Volumes/Ada's Disk/Apps/Dew.app", "escaped":"\\/Volumes\\/Backup 2\\/Dew.app"}
    """
    let out = ReportCrashAttachment.redact(ips, home: "/Users/ada", userName: "ada", fullName: "Ada Lovelace")
    XCTAssertFalse(out.contains("8A1B-SECRET"))
    XCTAssertFalse(out.contains("WAKE-ID"))
    XCTAssertFalse(out.contains("BOOT-ID"))
    XCTAssertFalse(out.contains("Lovelace"))
    XCTAssertFalse(out.contains("Ada's Disk"))
    XCTAssertFalse(out.contains("Backup 2"))
    XCTAssertTrue(out.contains(#""disk":"/Volumes/<volume>/Apps/Dew.app""#))
    XCTAssertTrue(out.contains(#""escaped":"\/Volumes\/<volume>\/Dew.app""#))
    XCTAssertTrue(out.contains(#""crashReporterKey" : "<removed>""#))
    XCTAssertTrue(out.contains(#""procPath" : "~\/Applications\/Dew.app""#))
    XCTAssertTrue(out.contains(#""path":"~/Library/Application Support/Dew""#))
    XCTAssertTrue(out.contains("com.dewbrowser.macos"))
  }

  func testFindsTheNewestCrashReportOfTheLastWeekOnly() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ReportsTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    func write(_ name: String, capture: String, age: TimeInterval) throws {
      let header = #"{"bug_type":"309","bundleID":"com.dewbrowser.macos"}"#
      let body = #"{"pid" : 42, "captureTime" : "\#(capture)", "crashReporterKey" : "KEY"}"#
      let url = folder.appendingPathComponent(name)
      try (header + "\n" + body).write(to: url, atomically: true, encoding: .utf8)
      try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
    }
    try write("Dew-old.ips", capture: "2026-10-01 10:00:00.0000 +0000", age: 9 * 86_400)
    try write("Dew-new.ips", capture: "2026-11-05 14:02:11.0000 +0000", age: 3_600)
    try write("Dew Helper-x.ips", capture: "2026-11-05 15:00:00.0000 +0000", age: 60)
    let found = try XCTUnwrap(ReportCrashAttachment.find(in: [folder], appName: "Dew", appBundleID: "com.dewbrowser.macos",
                                                        home: "/Users/nobody", userName: "nobody"))
    XCTAssertEqual(found.name, "Dew-new.ips")
    XCTAssertFalse(found.redacted.contains("\"KEY\""))
    XCTAssertNil(ReportCrashAttachment.find(in: [folder], appName: "Dew", appBundleID: "com.example.other"))
  }

  func testMacDetailsAreShortAndNameMacOS() {
    let details = ReportDetails.current(info: ["CFBundleShortVersionString": "0.0.40", "CFBundleVersion": "41", "SUFeedURL": "https://x"])
    XCTAssertEqual(details.app, DewReport.App(version: "0.0.40", build: 41))  // the sheet shows the version; the build goes apart
    XCTAssertLessThanOrEqual(details.mac.model.count, 80)
    XCTAssertFalse(details.mac.model.isEmpty)
    XCTAssertTrue(details.macLine.contains("macOS \(details.mac.macOS)"))
    XCTAssertEqual(details.versionLine, "Dew 0.0.40")
  }

  func testTheVersionRowNamesTheFixOnItsTestBuildAndTheReportKeepsTheLabel() {
    let test: [String: Any] = ["CFBundleShortVersionString": "0.0.289", "DewReleaseLabel": "0.0.289-preview.1", "CFBundleVersion": "403.1",
                               "SUFeedURL": "https://x"]
    let preview = DewFix.Preview(label: "0.0.289-preview.1", version: "0.0.289", build: "403.1")
    let tried = DewFix(token: "T", title: "Touch support", state: .waiting, mode: .tryIt, preview: preview)
    let details = ReportDetails.current(info: test, testBuild: tried)
    XCTAssertEqual(details.versionLine, "Dew 0.0.289, test build for Touch support")
    XCTAssertEqual(details.app.version, "0.0.289 (0.0.289-preview.1)", "the server ties the report to the fix by this label")
    // Another test build's fix (a newer one of the link, another link's), or none: it can't tell which.
    var other = tried
    other.preview?.label = "0.0.289-preview.2"
    XCTAssertEqual(ReportDetails.versionLine(info: test, testBuild: other), "Dew 0.0.289, a test build")
    XCTAssertEqual(ReportDetails.versionLine(info: test, testBuild: nil), "Dew 0.0.289, a test build")
    // A way-back from it (403.1.1) and a usual build aren't test builds, though the record is still kept to go back.
    var back = test
    back["CFBundleVersion"] = "403.1.1"
    back["DewReleaseLabel"] = "0.0.289.1"
    XCTAssertEqual(ReportDetails.versionLine(info: back, testBuild: tried), "Dew 0.0.289 (0.0.289.1)")
  }

  func testAFullNameIsTakenOutOnlyAsAWholeNameOfTwoWordsOrMore() {
    let text = #"{"cpu":"Apple M3 Pro","owner":"Ada Lovelace","other":"Ada Lovelaceish"}"#
    let oneWord = ReportCrashAttachment.redact(text, home: "/Users/apple", userName: "apple", fullName: "Apple")
    XCTAssertTrue(oneWord.contains("Apple M3 Pro"), "a one-word name isn't taken out: it would hit the Mac's own words")
    let twoWords = ReportCrashAttachment.redact(text, home: "/Users/ada", userName: "ada", fullName: "Ada Lovelace")
    XCTAssertTrue(twoWords.contains(#""owner":"<user>""#))
    XCTAssertTrue(twoWords.contains("Ada Lovelaceish"), "only as a whole name")
    XCTAssertTrue(twoWords.contains("Apple M3 Pro"))
  }

  func testLengthsAreCountedAsTheServerCountsThem() {
    XCTAssertEqual(DewReportLimits.length("abc"), 3)
    XCTAssertEqual(DewReportLimits.length("🙂"), 2, "an emoji is two UTF-16 code units, as in JavaScript")
    XCTAssertEqual(DewReportLimits.length("é"), 1)
  }

  // MARK: Notices

  func testNoticesAreKeptPerAccount() async {
    let transport = FakeDewTransport()
    let defaults = UserDefaults(suiteName: TestDefaults.name("ReportsTests-"))!
    transport.set("GET", "/v1/tickets", .json(["tickets": [Self.reportJSON(number: 1, updatedAt: 1_000, unread: true)], "unread": 1]))
    let (ada, _) = makeStore(transport, account: "ada", defaults: defaults)
    var notices: [String] = []
    ada.onNotice = { _ in notices.append("ada") }
    await ada.refresh()
    // Another account on this Mac: its first look is quiet too, whatever Ada's store held.
    transport.set("GET", "/v1/tickets", .json(["tickets": [Self.reportJSON(number: 9, updatedAt: 5_000, unread: true),
                                                           Self.reportJSON(number: 10, updatedAt: 5_000, unread: true)], "unread": 2]))
    let (bo, _) = makeStore(transport, account: "bo", defaults: defaults)
    bo.onNotice = { _ in notices.append("bo") }
    await bo.refresh()
    XCTAssertEqual(notices, [])
    bo.clear()
    XCTAssertEqual(bo.reports, [])
    XCTAssertEqual(bo.unread, 0)
  }

  func testANoticeForEachChangeOnceAndNoneOnTheFirstLook() async {
    let transport = FakeDewTransport()
    let (store, defaults) = makeStore(transport)
    var notices: [String] = []
    store.onNotice = { notices.append($0.code) }

    transport.set("GET", "/v1/tickets", .json(["tickets": [Self.reportJSON(number: 1, updatedAt: 1_000, unread: true)], "unread": 1]))
    await store.refresh()
    XCTAssertEqual(notices, [], "the first look on a Mac takes what's there")
    XCTAssertEqual(store.unread, 1)

    transport.set("GET", "/v1/tickets", .json(["tickets": [Self.reportJSON(number: 1, status: "needs_info", updatedAt: 2_000, unread: true),
                                                           Self.reportJSON(number: 2, updatedAt: 1_500)], "unread": 1]))
    await store.refresh()
    XCTAssertEqual(notices, [c(1)])
    await store.refresh()
    XCTAssertEqual(notices, [c(1)], "the same change isn't noticed twice")

    // Another launch (a new store on the same account's settings) doesn't repeat it either.
    let (again, _) = makeStore(transport, defaults: defaults)
    var later: [String] = []
    again.onNotice = { later.append($0.code) }
    await again.refresh()
    XCTAssertEqual(later, [])
    XCTAssertEqual(again.reports.map(\.code), [c(1), c(2)])
  }

  func testOpeningAnUnreadReportMarksItSeen() async throws {
    let transport = FakeDewTransport()
    transport.set("GET", "/v1/tickets/DEW-0003", .json(["ticket": Self.reportJSON(number: 3, updatedAt: 2_000, unread: true),
                                                 "messages": [["author": "dew", "text": "Which site?", "at": 2_000.0]]]))
    transport.set("POST", "/v1/tickets/DEW-0003/seen", .json(["ticket": Self.reportJSON(number: 3, updatedAt: 2_000, unread: false)]))
    let (store, _) = makeStore(transport)
    let thread = try await store.thread(c(3))
    XCTAssertFalse(thread.ticket.unread)
    XCTAssertEqual(thread.messages.map(\.text), ["Which site?"])
    XCTAssertEqual(transport.requests("POST", "/v1/tickets/DEW-0003/seen").count, 1)
  }

  func testNoticeWords() throws {
    let needs = try JSONDecoder().decode(DewReport.self, from: JSONSerialization.data(withJSONObject: Self.reportJSON(status: "needs_info")))
    XCTAssertEqual(ReportsStore.noticeTitle(needs, currentBuild: 41), "The Dew team has a question")
    let fixed = try JSONDecoder().decode(DewReport.self, from: JSONSerialization.data(withJSONObject: Self.reportJSON(status: "fixed")))
    XCTAssertEqual(ReportsStore.noticeTitle(fixed, currentBuild: 41), "Fixed: Pages go blank")
    let looking = try JSONDecoder().decode(DewReport.self, from: JSONSerialization.data(withJSONObject: Self.reportJSON(status: "investigating")))
    XCTAssertEqual(ReportsStore.noticeTitle(looking, currentBuild: 41), "DEW-0001: Looking into it")
    var known = Self.reportJSON(status: "fixed", fixedInBuild: 44)
    known["fixedInVersion"] = "0.0.41"
    let fixedIn = try JSONDecoder().decode(DewReport.self, from: JSONSerialization.data(withJSONObject: known))
    XCTAssertEqual(ReportsStore.noticeTitle(fixedIn, currentBuild: 41), "Fixed in 0.0.41: Pages go blank")
  }

  // MARK: Fixed in an update

  private func report(_ number: Int, kind: String = "problem", status: String = "fixed", build: Int?, version: String? = nil,
                      note: String? = nil, fix: String? = nil) throws -> DewReport {
    var json = Self.reportJSON(number: number, kind: kind, status: status, fixedInBuild: build)
    json["fixedInVersion"] = version ?? NSNull()
    json["fixedNote"] = note ?? NSNull()
    json["fix"] = fix.map { ["token": $0, "state": "nightly"] as [String: Any] } ?? NSNull()
    return try JSONDecoder().decode(DewReport.self, from: JSONSerialization.data(withJSONObject: json))
  }

  func testFixedInAVersionTheAppDoesntHaveYet() throws {
    let fixed = try report(12, build: 44, version: "0.0.41", note: "Pages stay fast after waking from sleep")
    XCTAssertEqual(fixed.fixedInVersion, "0.0.41")
    XCTAssertEqual(fixed.statusTitle(currentBuild: 43), "Fixed in 0.0.41")
    XCTAssertEqual(fixed.statusDetail(currentBuild: 43), "It arrives with your next update.")
    XCTAssertEqual(fixed.statusDetail(currentBuild: 44), "You have the fix.")
    XCTAssertEqual(fixed.statusDetail(currentBuild: nil), "The Dew team fixed it.", "a development build doesn't know")
    XCTAssertFalse(fixed.fixArrivesLater(currentBuild: nil))
    // A reply's Update Dew gives way to "this version has the fix" from the fix's build on (by build, not version).
    XCTAssertFalse(fixed.hasFix(currentBuild: 43))
    XCTAssertTrue(fixed.hasFix(currentBuild: 44))
    XCTAssertTrue(fixed.hasFix(currentBuild: 45))
    XCTAssertFalse(fixed.hasFix(currentBuild: nil), "a development build doesn't know: Update Dew stays")
    XCTAssertEqual(fixed.fixedLine, "Pages stay fast after waking from sleep (DEW-0012)")
    let idea = try report(13, kind: "idea", build: 44, version: "0.0.41")
    XCTAssertEqual(idea.statusTitle(currentBuild: 44), "Added in 0.0.41")
    XCTAssertEqual(idea.statusDetail(currentBuild: 44), "You have it.")
    XCTAssertEqual(idea.fixedLine, "Pages go blank (DEW-0013)", "no note: the person's own title")
    // An older server: no version, no note.
    let plain = try JSONDecoder().decode(DewReport.self, from: JSONSerialization.data(withJSONObject: Self.reportJSON(status: "fixed", fixedInBuild: 44)))
    XCTAssertNil(plain.fixedInVersion)
    XCTAssertEqual(plain.statusTitle(currentBuild: 41), "Fixed")
    let noBuild = try report(14, build: nil)
    XCTAssertEqual(noBuild.statusDetail(currentBuild: 41), "The Dew team fixed it.", "no build: whether this app has it isn't known")
    XCTAssertFalse(noBuild.hasFix(currentBuild: 41), "no fix build: Update Dew stays")
  }

  func testWhatsNewListsWhatWasFixedSinceTheBuildThePersonCameFrom() throws {
    let reports = [
      try report(5, build: 40),                                    // the build they came from: they had it
      try report(6, build: 42, note: "Sidebar keeps its width"),
      try report(7, kind: "idea", build: 44, note: "Pin a page to every workspace"),
      try report(8, build: 45),                                    // a later build than this app
      try report(9, status: "investigating", build: nil),
      try report(4, build: 41, note: "Downloads resume"),          // a build What's new doesn't show (no notes)
    ]
    let shown = DewFixedReports.shown(reports, after: 40, currentBuild: 44)
    XCTAssertEqual(shown.problems.map(\.code), [c(4), c(6)], "the gap's fix (41) too, oldest first")
    XCTAssertEqual(shown.ideas.map(\.code), [c(7)])
    XCTAssertEqual(shown.problems.map(\.fixedLine), ["Downloads resume (DEW-0004)", "Sidebar keeps its width (DEW-0006)"])
    // "Fixed for you": the problems, then the fix links followed; one that is the person's own report shows once.
    let followed = [DewFix(token: "K7Q2M9XR4T", note: "Sidebar keeps its width", build: 42, state: .nightly, mode: .early),
                    DewFix(token: "M3N4P5Q6R7", title: "Video stutters", note: "Videos play smoothly", build: 43, state: .stable, mode: .follow)]
    XCTAssertEqual(shown.forYou(followed: followed),
                   ["Downloads resume (DEW-0004)", "Sidebar keeps its width (DEW-0006)", "Videos play smoothly"])
    // The report's own fix link, followed: once, by its token, whatever each one's line says (or with no line).
    let linked = DewFixedReports.shown([try report(10, build: 42, note: "Tabs wake up fast now", fix: "A1B2C3D4E5"),
                                        try report(11, build: 43, fix: "F6G7H8J9K0")], after: 40, currentBuild: 44)
    let theirs = [DewFix(token: "A1B2C3D4E5", note: "Pages wake up fast now", build: 42, state: .nightly, mode: .follow),
                  DewFix(token: "F6G7H8J9K0", title: "Video stutters", build: 43, state: .nightly, mode: .early),
                  DewFix(token: "M3N4P5Q6R7", note: "Tabs wake up fast now", build: 43, state: .nightly, mode: .follow)]
    XCTAssertEqual(linked.forYou(followed: theirs),
                   ["Tabs wake up fast now (DEW-0010)", "Pages go blank (DEW-0011)", "Tabs wake up fast now"],
                   "another link with the same line is another fix")
    XCTAssertTrue(DewFixedReports.shown(reports, after: nil, currentBuild: 44).isEmpty)
    XCTAssertTrue(DewFixedReports.shown(reports, after: 40, currentBuild: nil).isEmpty, "a development build has no build number")
  }

  func testAFixListedInWhatsNewRaisesNoToastToo() async throws {
    let transport = FakeDewTransport()
    let defaults = UserDefaults(suiteName: TestDefaults.name("ReportsTests-"))!
    var fixedJSON = Self.reportJSON(number: 2, status: "fixed", updatedAt: 3_000, unread: true, fixedInBuild: 44)
    fixedJSON["fixedInVersion"] = "0.0.41"
    transport.set("GET", "/v1/tickets", .json(["tickets": [Self.reportJSON(number: 1, updatedAt: 1_000)], "unread": 0]))
    let (store, _) = makeStore(transport, defaults: defaults)
    await store.refresh()   // the first look takes what's there
    var notices: [String] = []
    store.onNotice = { notices.append($0.code) }
    transport.set("GET", "/v1/tickets", .json(["tickets": [fixedJSON, Self.reportJSON(number: 3, status: "investigating", updatedAt: 3_000, unread: true)], "unread": 2]))
    store.quietFixes = 41...44
    await store.refresh()
    XCTAssertEqual(notices, [c(3)], "the fix is What's new's to say")
    XCTAssertNil(store.quietFixes, "spent by that look")

    // A fix marked after What's new: its toast, even in a build What's new covered.
    var later = Self.reportJSON(number: 4, status: "fixed", updatedAt: 5_000, unread: true, fixedInBuild: 44)
    later["fixedInVersion"] = "0.0.41"
    transport.set("GET", "/v1/tickets", .json(["tickets": [later, fixedJSON], "unread": 2]))
    await store.refresh()
    XCTAssertEqual(notices, [c(3), c(4)], "a fix marked after What's new still toasts")
  }

  /// The fixes-only What's new (an update whose releases had no notes): what it does in each order of things.
  private func fixesStore() async throws -> (ReportsStore, FakeDewTransport, [String: Any]) {
    let transport = FakeDewTransport()
    let defaults = UserDefaults(suiteName: TestDefaults.name("ReportsTests-"))!
    transport.set("GET", "/v1/tickets", .json(["tickets": [Self.reportJSON(number: 1, updatedAt: 1_000)], "unread": 0]))
    let (store, _) = makeStore(transport, defaults: defaults)
    await store.refresh()   // the first look takes what's there
    var fixed = Self.reportJSON(number: 2, status: "fixed", updatedAt: 3_000, unread: true, fixedInBuild: 44)
    fixed["fixedInVersion"] = "0.0.41"
    return (store, transport, fixed)
  }

  func testFixesOnlyWhatsNewOpensWhenTheLookFindsAFix() async throws {
    let (store, transport, fixed) = try await fixesStore()
    var notices: [String] = []
    store.onNotice = { notices.append($0.code) }
    transport.set("GET", "/v1/tickets", .json(["tickets": [fixed], "unread": 1]))
    var shown = 0
    let opened = await store.presentFixes(since: 43, build: 44, ready: { true }, present: { shown += 1 }, wait: {})
    XCTAssertTrue(opened)
    XCTAssertEqual(shown, 1)
    XCTAssertEqual(notices, [], "What's new says it; no toast too")
    XCTAssertNil(store.quietFixes)
  }

  func testAFailedLookLiftsTheQuietSoTheNextLookToasts() async throws {
    let (store, transport, fixed) = try await fixesStore()
    var notices: [String] = []
    store.onNotice = { notices.append($0.code) }
    transport.set("GET", "/v1/tickets", .json(["error": ["code": "oops", "message": "down"]], status: 503))
    var shown = 0
    let opened = await store.presentFixes(since: 43, build: 44, ready: { true }, present: { shown += 1 }, wait: {})
    XCTAssertFalse(opened)
    XCTAssertEqual(shown, 0)
    XCTAssertNil(store.quietFixes, "lifted: the look didn't answer")
    // A fix the person followed came in the update: What's new opens anyway.
    let followed = await store.presentFixes(since: 43, build: 44, followed: true, ready: { true }, present: { shown += 1 }, wait: {})
    XCTAssertTrue(followed)
    XCTAssertEqual(shown, 1)
    transport.set("GET", "/v1/tickets", .json(["tickets": [fixed], "unread": 1]))
    await store.refresh()
    XCTAssertEqual(notices, [c(2)], "the next look toasts the fix")
  }

  func testAModalThatComesUpDuringTheLookIsWaitedFor() async throws {
    let (store, transport, fixed) = try await fixesStore()
    transport.set("GET", "/v1/tickets", .json(["tickets": [fixed], "unread": 1]))
    var checks = 0
    var waits = 0
    var shown = 0
    // Free before the look; a modal up after it for three waits.
    let opened = await store.presentFixes(since: 43, build: 44, ready: { checks += 1; return checks == 1 || waits >= 3 },
                                          present: { shown += 1 }, wait: { waits += 1 })
    XCTAssertTrue(opened)
    XCTAssertEqual(shown, 1, "opened once the modal closed")
    XCTAssertEqual(waits, 3)
  }

  func testNoFixesOpensNothingAndGivingUpLiftsTheQuiet() async throws {
    let (store, transport, fixed) = try await fixesStore()
    var shown = 0
    let nothing = await store.presentFixes(since: 44, build: 45, ready: { true }, present: { shown += 1 }, wait: {})
    XCTAssertFalse(nothing, "no fixes in 45")
    XCTAssertNil(store.quietFixes)
    let followed = await store.presentFixes(since: 44, build: 45, followed: true, ready: { true }, present: { shown += 1 }, wait: {})
    XCTAssertTrue(followed, "a followed fix came in 45: it opens with that")
    shown = 0
    transport.set("GET", "/v1/tickets", .json(["tickets": [fixed], "unread": 1]))
    var notices: [String] = []
    store.onNotice = { notices.append($0.code) }
    var checks = 0
    var waits = 0
    let gaveUp = await store.presentFixes(since: 43, build: 44, ready: { checks += 1; return checks == 1 }, present: { shown += 1 },
                                          attempts: 5, wait: { waits += 1 })
    XCTAssertFalse(gaveUp, "the modal never closed within the attempts")
    XCTAssertEqual(shown, 0)
    XCTAssertNil(store.quietFixes)
    XCTAssertEqual(notices, [c(2)], "found, never shown: its toast after all")
    XCTAssertEqual(waits, 5, "the wait after the look has its own limit")
  }

}
