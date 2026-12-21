import AppKit
import XCTest
@testable import DewCore

/// Show me on Dew team replies (`ReportShow`): what the server may name is this version's own list, and a thread keeps
/// its text whatever its buttons hold.
@MainActor
final class ReportShowTests: XCTestCase {
  static var repositoryRoot: URL { TestCheckout.root }

  /// The mock's copy, which a checkout without the server has too.
  static var mockTargetsFile: URL { repositoryRoot.appendingPathComponent("scripts/mock-dew/showTargets.json") }

  /// The server's copy, where this checkout has the server: its own folder, or `Private/`'s.
  static var serverTargetsFile: URL? {
    ["Private/server", "server"].lazy.map { repositoryRoot.appendingPathComponent($0) }
      .first { FileManager.default.fileExists(atPath: $0.path) }?
      .appendingPathComponent("convex/lib/showTargets.json")
  }

  /// Every copy this checkout has: the mock's, and the server's when the server is here.
  static var targetsFiles: [URL] { [mockTargetsFile] + (serverTargetsFile.map { [$0] } ?? []) }

  /// The bundled guides, read from the sources (the test bundle doesn't carry the app's resources).
  static func guides() throws -> [Guide] {
    let folder = repositoryRoot.appendingPathComponent("Sources/DewApp/Resources/Help")
    let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
      .filter { $0.lastPathComponent.hasPrefix("guide-") && $0.pathExtension == "json" }
    return try files.map { try JSONDecoder().decode(Guide.self, from: Data(contentsOf: $0)) }.sorted { $0.id < $1.id }
  }

  /// The file the server and the mock check `show` against, as this version writes it.
  static func expectedTargets() throws -> Data {
    struct Anchor: Encodable { let id, name, description, place: String }
    struct GuideRow: Encodable { let id, title: String }
    /// How wide a button's title may be (`ReportShow.titleRoom`), measured by `advances` from space (32) on.
    struct TitleFit: Encodable { let room: Double; let advances: [Double]; let otherAdvance: Double }
    struct File: Encodable {
      let about: String
      let anchors: [Anchor]
      let guides: [GuideRow]
      let titleFit: TitleFit
      /// Update Dew's id: its title is its name alone too, and it takes no note (no card shows one).
      let update: String
    }
    let file = File(
      about: "What a Dew team reply's Show me may name. Written from the app's UIAnchors and Settings' rows by "
        + "Tests/DewCoreTests/Backend/ReportShowTests.swift: run it with UPDATE_SHOW_TARGETS=1 to rewrite it. Don't edit by hand.",
      anchors: ReportShow.targets.map { Anchor(id: $0.id, name: $0.name, description: $0.description, place: $0.place) },
      guides: try guides().map { GuideRow(id: $0.id, title: $0.title) },
      titleFit: TitleFit(room: ReportShow.titleRoom, advances: ReportShow.advances, otherAdvance: ReportShow.otherAdvance),
      update: ReportShow.updateID)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    var data = try encoder.encode(file)
    data.append(0x0A)
    return data
  }

  /// A control or guide renamed or added in the app changes what the server and the mock take: their files must follow,
  /// or a reply naming it is refused (or, the other way, offers what the app can't show). A mismatch writes the expected
  /// file under `artifacts/` (a run on another Mac copies it back); `UPDATE_SHOW_TARGETS=1` rewrites every copy.
  func testTheServersListIsThisVersionsTargets() throws {
    let expected = try Self.expectedTargets()
    // A build without Dew's private side has fewer targets (Settings › AI's rows are Dew's own), places some elsewhere,
    // and has no server: the mock's copy, which Dew's build writes, must still name every one of this build's targets
    // as this build does (what the mock checks: an anchor's id and name, a guide's id and title), at the same title room.
    guard DewExtras.core != nil else {
      let mock = try Self.rows(Data(contentsOf: Self.mockTargetsFile)), mine = try Self.rows(expected)
      for key in ["anchors", "guides"] {
        let theirs = Set(mock[key] ?? []), ours = Set(mine[key] ?? [])
        XCTAssertTrue(ours.isSubset(of: theirs), "the mock's copy lacks these \(key): \(ours.subtracting(theirs).sorted())")
      }
      XCTAssertEqual(mock["titleFit"], mine["titleFit"], "the title room and advances")
      return
    }
    if ProcessInfo.processInfo.environment["UPDATE_SHOW_TARGETS"] == "1" {
      for file in Self.targetsFiles { try expected.write(to: file) }
      return
    }
    let stale = Self.targetsFiles.filter { (try? Data(contentsOf: $0)) != expected }
    if !stale.isEmpty {
      let out = Self.repositoryRoot.appendingPathComponent("artifacts/showTargets.expected.json")
      try? FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
      try? expected.write(to: out)
      // Also in the failure itself, for a run whose files don't come back (another Mac's): SHOW-TARGETS <base64>.
      let names = stale.map { $0.path.replacingOccurrences(of: Self.repositoryRoot.path + "/", with: "") }
      XCTFail("\(names.joined(separator: " and ")) stale: run ReportShowTests with UPDATE_SHOW_TARGETS=1 (expected written to \(out.path)) "
        + "SHOW-TARGETS \(expected.base64EncodedString())")
    }
  }

  /// A targets file's rows as the mock reads them, as comparable text: each anchor's id and name, each guide's id and
  /// title, and the title fit's JSON.
  static func rows(_ data: Data) throws -> [String: [String]] {
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    func pairs(_ value: Any?, _ label: String) -> [String] {
      (value as? [[String: Any]] ?? []).map { "\($0["id"] ?? "") = \($0[label] ?? "")" }
    }
    let fit = (object["titleFit"]).flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]) }
    return ["anchors": pairs(object["anchors"], "name"), "guides": pairs(object["guides"], "title"),
            "titleFit": fit.map { [String(decoding: $0, as: UTF8.self)] } ?? []]
  }

  /// A title the server lets through fits its button (design rule K3: never cut): `advances` is never narrower than the buttons'
  /// font, character by character, and a title's sum is never narrower than the text. A macOS whose font is wider
  /// fails here, and the table (and the server's file) follow it.
  func testATitleThatFitsByTheTableFitsOnScreen() {
    let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
    func width(_ s: String) -> Double { Double((s as NSString).size(withAttributes: [.font: font]).width) }
    XCTAssertEqual(ReportShow.advances.count, 95)
    for (i, advance) in ReportShow.advances.enumerated() {
      let c = String(UnicodeScalar(UInt8(i + 32)))
      XCTAssertLessThanOrEqual(width(c), advance + 0.05, "\(c) is wider than its advance")
    }
    // Any other character, an emoji among them, takes no more than `otherAdvance`.
    XCTAssertGreaterThanOrEqual(ReportShow.otherAdvance, ReportShow.advances.max() ?? 0)
    for other in ["😀", "👍🏽", "é", "’", "漢"] {
      XCTAssertLessThanOrEqual(width(other), ReportShow.otherAdvance * Double(other.unicodeScalars.count), other)
    }
    for title in ["Show me", "Link address", "New workspace", "Pinned pages first", "AVAWATToYo", "Let's try it"] {
      XCTAssertLessThanOrEqual(width(title), ReportShow.titleWidth(title) + 0.05, title)
    }
  }

  /// Every target can be found where it's said to be: an anchor guides know, opened by a command that only shows.
  func testEveryTargetIsAnAnchorAndOpensOnlyByShowing() {
    let targets = ReportShow.targets
    XCTAssertGreaterThan(targets.count, 60)
    for target in targets where target.opener != .checkForUpdates {
      XCTAssertNotNil(UIAnchors.describe(target.id.replacingOccurrences(of: "{front}", with: "x")), target.id)
      if case .command(let command) = target.opener {
        XCTAssertTrue(Guide.showingCommands.contains(command) || command == "lazySearch", "\(target.id) opens with \(command)")
      }
    }
    // The person's own settings are the team's to point at too (a point changes nothing); a page's own rows other than
    // the one in front aren't.
    XCTAssertNotNil(ReportShow.target("settings.ai"))
    XCTAssertNotNil(ReportShow.target("settings.command-line"))
    XCTAssertNotNil(ReportShow.target("preferences.category.Account"))
    XCTAssertNil(ReportShow.target("tabRow.lock.{front}"))
    XCTAssertNil(ReportShow.target("report.send"))
    // Nor Plan & usage while billing is off: Settings opens General in its place.
    XCTAssertNil(ReportShow.target("preferences.find.buy-credits"))
    XCTAssertNil(ReportShow.target("preferences.category.Plan & usage"))
    XCTAssertEqual(ReportShow.target("settings.preview-links")?.opener, .settings(.pagesAndLinks))
    XCTAssertEqual(ReportShow.target("sidebar.tidy")?.opener, ReportShow.Opener.onScreen)
    // Update Dew is the one target that isn't a control: it runs Check for updates.
    XCTAssertEqual(targets.filter { $0.opener == .checkForUpdates }.map(\.id), [ReportShow.updateID])
  }

  /// Update Dew says so alone and among several (Show me's "Show me" would say nothing about it), unless the team
  /// labeled it.
  func testUpdateDewSaysSoAloneAndAmongSeveral() {
    let update = DewReportShow(.anchor(ReportShow.updateID))
    XCTAssertTrue(update.isKnown)
    XCTAssertEqual(ReportShow.buttonTitle(update, among: 1), "Update Dew")
    XCTAssertEqual(ReportShow.buttonTitle(update, among: 2), "Update Dew")
    XCTAssertEqual(ReportShow.buttonTitle(DewReportShow(.anchor(ReportShow.updateID), label: "Get the fix"), among: 1), "Get the fix")
    XCTAssertEqual(ReportShow.buttonTitle(DewReportShow(.anchor("settings.preview-links")), among: 1), "Show me")
  }

  /// A thread from a newer server: a button of a kind this version doesn't know, or one that's malformed, drops only
  /// that button; an id this version doesn't have stays in `show` but not in `knownShow`.
  func testAThreadKeepsItsTextWhateverItsButtonsHold() throws {
    let json: [String: Any] = [
      "author": "dew", "text": "It's in Settings › Pages & Links.", "at": 1_700_000_000_000,
      "show": [["anchor": "settings.preview-links", "note": "Turn this on."], ["page": "dew://somewhere"], ["guide": "keep-a-page", "label": "Pin it"],
               ["anchor": "settings.from-the-future"]],
    ]
    let message = try JSONDecoder().decode(DewReportMessage.self, from: JSONSerialization.data(withJSONObject: json))
    XCTAssertEqual(message.text, "It's in Settings › Pages & Links.")
    XCTAssertEqual(message.show.map(\.target), [.anchor("settings.preview-links"), .guide("keep-a-page"), .anchor("settings.from-the-future")])
    XCTAssertEqual(message.show.first?.note, "Turn this on.")
    XCTAssertEqual(message.knownShow.map(\.target).first, .anchor("settings.preview-links"))
    XCTAssertFalse(message.knownShow.contains { $0.target == .anchor("settings.from-the-future") })

    var broken = json
    broken["show"] = "not a list"
    XCTAssertEqual(try JSONDecoder().decode(DewReportMessage.self, from: JSONSerialization.data(withJSONObject: broken)).show, [])
    // The person's own messages never carry buttons.
    var mine = json
    mine["author"] = "person"
    XCTAssertEqual(try JSONDecoder().decode(DewReportMessage.self, from: JSONSerialization.data(withJSONObject: mine)).show, [])
  }

  /// When a Settings row isn't on screen, the card says when it shows.
  func testTheCardSaysWhenAMissingRowShows() {
    XCTAssertEqual(ReportShow.missingNote("settings.pinned-pages-first"), "Keep pinned pages on top shows with \(Preferences.classicSidebarTitle()) on.")
    XCTAssertEqual(ReportShow.missingNote("settings.unload-after"), "Unload after shows with Unload unused pages on.")
  }
}
