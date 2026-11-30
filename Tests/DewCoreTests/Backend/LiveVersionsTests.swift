import Foundation
import XCTest
@testable import DewCore

/// Version history (`LiveVersions.swift`): the list Settings shows, the Mac restoring's add-back to its private
/// workspaces, and a restore reaching another Mac.
@MainActor
final class LiveVersionsTests: XCTestCase {
  // MARK: The list

  private let now = 1_795_000_000_000.0
  private let minute = 60_000.0
  private let hour = 3_600_000.0
  private let day = 86_400_000.0

  private func version(_ id: String, ago: Double, hash: String, kind: String = "copy", pages: Int = 3) -> LiveVersion {
    LiveVersion(id: id, at: now - ago, kind: kind, workspaces: 2, pages: pages, hash: hash)
  }

  func testTheListTakesEachBucketsNewestCopyFoldsTheSameSidebarAndLeavesOutToday() {
    let list = LiveVersionList(
      now: now, current: .init(workspaces: 2, pages: 9, hash: "now"),
      recent: [
        // 5 minutes back: the same as now, so not listed.
        LiveVersion(id: "d1", at: now - 6 * minute, kind: "delta", workspaces: 2, pages: 9, hash: "now", minutes: 5),
        LiveVersion(id: "d2", at: now - 20 * minute, kind: "delta", workspaces: 2, pages: 8, hash: "h7", minutes: 15),
        LiveVersion(id: "v1", at: now - 90 * minute, workspaces: 2, pages: 3, hash: "h1", minutes: 30),
      ],
      versions: [
        version("r1", ago: 2 * minute, hash: "h5", kind: "restore"),
        version("v1", ago: 90 * minute, hash: "h1"),
        version("v2", ago: 3 * hour, hash: "h2"),
        // The same sidebar as v1: folded into it.
        version("v3", ago: 3 * hour + 30 * minute, hash: "h1"),
        version("v4", ago: 2 * day, hash: "h4"),
        version("v5", ago: 9 * day, hash: "h6"),
      ])
    let entries = VersionHistory.entries(list)
    XCTAssertEqual(entries.map(\.id), ["r1", "d2", "v1", "v2", "v4", "v5"])
    XCTAssertEqual(entries.map(\.ago), ["2 minutes ago", "20 minutes ago", "1 hour ago", "3 hours ago", "2 days ago", "9 days ago"])
    XCTAssertEqual(entries.first?.kind, .beforeRestore)
    // The 7 days ago bucket takes the newest copy at or before it, however old: nothing changed after it.
    XCTAssertEqual(entries.last?.date, Date(timeIntervalSince1970: (now - 9 * day) / 1000))
  }

  func testACopyBeforeAResetIsListedAtOnceAndAnAccountWithNothingEarlierListsNothing() {
    let reset = LiveVersionList(now: now, current: .init(workspaces: 0, pages: 0, hash: "empty"), recent: [],
                                versions: [version("x", ago: 10_000, hash: "h", kind: "reset")])
    XCTAssertEqual(VersionHistory.entries(reset).map(\.ago), ["Just now"])
    XCTAssertEqual(VersionHistory.entries(reset).first?.kind, .beforeReset)
    let same = LiveVersionList(now: now, current: .init(workspaces: 2, pages: 3, hash: "h"), recent: [],
                               versions: [version("a", ago: 2 * hour, hash: "h")])
    XCTAssertEqual(VersionHistory.entries(same), [])
  }

  func testEntriesSayTheirTimeHowLongAgoAndWhatTheyHold() {
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(identifier: "UTC")!
    let locale = Locale(identifier: "en_US_POSIX")
    let today = Date(timeIntervalSince1970: 1_794_927_900) // 2026-11-17 15:05 UTC, a Tuesday
    let entry = VersionHistoryEntry(id: "a", date: today.addingTimeInterval(-300), ago: "5 minutes ago", kind: .point, workspaces: 6, pages: 52)
    // The formatter puts a narrow no-break space before PM.
    func title(_ e: VersionHistoryEntry) -> String {
      VersionHistory.title(e, now: today, calendar: utc, locale: locale).replacingOccurrences(of: "\u{202F}", with: " ")
    }
    XCTAssertEqual(title(entry), "3:00 PM · 5 minutes ago")
    let earlier = VersionHistoryEntry(id: "b", date: today.addingTimeInterval(-2 * 86_400), ago: "2 days ago", kind: .beforeRestore,
                                      workspaces: 1, pages: 1)
    XCTAssertEqual(title(earlier), "Sun 3:05 PM · 2 days ago")
    XCTAssertEqual(VersionHistory.subtitle(entry), "6 workspaces, 52 pages")
    XCTAssertEqual(VersionHistory.subtitle(earlier), "Before restore · 1 workspace, 1 page")
  }

  // MARK: Restoring

  func testAddBackPutsTheVersionsPagesIntoThisMacsPrivateCopyOnlyAndNothingGoesUp() async throws {
    let server = FakeLiveServer()
    let a = await LiveMac("mac-a", server: server)
    let secret = Fixture.workspace("Secret", in: a.library)
    secret.isPrivate = true
    let kept = Fixture.tab("https://kept.example", title: "Kept here", in: secret)
    let normal = Fixture.workspace("Work", in: a.library)
    try await a.start()

    let folder = UUID(), divider = UUID(), back = UUID(), child = UUID(), elsewhere = UUID()
    let ws = LiveValue(secret.id)
    let added = a.live.addBack([
      .init(collection: "folder", id: folder.uuidString, fields: ["workspace": ws, "name": .string("Reading"), "collapsed": .bool(false)]),
      .init(collection: "divider", id: divider.uuidString, fields: ["folder": LiveValue(folder), "name": .string("Later"), "order": .number(1)]),
      .init(collection: "page", id: back.uuidString, fields: ["workspace": ws, "url": .string("https://back.example"), "title": .string("Back"),
                                                               "order": .number(-1), "folder": LiveValue(folder), "divider": LiveValue(divider)]),
      .init(collection: "page", id: child.uuidString, fields: ["workspace": ws, "url": .string("https://child.example"), "title": .string("Child"),
                                                                "order": .number(5), "parent": LiveValue(back)]),
      // Already here (in its new place): neither duplicated nor moved.
      .init(collection: "page", id: kept.id.uuidString, fields: ["workspace": ws, "title": .string("Old title"), "order": .number(99)]),
      // A workspace that isn't private here: not this function's to change.
      .init(collection: "page", id: elsewhere.uuidString, fields: ["workspace": LiveValue(normal.id), "title": .string("Elsewhere")]),
    ])
    XCTAssertEqual(added, 4)
    XCTAssertEqual(Set(secret.tabs.map(\.title)), ["Back", "Kept here", "Child"])
    XCTAssertEqual(secret.tabs.first?.title, "Back", "in its old place, by its order")
    XCTAssertEqual(kept.title, "Kept here")
    let page = try XCTUnwrap(secret.tabs.first { $0.id == back })
    XCTAssertEqual(page.folderID, folder)
    XCTAssertEqual(page.dividerID, divider)
    XCTAssertEqual(secret.tabs.first { $0.id == child }?.parent?.id, back)
    XCTAssertEqual(secret.folder(withID: folder)?.dividers.map(\.name), ["Later"])
    XCTAssertTrue(normal.tabs.isEmpty)

    // Private workspaces never sync: nothing of it reaches the server.
    try await a.round()
    for id in [back, child, kept.id] { XCTAssertNil(server.row("page", id.uuidString)) }
    XCTAssertNil(server.row("folder", folder.uuidString))
    XCTAssertNil(server.row("workspace", secret.id.uuidString))
  }

  func testALongRestoresAnswerIsReadPastItsKeepAliveSpacesAndAnErrorInItIsAnError() async throws {
    let server = FakeLiveServer()
    let a = await LiveMac("mac-a", server: server)
    let work = Fixture.workspace("Work", in: a.library)
    Fixture.tab("https://one.example", title: "One", in: work)
    try await a.start()
    let version = server.snapshot()
    server.restoreStreams = true
    let result = try await a.live.restoreVersion(version)
    XCTAssertEqual(result.workspaces, 1)
    server.restoreFailsLate = true
    do {
      try await a.live.restoreVersion(version)
      XCTFail("an error body is an error")
    } catch DewAPIError.http(_, let message) {
      XCTAssertEqual(message, "The restore was interrupted.")
    }
  }

  func testARestoreRewindsTheOtherMacAPageOpenThereKeepsItsAddressAndANewerPageCloses() async throws {
    let server = FakeLiveServer()
    let a = await LiveMac("mac-a", server: server)
    let b = await LiveMac("mac-b", server: server)
    let work = Fixture.workspace("Work", in: a.library)
    let one = Fixture.tab("https://one.example", title: "One", in: work)
    let two = Fixture.tab("https://two.example", title: "Two", in: work)
    try await a.start()
    try await b.start()
    let version = server.snapshot()

    // On B since then: the open page navigates and moves to the end, a new page and a new workspace with a rule.
    let bOne = try XCTUnwrap(b.page("One")), bWork = try XCTUnwrap(b.workspace("Work"))
    b.loaded = [bOne.id]
    bOne.url = URL(string: "https://one.example/next")!
    bWork.removeFromTabs(bOne)
    bWork.insertIntoTabs(bOne, at: bWork.tabs.count)
    let newer = Fixture.tab("https://new.example", title: "New", in: bWork)
    let later = Fixture.workspace("Later", in: b.library)
    try await b.round()
    try await a.round()
    XCTAssertEqual(a.workspace("Work")?.tabs.map(\.title), ["Two", "One", "New"])
    a.library.saveLinkRule(LinkRule(text: "later.example", workspaceID: later.id))
    try await a.round()
    // B, offline, renames a page before the restore: its edit goes up after it, and loses.
    server.offline = true
    try XCTUnwrap(b.page("Two")).overriddenTitle = "Renamed offline"
    try await b.round()
    server.offline = false
    // The server's clock at the restore: after B's offline edit.
    b.clock += 10
    server.restoreTime = b.clock * 1000

    let result = try await a.live.restoreVersion(version)
    XCTAssertEqual(result.removed, [later.id.uuidString])
    // As if the person deleted it: the rules of a workspace the restore removed go.
    XCTAssertTrue(a.library.linkRules.allSatisfy { $0.workspaceID != later.id })
    XCTAssertEqual(a.workspace("Work")?.tabs.map(\.title), ["One", "Two"])
    XCTAssertEqual(a.page("One")?.url?.absoluteString, "https://one.example")
    XCTAssertNil(a.workspace("Later"))

    try await b.round()
    try await b.round()
    XCTAssertEqual(b.workspace("Work")?.tabs.map(\.id), [one.id, two.id])
    XCTAssertNil(b.library.tab(withID: newer.id))
    XCTAssertNil(b.workspace("Later"))
    // Open on B: it keeps showing where it went.
    XCTAssertEqual(b.page("One")?.url?.absoluteString, "https://one.example/next")
    XCTAssertNil(b.page("Two")?.overriddenTitle)
    XCTAssertEqual(server.restores, 1)
  }
}
