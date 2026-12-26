import Foundation
import GRDB
import XCTest
@testable import DewCore

/// Unreadable SQLite rows never become deletes on the account or empty cookie sets on other Macs.
/// Two simulated Macs share one in-memory stand-in sync server (`FakeLiveServer`).
@MainActor
final class LiveSyncUnreadTests: XCTestCase {
  private struct Snapshot: Equatable {
    var workspaces: [String]
    var pages: [String]
    var folders: [String]
    var dividers: [String]
    var favorites: [String]
    var profiles: [String]
    var linkRules: [String]
    var tweaks: [String]
    var drawnSymbols: [String]
    var sites: [String]
    var bookmarks: [String]
  }

  private struct Seeded {
    var work: Workspace
    var root: BrowserTab
    var child: BrowserTab
    var inFolder: BrowserTab
    var folder: PageFolder
    var divider: PageDivider
    var profile: BrowserProfile
    var spareProfile: BrowserProfile
    var mail: Workspace
    var favorite: BrowserTab
    var linkRule: LinkRule
    var tweak: Tweak
    var symbol: DrawnSymbol
    var shelf: ShelfItem
    var bookmark: ShelfItem
  }

  private var server: FakeLiveServer!
  private var a: LiveMac!
  private var b: LiveMac!

  override func setUp() async throws {
    server = FakeLiveServer()
    a = await LiveMac("mac-a", server: server)
    b = await LiveMac("mac-b", server: server)
  }

  private func snapshot(_ mac: LiveMac) -> Snapshot {
    let lib = mac.library
    let allWorkspaces = lib.workspaces + lib.archivedWorkspaces
    return Snapshot(
      workspaces: allWorkspaces.map { "\($0.id.uuidString):\($0.title ?? "")" }.sorted(),
      pages: allWorkspaces.flatMap(\.tabs).map { "\($0.id.uuidString):\($0.title ?? ""):\($0.url?.absoluteString ?? "")" }.sorted(),
      folders: allWorkspaces.flatMap(\.folders).map { "\($0.id.uuidString):\($0.name)" }.sorted(),
      dividers: allWorkspaces.flatMap(\.folders).flatMap(\.dividers).map { "\($0.id.uuidString):\($0.name)" }.sorted(),
      favorites: lib.allFavorites.map { "\($0.id.uuidString):\($0.title ?? "")" }.sorted(),
      profiles: lib.profiles.map { "\($0.id.uuidString):\($0.name)" }.sorted(),
      linkRules: lib.linkRules.map { "\($0.id.uuidString):\($0.text)" }.sorted(),
      tweaks: lib.tweaks.map { "\($0.id.uuidString):\($0.recipe.name)" }.sorted(),
      drawnSymbols: lib.drawnSymbols.map { "\($0.id.uuidString):\($0.name)" }.sorted(),
      sites: lib.pagePreferences.map { "\($0.host ?? ""):\($0.zoomFactor ?? 0)" }.sorted(),
      bookmarks: lib.shelfItems.values.map { "\($0.id):\($0.title)" }.sorted()
    )
  }

  private func liveServerKeys(_ collections: [String]) -> Set<String> {
    var out = Set<String>()
    for c in collections {
      for row in server.rows(c) where row.deletedAt == nil {
        out.insert("\(c)/\(row.id)")
      }
    }
    return out
  }

  private func furnishAndConverge() async throws -> Seeded {
    let work = Fixture.workspace("Work", in: a.library)
    work.icon = "💼"
    let root = Fixture.tab("https://example.com/root", title: "Root", in: work)
    let child = Fixture.tab("https://example.com/child", title: "Child", in: work, parent: root)
    let inFolder = Fixture.tab("https://example.com/folder-page", title: "Folder Page", in: work)
    let folder = PageFolder(name: "Projects", icon: "📁")
    work.insertFolder(folder)
    let divider = PageDivider(name: "Reading")
    folder.insertDivider(divider, at: 0)
    inFolder.setMembership(FolderMembership(folderID: folder.id, dividerID: divider.id))

    let profile = BrowserProfile(name: "Client", color: .green)
    a.library.addProfile(profile)
    let spareProfile = BrowserProfile(name: "Spare", color: .purple)
    a.library.addProfile(spareProfile)
    let mail = Fixture.workspace("Mail", in: a.library)
    mail.profileID = profile.id

    let favorite = BrowserTab(url: URL(string: "https://calendar.example")!, title: "Calendar")
    a.library.insertFavorite(favorite, in: .shared)

    let site = PagePreference(host: "news.example")
    site.zoomFactor = 1.25
    a.library.addPagePreference(site)

    let linkRule = a.library.saveLinkRule(LinkRule(text: "github.com", workspaceID: work.id))
    let tweak = try a.library.addTweak(TweakRecipe(name: "Mail", kind: .command, steps: [.object(["open": .string("https://mail.example")])])).get()
    let symbol = try a.library.keepDrawnSymbol(DrawnSymbol(name: "Teapot", svg: #"<svg viewBox="0 0 120 120"><circle cx="60" cy="60" r="40" fill="none" stroke="black"/></svg>"#)).get()

    let shelf = ShelfItem(id: "shelf-work", parentID: nil, sortKey: 1, kind: .folder, title: "Reading Shelf", url: nil, addedAt: Date(timeIntervalSince1970: a.clock))
    let bookmark = ShelfItem(id: "bm-guide", parentID: shelf.id, sortKey: 2, kind: .page, title: "Guide", url: URL(string: "https://docs.example/guide")!, addedAt: Date(timeIntervalSince1970: a.clock))
    a.library.addShelfItems([shelf, bookmark])

    FolderLayout.normalize(work)
    try await a.start()
    try await b.start()
    try await a.round()
    try await b.round()
    XCTAssertEqual(snapshot(a), snapshot(b), "both Macs converged before spoiling")
    return Seeded(work: work, root: root, child: child, inFolder: inFolder, folder: folder, divider: divider,
                  profile: profile, spareProfile: spareProfile, mail: mail, favorite: favorite,
                  linkRule: linkRule, tweak: tweak, symbol: symbol, shelf: shelf, bookmark: bookmark)
  }

  private func spoil(_ mac: LiveMac, sql: String, arguments: StatementArguments = []) async throws {
    mac.session.flushSynchronously()
    await mac.session.waitForWrites()
    let changes = try await mac.database.writer.write { db -> Int in
      try db.execute(sql: sql, arguments: arguments)
      return db.changesCount
    }
    XCTAssertGreaterThan(changes, 0, "spoil SQL must modify at least one row: \(sql)")
  }

  /// Control case: healthy database relaunches and syncs cleanly on main.
  func testHealthyStoreKeepsEverythingOnRelaunch() async throws {
    _ = try await furnishAndConverge()
    let collections = ["workspace", "page", "folder", "divider", "favorite", "profile", "rule", "tweak", "symbol", "site", "bookmark"]
    let beforeServer = liveServerKeys(collections)
    let beforeB = snapshot(b)

    try await a.relaunch()
    try await a.round()
    try await b.round()

    XCTAssertEqual(liveServerKeys(collections), beforeServer)
    XCTAssertEqual(snapshot(b), beforeB)
    XCTAssertEqual(snapshot(a), beforeB)
  }

  /// Spoiling one tab row on Mac A must never delete that page from the account or Mac B, and Mac A must recover it.
  func testUnreadableTabRowNeverDeletesPageOnOtherMac() async throws {
    let seeded = try await furnishAndConverge()
    let beforeServer = liveServerKeys(["workspace", "page", "folder", "divider"])
    let beforeB = snapshot(b)

    try await spoil(a, sql: "UPDATE tab SET createdAt = 'not a date' WHERE id = ?", arguments: [seeded.root.id.uuidString])
    try await a.relaunch()
    try await a.round()
    try await b.round()

    XCTAssertEqual(liveServerKeys(["workspace", "page", "folder", "divider"]), beforeServer, "server must keep the unreadable page")
    XCTAssertEqual(snapshot(b), beforeB, "other Mac must not lose the page")
    XCTAssertEqual(snapshot(a), beforeB, "spoiled Mac must recover the page from the account")
  }

  /// Spoiling one workspace row must never cascade-delete its folders, dividers, pages, and link rules on other Macs.
  func testUnreadableWorkspaceRowNeverCascadesDeletesToOtherMac() async throws {
    let seeded = try await furnishAndConverge()
    let beforeServer = liveServerKeys(["workspace", "page", "folder", "divider", "rule"])
    let beforeB = snapshot(b)

    try await spoil(a, sql: "UPDATE workspace SET createdAt = 'not a date' WHERE id = ?", arguments: [seeded.work.id.uuidString])
    try await a.relaunch()
    try await a.round()
    try await b.round()

    XCTAssertEqual(liveServerKeys(["workspace", "page", "folder", "divider", "rule"]), beforeServer, "damaged workspace must not cascade-delete its children")
    XCTAssertEqual(snapshot(b), beforeB, "other Mac must keep workspace, folder, divider, pages, and link rule")
    XCTAssertEqual(snapshot(a), beforeB, "spoiled Mac must recover workspace and all children from the account")
  }

  /// Spoiling a row's id or columns across synced collections must never send deletes.
  func testUnreadableIDsAndRowsAcrossCollectionsNeverSendDeletes() async throws {
    let seeded = try await furnishAndConverge()
    let collections = ["workspace", "page", "folder", "divider", "favorite", "profile", "rule", "tweak", "symbol", "site", "bookmark"]
    let beforeServer = liveServerKeys(collections)
    let beforeB = snapshot(b)

    try await spoil(a, sql: "UPDATE tab SET id = 'spoiled-tab-id' WHERE id = ?", arguments: [seeded.inFolder.id.uuidString])
    try await spoil(a, sql: "UPDATE folder SET sortKey = 'not-a-number' WHERE id = ?", arguments: [seeded.folder.id.uuidString])
    try await spoil(a, sql: "UPDATE favorite SET createdAt = 'not a date' WHERE id = ?", arguments: [seeded.favorite.id.uuidString])
    try await spoil(a, sql: "UPDATE linkRule SET sortKey = 'not-a-number' WHERE id = ?", arguments: [seeded.linkRule.id.uuidString])
    try await spoil(a, sql: "UPDATE tweak SET createdAt = 'not-a-number' WHERE id = ?", arguments: [seeded.tweak.id.uuidString])
    try await spoil(a, sql: "UPDATE drawnSymbol SET createdAt = 'not-a-number' WHERE id = ?", arguments: [seeded.symbol.id.uuidString])
    try await spoil(a, sql: "UPDATE bookmark SET addedAt = 'not a date' WHERE id = ?", arguments: [seeded.bookmark.id])

    try await a.relaunch()
    try await a.round()
    try await b.round()

    XCTAssertEqual(liveServerKeys(collections), beforeServer, "no collection should lose rows when local rows fail to decode")
    XCTAssertEqual(snapshot(b), beforeB, "other Mac must keep every synced collection intact")
    XCTAssertEqual(snapshot(a), beforeB, "spoiled Mac must recover every collection from the account")
  }

  /// Relaunching offline with sync off and running startup tidy-up (`deleteRowsLeftOut`) must still never delete unread rows once online.
  func testOfflineAndTidyUpBeforeReconnectStillNeverDeletes() async throws {
    let seeded = try await furnishAndConverge()
    let collections = ["favorite", "profile", "rule", "tweak", "symbol"]
    let beforeServer = liveServerKeys(collections)
    let beforeB = snapshot(b)

    try await spoil(a, sql: "UPDATE favorite SET createdAt = 'not a date' WHERE id = ?", arguments: [seeded.favorite.id.uuidString])
    try await spoil(a, sql: "UPDATE linkRule SET sortKey = 'not-a-number' WHERE id = ?", arguments: [seeded.linkRule.id.uuidString])

    server.offline = true
    try await a.relaunch(autoSync: [])
    try SessionStore.deleteRowsLeftOut(by: a.library, in: a.database)
    try await a.relaunch(autoSync: [.session, .cookies])
    server.offline = false
    try await a.round()
    try await b.round()

    XCTAssertEqual(liveServerKeys(collections), beforeServer, "offline tidy-up must not turn unreadable rows into deletes")
    XCTAssertEqual(snapshot(b), beforeB)
    XCTAssertEqual(snapshot(a), beforeB)
  }

  /// An unreadable profile row must never cause `checkCookies` (even while offline before repair!) to push empty cookie
  /// sets for that profile's sites, while a genuine profile removal still syncs and empties its cookies.
  func testUnreadableProfileRowNeverEmptiesItsCookies() async throws {
    let seeded = try await furnishAndConverge()
    a.cookieStore.set("session", "keep-me", domain: ".spare.example", profile: seeded.spareProfile.engineProfile)
    await a.live.checkCookies()
    try await a.round()
    try await b.round()
    XCTAssertEqual(b.cookieStore.value("session", profile: seeded.spareProfile.engineProfile), "keep-me", "Mac B received Spare profile cookie")

    try await spoil(a, sql: "UPDATE profile SET createdAt = 'not a date' WHERE id = ?", arguments: [seeded.spareProfile.id.uuidString])
    server.offline = true
    try await a.relaunch()
    // Explicitly run `checkCookies` BEFORE sync has repaired the missing profile row so `isAwayProfile` is exercised.
    await a.live.checkCookies()
    server.offline = false
    try await a.round()
    try await b.round()

    let cookieRow = server.row(LiveSyncRecords.cookies, "\(seeded.spareProfile.id.uuidString)/spare.example")
    XCTAssertNotNil(cookieRow, "server cookie row must remain")
    XCTAssertFalse((cookieRow?.fields[LiveCookies.field] as? [Any])?.isEmpty ?? true, "server cookie set must not be emptied")
    XCTAssertEqual(b.cookieStore.value("session", profile: seeded.spareProfile.engineProfile), "keep-me", "unreadable profile row must not wipe cookies on other Macs")
    XCTAssertEqual(a.library.profiles.contains { $0.id == seeded.spareProfile.id }, true, "profile recovered from account")

    // Control: genuinely deleting a profile still removes it and empties its server cookie row.
    a.library.removeProfile(seeded.spareProfile.id)
    a.session.flush()
    try await a.settle()
    await a.live.checkCookies()
    try await a.round()
    try await b.round()
    XCTAssertFalse(b.library.profiles.contains { $0.id == seeded.spareProfile.id }, "genuine profile removal still syncs")
    let afterDeleteCookieRow = server.row(LiveSyncRecords.cookies, "\(seeded.spareProfile.id.uuidString)/spare.example")
    XCTAssertTrue((afterDeleteCookieRow?.fields[LiveCookies.field] as? [Any])?.isEmpty ?? true, "genuine profile removal still clears its server cookie set")
  }

  /// A partly unreadable column (e.g. bad profile color or bad tab URL) keeps the account's good value while still
  /// allowing unrelated edits made BEFORE sync repairs the row to upload.
  func testPartlyUnreadColumnsNeverOverwriteAccountValues() async throws {
    let seeded = try await furnishAndConverge()
    let beforeB = snapshot(b)

    try await spoil(a, sql: "UPDATE profile SET color = 'not-a-color' WHERE id = ?", arguments: [seeded.profile.id.uuidString])
    try await spoil(a, sql: "UPDATE tab SET url = 'http://[invalid' WHERE id = ?", arguments: [seeded.root.id.uuidString])

    server.offline = true
    try await a.relaunch()
    // Rename the root tab on Mac A while offline (BEFORE repair): rename must upload, bad URL/color must not.
    a.page("Root")?.overriddenTitle = "Renamed Root"
    a.session.flushSynchronously()
    await a.session.waitForWrites()
    server.offline = false
    try await a.round()
    try await b.round()

    XCTAssertEqual(b.library.profiles.first { $0.id == seeded.profile.id }?.color, .green, "bad profile color must not overwrite .green")
    XCTAssertEqual(b.page("Root")?.url?.absoluteString, "https://example.com/root", "bad tab URL must not overwrite real URL")
    XCTAssertEqual(b.page("Root")?.overriddenTitle, "Renamed Root", "unrelated local edit on partly unread row still syncs")
    XCTAssertEqual(a.library.profiles.first { $0.id == seeded.profile.id }?.color, .green, "Mac A recovers .green color from account")
    XCTAssertEqual(a.page("Root")?.url?.absoluteString, "https://example.com/root", "Mac A recovers real URL from account")
    XCTAssertEqual(snapshot(a).workspaces, beforeB.workspaces)
  }

  /// Offline pending edits (e.g. navigated `url`) and offline pending creates survive an offline relaunch with
  /// unreadable rows instead of being rebuilt as `newPageURL`, deleted, or dropped.
  func testPendingEditAndPendingCreateSurviveOfflineRelaunchWithUnreadableRows() async throws {
    let seeded = try await furnishAndConverge()

    server.offline = true
    // Edit an existing synced page's URL offline (creates pending `url` field).
    a.page("Root")?.url = URL(string: "https://example.com/root-updated")!
    // Create a brand new page offline (`pending.create = true`, no server `base`).
    let created = Fixture.tab("https://example.com/new-offline", title: "Offline New", in: a.workspace("Work")!)
    a.session.flushSynchronously()
    await a.session.waitForWrites()

    // Corrupt BOTH tab rows on disk and relaunch while still offline (`applyUnapplied` runs during failed sync).
    try await spoil(a, sql: "UPDATE tab SET createdAt = 'not a date' WHERE id = ?", arguments: [seeded.root.id.uuidString])
    try await spoil(a, sql: "UPDATE tab SET createdAt = 'not a date' WHERE id = ?", arguments: [created.id.uuidString])
    try await a.relaunch()

    // Now come back online and sync (including a follow-up round).
    server.offline = false
    try await a.round()
    try await b.round()

    XCTAssertEqual(b.page("Root")?.url?.absoluteString, "https://example.com/root-updated", "offline pending URL edit must survive unreadable row + offline relaunch")
    XCTAssertEqual(b.page("Offline New")?.url?.absoluteString, "https://example.com/new-offline", "offline pending create must upload and never be stranded or deleted")
    XCTAssertEqual(a.page("Offline New")?.url?.absoluteString, "https://example.com/new-offline")
  }

  /// An unreadable profile row that no workspace references must protect its profile-scoped favorites from deletion.
  func testUnreadableProfileProtectsItsProfileScopedFavorites() async throws {
    let seeded = try await furnishAndConverge()
    let profileFav = BrowserTab(url: URL(string: "https://spare-fav.example")!, title: "Spare Fav")
    a.library.insertFavorite(profileFav, in: .profile(seeded.spareProfile.id))
    try await a.round()
    try await b.round()
    let beforeB = snapshot(b)
    let beforeFavs = liveServerKeys(["favorite", "profile"])

    try await spoil(a, sql: "UPDATE profile SET createdAt = 'not a date' WHERE id = ?", arguments: [seeded.spareProfile.id.uuidString])
    try await a.relaunch()
    try await a.round()
    try await b.round()

    XCTAssertEqual(liveServerKeys(["favorite", "profile"]), beforeFavs, "profile-scoped favorite must not be deleted when its profile row is unreadable")
    XCTAssertEqual(snapshot(b), beforeB)
    XCTAssertEqual(snapshot(a), beforeB)
  }

  /// A garbage id on a profile used by a workspace (adopted as stand-in) or on Personal never overwrites real name/color.
  func testGarbageIDOnUsedProfileNeverOverwritesRealProfileNameOrColor() async throws {
    let seeded = try await furnishAndConverge()
    // Customize Personal too so overwriting it with defaults is detectable.
    if var personal = a.library.profile(withID: BrowserProfile.personalID) {
      personal.name = "My Personal"
      personal.color = .orange
      a.library.updateProfile(personal)
    }
    try await a.round()
    try await b.round()

    try await spoil(a, sql: "UPDATE profile SET id = 'not-a-uuid-client' WHERE id = ?", arguments: [seeded.profile.id.uuidString])
    try await spoil(a, sql: "UPDATE profile SET id = 'not-a-uuid-personal' WHERE id = ?", arguments: [BrowserProfile.personalID.uuidString])
    try await a.relaunch()
    try await a.round()
    try await b.round()

    XCTAssertEqual(b.library.profile(withID: seeded.profile.id)?.name, "Client", "adopted stand-in profile must not overwrite real profile name")
    XCTAssertEqual(b.library.profile(withID: seeded.profile.id)?.color, .green, "adopted stand-in profile must not overwrite real profile color")
    XCTAssertEqual(b.library.profile(withID: BrowserProfile.personalID)?.name, "My Personal", "synthesized Personal must not overwrite real Personal name")
    XCTAssertEqual(b.library.profile(withID: BrowserProfile.personalID)?.color, .orange, "synthesized Personal must not overwrite real Personal color")
  }

  /// A favorite whose `url` is unparseable and `pinnedURL` is nil (`favoriteRecord == nil`) must be parked as lost, not deleted.
  func testPartlyUnreadFavoriteWithInvalidURLNeverDeletesFavorite() async throws {
    let seeded = try await furnishAndConverge()
    let beforeB = snapshot(b)
    let beforeFavs = liveServerKeys(["favorite"])

    try await spoil(a, sql: "UPDATE favorite SET url = 'http://[invalid', pinnedURL = NULL WHERE id = ?", arguments: [seeded.favorite.id.uuidString])
    try await a.relaunch()
    try await a.round()
    try await b.round()

    XCTAssertEqual(liveServerKeys(["favorite"]), beforeFavs, "favorite with unparseable url and nil pinnedURL must not be deleted")
    XCTAssertEqual(snapshot(b), beforeB)
    XCTAssertEqual(snapshot(a), beforeB)
  }

  /// After sync repairs an unreadable row, turning sync off, editing or deleting that item, and turning sync back on
  /// must sync the user's edit/delete instead of re-parking and reverting it.
  func testToggleSyncOffEditAndOnAfterRepairDoesNotRevertRepairedRows() async throws {
    let seeded = try await furnishAndConverge()

    try await spoil(a, sql: "UPDATE tab SET createdAt = 'not a date' WHERE id = ?", arguments: [seeded.root.id.uuidString])
    try await a.relaunch()
    try await a.round()
    try await b.round()
    XCTAssertNotNil(a.page("Root"), "tab recovered on Mac A")

    // Turn sync off, edit the repaired tab on Mac A, then turn sync back on.
    a.sync.setAutoSync([], showNotification: false)
    a.live.refresh()
    a.page("Root")?.overriddenTitle = "Edited After Repair"
    a.clock += 60
    a.sync.setAutoSync([.session, .cookies], showNotification: false)
    try await a.settle()
    try await a.round()
    try await b.round()

    XCTAssertEqual(b.page("Root")?.overriddenTitle, "Edited After Repair", "edit after repair + sync toggle must sync")
    XCTAssertEqual(a.page("Root")?.overriddenTitle, "Edited After Repair")
  }

  /// When a folder row is unreadable, a healthy offline rename on a page in that folder still uploads while its
  /// broken `folder` reference is protected from wiping the server's folder membership.
  func testOfflineEditOnHealthyFieldOfNeighborSurvivesWhileBrokenReferenceStaysProtected() async throws {
    let seeded = try await furnishAndConverge()

    try await spoil(a, sql: "UPDATE folder SET sortKey = 'not-a-number' WHERE id = ?", arguments: [seeded.folder.id.uuidString])
    server.offline = true
    try await a.relaunch(autoSync: [])
    // Rename the page while sync is off (its folder was unreadable so `membership` is nil locally).
    a.page("Folder Page")?.overriddenTitle = "Renamed In Unread Folder"
    a.clock += 60
    a.session.flushSynchronously()
    await a.session.waitForWrites()
    // Turn sync back on and reconnect.
    server.offline = false
    a.sync.setAutoSync([.session, .cookies], showNotification: false)
    try await a.settle()
    try await a.round()
    try await b.round()

    XCTAssertEqual(b.page("Folder Page")?.overriddenTitle, "Renamed In Unread Folder", "healthy offline rename on neighbor must survive")
    XCTAssertEqual(b.page("Folder Page")?.folderID, seeded.folder.id, "broken folder reference must not wipe folder membership on server")
    XCTAssertEqual(a.page("Folder Page")?.folderID, seeded.folder.id, "Mac A restores folder membership")
  }

  /// An unreadable workspace that owns a `linkRule` must not drop the rule or trigger `LibraryRows.replace` `deleteAll`
  /// across the other library tables on offline flush.
  func testUnreadableWorkspaceWithLinkRuleDoesNotWipeUnreadableRowsOnDisk() async throws {
    let seeded = try await furnishAndConverge()
    let beforeB = snapshot(b)

    try await spoil(a, sql: "UPDATE workspace SET createdAt = 'not a date' WHERE id = ?", arguments: [seeded.work.id.uuidString])
    try await spoil(a, sql: "UPDATE tweak SET createdAt = 'not-a-number' WHERE id = ?", arguments: [seeded.tweak.id.uuidString])

    server.offline = true
    try await a.relaunch(autoSync: [])
    // Trigger a library flush offline (like autosave after `adoptLegacyLinkRules` or a settings touch).
    a.library.changeLog.touchLibrary()
    a.session.flushSynchronously()
    await a.session.waitForWrites()

    // Verify both the linkRule and the unreadable tweak row are still present on disk.
    let counts = try await a.database.writer.read { db -> (Int, Int) in
      let rules = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM linkRule WHERE id = ?", arguments: [seeded.linkRule.id.uuidString]) ?? 0
      let tweaks = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tweak WHERE id = ?", arguments: [seeded.tweak.id.uuidString]) ?? 0
      return (rules, tweaks)
    }
    XCTAssertEqual(counts.0, 1, "linkRule for unreadable workspace must not be pruned on load")
    XCTAssertEqual(counts.1, 1, "unreadable tweak row must not be wiped by LibraryRows.replace")

    server.offline = false
    try await a.relaunch(autoSync: [.session, .cookies])
    try await a.round()
    try await b.round()
    XCTAssertEqual(snapshot(b), beforeB)
    XCTAssertEqual(snapshot(a), beforeB)
  }

  /// Corrupt tweak `versions` JSON, `NULL` bookmark id, and non-positive site zoom must neither crash load nor
  /// overwrite valid account data.
  func testCorruptTweakVersionsAndNullBookmarkIDNeverCrashOrOverwriteAccount() async throws {
    let seeded = try await furnishAndConverge()
    // Give the tweak an edit so it has a real `versions` entry on the server.
    _ = try a.library.changeTweak(seeded.tweak.id, to: TweakRecipe(name: "Mail v2", kind: .command, steps: [.object(["open": .string("https://mail.example/v2")])])).get()
    try await a.round()
    try await b.round()
    let beforeVersions = b.library.tweaks.first { $0.id == seeded.tweak.id }?.versions.count ?? 0
    XCTAssertGreaterThan(beforeVersions, 0)

    try await spoil(a, sql: "UPDATE tweak SET versions = '{corrupt' WHERE id = ?", arguments: [seeded.tweak.id.uuidString])
    try await spoil(a, sql: "UPDATE site SET zoomFactor = -1.0 WHERE host = 'news.example'")
    try await a.database.writer.write { db in
      try db.execute(sql: "INSERT INTO bookmark (id, sortKey, kind, title, addedAt, keepsTitle) VALUES (X'DEAD', 99, 'page', 'Bad', 0, 0)")
    }

    try await a.relaunch()
    try await a.round()
    try await b.round()

    XCTAssertEqual(b.library.tweaks.first { $0.id == seeded.tweak.id }?.versions.count, beforeVersions, "corrupt tweak versions must not wipe account version history")
    XCTAssertEqual(b.library.pagePreferences.first { $0.host == "news.example" }?.zoomFactor, 1.25, "invalid site zoom must not wipe account zoom")
  }

  /// An unreadable private workspace row must suppress workspace-scoped tweaks from syncing and never be recreated as
  /// public by a server row or redownload.
  func testUnreadablePrivateWorkspaceSuppressesScopedTweakAndNeverTurnsPublic() async throws {
    _ = try await furnishAndConverge()
    let priv = Workspace(title: "Secret")
    priv.isPrivate = true
    a.library.insertIntoWorkspaces(priv, at: a.library.workspaces.count)
    let privTweak = try a.library.addTweak(TweakRecipe(name: "Secret Tweak", kind: .command, scope: TweakWhere(workspaceID: priv.id), steps: [.object(["open": .string("https://secret.example")])])).get()
    try await a.round()
    try await b.round()
    XCTAssertNil(server.row(LiveSyncRecords.tweak, privTweak.id.uuidString), "private-workspace tweak must not sync initially")

    try await spoil(a, sql: "UPDATE workspace SET createdAt = 'not a date' WHERE id = ?", arguments: [priv.id.uuidString])
    try await a.relaunch()
    try await a.round()
    try await b.round()

    XCTAssertNil(server.row(LiveSyncRecords.tweak, privTweak.id.uuidString), "unreadable private workspace must still keep its scoped tweak out of sync")
    XCTAssertNil(b.library.tweaks.first { $0.id == privTweak.id })
  }

  /// Corrupt `liveRecord` ledger rows (`base`, `pending`, and `NULL` `key`) stay fail-closed across offline relaunches,
  /// preserve offline edits, redownload cleanly once online, and delete malformed-key rows so `baseUnread` clears.
  func testCorruptLedgerBasePendingAndKeyRecoverWithoutInfiniteLoop() async throws {
    let seeded = try await furnishAndConverge()
    let beforeB = snapshot(b)

    // Mac B edits a page while Mac A is offline and Mac A's `liveRecord` has corrupt `base`, corrupt `pending`, and a NULL key row.
    b.page("Root")?.overriddenTitle = "From Mac B"
    b.clock += 300
    try await b.round()

    try await spoil(a, sql: "UPDATE liveRecord SET base = '{not-json' WHERE key = ?", arguments: ["page/\(seeded.root.id.uuidString)"])
    try await spoil(a, sql: "UPDATE liveRecord SET pending = '{not-json' WHERE key = ?", arguments: ["page/\(seeded.child.id.uuidString)"])
    try await a.database.writer.write { db in
      try db.execute(sql: "INSERT INTO liveRecord (key, base, pending, held, unapplied, shown) VALUES ('', NULL, NULL, NULL, 0, NULL)")
    }

    // Offline relaunch + second offline relaunch: `baseUnread` must persist in `liveMeta`.
    server.offline = true
    try await a.relaunch()
    // Edit a healthy field on `root` while offline? Wait: Mac B's edit at +300s is newer; test an edit on a different page.
    a.page("Child")?.overriddenTitle = "Child Local While BaseUnread"
    a.clock += 400
    a.session.flushSynchronously()
    await a.session.waitForWrites()
    try await a.relaunch()
    let persistedFlag = try await a.database.writer.read { db in
      try String.fetchOne(db, sql: "SELECT value FROM liveMeta WHERE key = ?", arguments: [LiveMetaRecord.baseUnread])
    }
    XCTAssertEqual(persistedFlag, "1", "baseUnread must persist across offline relaunches")

    // Go online: redownload recovers Mac B's edit, uploads Mac A's offline edit, cleans empty-key row, and clears `baseUnread`.
    server.offline = false
    try await a.round()
    try await b.round()

    XCTAssertEqual(b.page("Root")?.overriddenTitle, "From Mac B", "corrupt ledger base on Mac A must not overwrite Mac B's edit")
    XCTAssertEqual(a.page("Root")?.overriddenTitle, "From Mac B", "Mac A redownloads and applies Mac B's edit")
    XCTAssertEqual(b.page("Child")?.overriddenTitle, "Child Local While BaseUnread", "local edit made while waiting on baseUnread survives")
    XCTAssertEqual(snapshot(b).workspaces, beforeB.workspaces)

    // Verify malformed empty-key row was deleted and `baseUnread` cleared (no infinite redownload loop on next launch).
    let remainingBadKeys = try await a.database.writer.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM liveRecord WHERE key IS NULL OR typeof(key) != 'text' OR key = ''") ?? 0
    }
    XCTAssertEqual(remainingBadKeys, 0, "malformed empty liveRecord key must be cleaned after successful redownload")
    let afterFlag = try await a.database.writer.read { db in
      try String.fetchOne(db, sql: "SELECT value FROM liveMeta WHERE key = ?", arguments: [LiveMetaRecord.baseUnread])
    }
    XCTAssertNil(afterFlag, "baseUnread meta flag must clear after successful redownload")
  }

  /// A garbage id on one profile row must NOT prevent genuine removal of another healthy profile from clearing its cookies.
  func testGarbageProfileIDStillAllowsGenuineRemovalOfAnotherProfile() async throws {
    let seeded = try await furnishAndConverge()
    a.cookieStore.set("session", "bye-me", domain: ".spare.example", profile: seeded.spareProfile.engineProfile)
    await a.live.checkCookies()
    try await a.round()
    try await b.round()
    XCTAssertEqual(b.cookieStore.value("session", profile: seeded.spareProfile.engineProfile), "bye-me")

    // Insert a garbage-id row in `profile` so `unreadRows.collections` contains `"profile"`.
    try await a.database.writer.write { db in
      try db.execute(sql: "INSERT INTO profile (id, sortKey, name, color, createdAt) VALUES ('garbage-profile-id', 99, 'Bad', 'blue', 0)")
    }
    server.offline = true
    try await a.relaunch()
    // Genuinely delete the healthy `spareProfile` while `unreadRows.collections` still has `"profile"`.
    a.library.removeProfile(seeded.spareProfile.id)
    a.session.flushSynchronously()
    await a.session.waitForWrites()
    await a.live.checkCookies()
    server.offline = false
    try await a.round()
    try await b.round()

    XCTAssertFalse(b.library.profiles.contains { $0.id == seeded.spareProfile.id }, "genuine profile deletion must sync")
    let afterDeleteCookieRow = server.row(LiveSyncRecords.cookies, "\(seeded.spareProfile.id.uuidString)/spare.example")
    XCTAssertTrue((afterDeleteCookieRow?.fields[LiveCookies.field] as? [Any])?.isEmpty ?? true, "genuine profile removal must still empty its server cookie set even when another profile had a garbage id")
  }

  /// Corrupt `isPrivate` on a synced public workspace fails closed (kept out of sync) WITHOUT deleting its synced
  /// link rules or workspace-scoped tweaks on other Macs.
  func testCorruptIsPrivateOnPublicWorkspaceNeverDeletesItsRuleOrScopedTweak() async throws {
    let seeded = try await furnishAndConverge()
    let scopedTweak = try a.library.addTweak(TweakRecipe(name: "Work Scoped", kind: .command, scope: TweakWhere(workspaceID: seeded.work.id), steps: [.object(["open": .string("https://work.example")])])).get()
    try await a.round()
    try await b.round()
    XCTAssertNotNil(server.row(LiveSyncRecords.rule, seeded.linkRule.id.uuidString))
    XCTAssertNotNil(server.row(LiveSyncRecords.tweak, scopedTweak.id.uuidString))

    try await spoil(a, sql: "UPDATE workspace SET isPrivate = 'bad-bool' WHERE id = ?", arguments: [seeded.work.id.uuidString])
    try await a.relaunch()
    try await a.round()
    try await b.round()

    XCTAssertNil(server.row(LiveSyncRecords.rule, seeded.linkRule.id.uuidString)?.deletedAt, "corrupt isPrivate must not delete synced link rule")
    XCTAssertNil(server.row(LiveSyncRecords.tweak, scopedTweak.id.uuidString)?.deletedAt, "corrupt isPrivate must not delete synced scoped tweak")
    XCTAssertNotNil(b.library.linkRules.first { $0.id == seeded.linkRule.id })
    XCTAssertNotNil(b.library.tweaks.first { $0.id == scopedTweak.id })
    XCTAssertNil(server.row(LiveSyncRecords.workspace, seeded.work.id.uuidString)?.deletedAt, "corrupt isPrivate must not delete the synced workspace")
    XCTAssertNil(server.row(LiveSyncRecords.page, seeded.root.id.uuidString)?.deletedAt, "corrupt isPrivate must not delete the workspace's pages")
  }

  /// A private mark that is text or data decodes as false: the workspace or agent thread must stay out of sync, not go
  /// up as a public one.
  func testDamagedPrivateMarkNeverUploadsAPrivateWorkspaceOrThread() async throws {
    _ = try await furnishAndConverge()
    let priv = Workspace(title: "Secret")
    priv.isPrivate = true
    a.library.insertIntoWorkspaces(priv, at: a.library.workspaces.count)
    let page = Fixture.tab("https://secret.example", title: "Secret Page", in: priv)
    let thread = AgentThread(kind: .dewAgent, agentName: "Dew Agent", title: "Secret Thread", sourceWorkspaceID: nil,
                             sourceProfileID: nil, surface: .panel, executionMacID: a.deviceID, sourceIsPrivate: true)
    a.library.addAgentThread(thread)
    try await a.round()

    try await spoil(a, sql: "UPDATE workspace SET isPrivate = 'bad-bool' WHERE id = ?", arguments: [priv.id.uuidString])
    try await spoil(a, sql: "UPDATE agentThread SET sourceIsPrivate = X'00' WHERE id = ?", arguments: [thread.id.uuidString])
    try await a.relaunch()
    try await a.round()

    XCTAssertNil(server.row(LiveSyncRecords.workspace, priv.id.uuidString))
    XCTAssertNil(server.row(LiveSyncRecords.page, page.id.uuidString))
    XCTAssertNil(server.row(LiveSyncRecords.agentThread, thread.id.uuidString))
  }

  /// A private workspace whose row has a garbage id must never leak its link rules or scoped tweaks to the sync server.
  func testGarbageIDOnPrivateWorkspaceNeverUploadsItsRuleOrScopedTweak() async throws {
    _ = try await furnishAndConverge()
    let priv = Workspace(title: "Secret")
    priv.isPrivate = true
    a.library.insertIntoWorkspaces(priv, at: a.library.workspaces.count)
    let privRule = a.library.saveLinkRule(LinkRule(text: "secret-only.example", workspaceID: priv.id))
    let privTweak = try a.library.addTweak(TweakRecipe(name: "Secret Only Tweak", kind: .command, scope: TweakWhere(workspaceID: priv.id), steps: [.object(["open": .string("https://secret-only.example")])])).get()
    try await a.round()
    try await b.round()
    XCTAssertNil(server.row(LiveSyncRecords.rule, privRule.id.uuidString))
    XCTAssertNil(server.row(LiveSyncRecords.tweak, privTweak.id.uuidString))

    try await spoil(a, sql: "UPDATE workspace SET id = 'garbage-priv-ws' WHERE id = ?", arguments: [priv.id.uuidString])
    try await a.relaunch()
    try await a.round()
    try await b.round()

    XCTAssertNil(server.row(LiveSyncRecords.rule, privRule.id.uuidString), "private rule must not leak when its workspace row has a garbage id")
    XCTAssertNil(server.row(LiveSyncRecords.tweak, privTweak.id.uuidString), "private tweak must not leak when its workspace row has a garbage id")
  }

  /// A partly-unread column that already had a pending offline edit recovers the pending edit on apply instead of
  /// overwriting the account with the damaged fallback default.
  func testPartlyUnreadColumnWithOfflinePendingEditRecoversPendingEditInsteadOfPushingDefault() async throws {
    let seeded = try await furnishAndConverge()

    server.offline = true
    if var p = a.library.profile(withID: seeded.profile.id) {
      p.color = .red
      a.library.updateProfile(p)
    }
    a.clock += 60
    a.session.flushSynchronously()
    await a.session.waitForWrites()

    // Now corrupt the `color` column on disk so load falls back to `.blue` default.
    try await spoil(a, sql: "UPDATE profile SET color = 'not-a-color' WHERE id = ?", arguments: [seeded.profile.id.uuidString])
    try await a.relaunch()
    server.offline = false
    try await a.round()
    try await b.round()

    XCTAssertEqual(b.library.profile(withID: seeded.profile.id)?.color, .red, "offline pending color edit must win over corrupt fallback default")
    XCTAssertEqual(a.library.profile(withID: seeded.profile.id)?.color, .red)
  }

  /// `unappliedPlan` must never overlay stale pending cookie sets into `cookiePlan` when `local` omits cookies.
  func testUnappliedPlanNeverOverlaysPendingCookieSetOntoEngine() {
    var state = LiveSyncState()
    let key = LiveRecordKey(LiveSyncRecords.cookies, "personal/example.com")
    let remoteCookies: LiveValue = .array([.object(["name": .string("s"), "value": .string("remote")])])
    let localCookies: LiveValue = .array([.object(["name": .string("s"), "value": .string("local")])])
    state.base[key.string] = LiveSyncState.Base(fields: [LiveCookies.field: remoteCookies], times: [LiveCookies.field: 100], deletedAt: nil, device: "mac-b")
    state.pending[key.string] = LiveSyncState.Pending(fields: [LiveCookies.field: .init(value: localCookies, time: 200)])
    state.unapplied.insert(key.string)

    let plan = LiveSyncEngine.unappliedPlan(state, local: [:])
    XCTAssertNil(plan.upserts[key]?[LiveCookies.field], "cookies must never overlay pending snapshot back into Chromium")
  }

  /// Corrupt `liveRecord.pending` with a valid `base` still preserves the unsent local edit on relaunch.
  func testCorruptPendingWithValidBasePreservesUnsentLocalEdit() async throws {
    let seeded = try await furnishAndConverge()

    server.offline = true
    a.page("Root")?.overriddenTitle = "Edited Before Corrupt Pending"
    a.clock += 120
    a.session.flushSynchronously()
    await a.session.waitForWrites()

    try await spoil(a, sql: "UPDATE liveRecord SET pending = '{not-json' WHERE key = ?", arguments: ["page/\(seeded.root.id.uuidString)"])
    try await a.relaunch()
    server.offline = false
    try await a.round()
    try await b.round()

    XCTAssertEqual(b.page("Root")?.overriddenTitle, "Edited Before Corrupt Pending", "corrupt pending with valid base must not drop the local edit")
    XCTAssertEqual(a.page("Root")?.overriddenTitle, "Edited Before Corrupt Pending")
  }

  /// A shelf row whose `id` is unreadable must not rehome its bookmarks to Unsorted or push a synthesized Unsorted shelf.
  func testUnreadableShelfIDNeverRehomesChildrenToUnsorted() async throws {
    let seeded = try await furnishAndConverge()
    try await spoil(a, sql: "UPDATE bookmark SET id = '' WHERE id = ?", arguments: [seeded.shelf.id])
    try await a.relaunch()
    try await a.round()
    try await b.round()

    XCTAssertEqual(b.library.shelfItem(seeded.bookmark.id)?.parentID, seeded.shelf.id, "child bookmark must stay in its shelf on Mac B")
    XCTAssertEqual(a.library.shelfItem(seeded.bookmark.id)?.parentID, seeded.shelf.id, "child bookmark must recover its shelf on Mac A")
    XCTAssertNil(server.row(LiveSyncRecords.bookmark, ShelfItem.unsortedID), "must not synthesize and upload Unsorted")
  }

  /// A tweak whose `where.workspace` JSON is corrupt must fail closed (never lose scope and upload a private recipe).
  func testCorruptTweakWhereWorkspaceNeverLeaksOrDropsScope() async throws {
    let seeded = try await furnishAndConverge()
    let priv = Workspace(title: "Secret")
    priv.isPrivate = true
    a.library.insertIntoWorkspaces(priv, at: a.library.workspaces.count)
    let privTweak = try a.library.addTweak(TweakRecipe(name: "Secret", kind: .command, scope: TweakWhere(workspaceID: priv.id), steps: [.object(["open": .string("https://secret.example")])])).get()
    let syncedTweak = try a.library.addTweak(TweakRecipe(name: "Work", kind: .command, scope: TweakWhere(workspaceID: seeded.work.id), steps: [.object(["open": .string("https://work.example")])])).get()
    try await a.round()
    try await b.round()
    XCTAssertNil(server.row(LiveSyncRecords.tweak, privTweak.id.uuidString))

    let badRecipe = #"{"name":"Secret","emoji":"✨","kind":"command","where":{"workspace":"not-a-uuid"},"steps":[]}"#
    try await spoil(a, sql: "UPDATE tweak SET recipe = ? WHERE id = ?", arguments: [badRecipe, privTweak.id.uuidString])
    try await spoil(a, sql: "UPDATE tweak SET recipe = ? WHERE id = ?", arguments: [badRecipe, syncedTweak.id.uuidString])
    try await a.relaunch()
    try await a.round()
    try await b.round()

    XCTAssertNil(server.row(LiveSyncRecords.tweak, privTweak.id.uuidString), "private tweak with corrupt where.workspace must never upload")
    XCTAssertEqual(b.library.tweaks.first { $0.id == syncedTweak.id }?.recipe.scope.workspaceID, seeded.work.id, "synced tweak must keep its workspace scope on Mac B")
  }

  /// A private workspace whose row has a garbage id must keep its extension placements local (`keepsExtensions`).
  func testGarbageIDOnPrivateWorkspaceKeepsExtensionsLocal() async throws {
    _ = try await furnishAndConverge()
    let priv = Workspace(title: "Secret")
    priv.isPrivate = true
    a.library.insertIntoWorkspaces(priv, at: a.library.workspaces.count)
    try await a.round()

    try await spoil(a, sql: "UPDATE workspace SET id = 'garbage-priv-ext' WHERE id = ?", arguments: [priv.id.uuidString])
    try await a.relaunch()

    XCTAssertTrue(LiveSyncRecords.keepsExtensions(ofWorkspace: priv.id.uuidString, in: a.library),
                  "unknown workspace id must be kept local for extensions while workspace has an unreadable id")
  }

  /// Corrupt immutable fields on an agent thread (`agentKind`) or event (`requestId`) must be skipped and repaired from
  /// the server instead of overwriting the account with fallback defaults.
  func testCorruptImmutableAgentFieldsRepairFromServerInsteadOfPushingDefaults() async throws {
    let seeded = try await furnishAndConverge()
    let thread = AgentThread(kind: .dewAgent, agentName: "Dew Agent", title: "Run", sourceWorkspaceID: seeded.work.id,
                             sourceProfileID: nil, surface: .panel, executionMacID: a.deviceID, sourceIsPrivate: false)
    a.library.addAgentThread(thread)
    let reqID = UUID()
    let event = AgentThreadEvent(threadID: thread.id, kind: .ask, author: .agent, text: "Q?", requestID: reqID)
    _ = a.library.insertAgentThreadEvent(event)
    try await a.round()
    try await b.round()
    XCTAssertEqual(b.library.agentThread(thread.id)?.kind, .dewAgent)
    XCTAssertEqual(b.library.agentThreadEvent(event.id)?.requestID, reqID)

    try await spoil(a, sql: "UPDATE agentThread SET agentKind = 'bogus-kind' WHERE id = ?", arguments: [thread.id.uuidString])
    try await spoil(a, sql: "UPDATE agentThreadEvent SET requestId = 'bogus-req' WHERE id = ?", arguments: [event.id.uuidString])
    try await a.relaunch()
    try await a.round()
    try await b.round()

    XCTAssertEqual(b.library.agentThread(thread.id)?.kind, .dewAgent, "Mac B must keep dewAgent kind")
    XCTAssertEqual(a.library.agentThread(thread.id)?.kind, .dewAgent, "Mac A must recover dewAgent kind from server")
    XCTAssertEqual(b.library.agentThreadEvent(event.id)?.requestID, reqID, "Mac B must keep event requestID")
    XCTAssertEqual(a.library.agentThreadEvent(event.id)?.requestID, reqID, "Mac A must recover event requestID from server")
  }

  /// Corrupt `liveRecord.pending` on an already-unapplied row must preserve `shown` (or nil) so stale local data never
  /// overwrites newer remote `base`, and when not unapplied must merge `held` so held open-tab fields are not pushed.
  func testCorruptPendingOnUnappliedOrHeldRowNeverClobbersRemote() async throws {
    let seeded = try await furnishAndConverge()
    let key = "page/\(seeded.root.id.uuidString)"
    let remoteBase = LiveSyncState.Base(fields: ["title": .string("Remote Newer")], times: ["title": 9999999999999], deletedAt: nil, device: b.deviceID)
    let baseJSON = String(data: try JSONEncoder().encode(remoteBase), encoding: .utf8)!
    let shownJSON = String(data: try JSONEncoder().encode(["title": LiveValue.string("Root")]), encoding: .utf8)!
    try await spoil(a, sql: "UPDATE liveRecord SET base = ?, pending = '{corrupt', unapplied = 1, shown = ? WHERE key = ?",
                    arguments: [baseJSON, shownJSON, key])
    let loaded = try await LiveSyncLedger.load(accountID: FakeLiveServer.accountID, from: a.database)
    XCTAssertTrue(loaded.state.unapplied.contains(key))
    XCTAssertEqual(loaded.state.shown[key]?["title"], .string("Root"), "unapplied row with corrupt pending must keep its persisted shown, not overwrite it with base")

    // Not unapplied, with held field + corrupt pending: held field must win over base in seeded shown.
    let heldJSON = String(data: try JSONEncoder().encode(["title": LiveValue.string("Held Local")]), encoding: .utf8)!
    try await spoil(a, sql: "UPDATE liveRecord SET base = ?, pending = '{corrupt', held = ?, unapplied = 0, shown = NULL WHERE key = ?",
                    arguments: [baseJSON, heldJSON, key])
    let loadedHeld = try await LiveSyncLedger.load(accountID: FakeLiveServer.accountID, from: a.database)
    XCTAssertEqual(loadedHeld.state.shown[key]?["title"], .string("Held Local"), "held open-tab field must stay in shown so diff does not push it over remote")
  }

  /// A single corrupt row in `liveMeta` must not throw and fall back to a fresh join (preserving `detached` and ledger).
  func testCorruptLiveMetaRowPreservesDetachedAndDoesNotResetLedger() async throws {
    let seeded = try await furnishAndConverge()
    try await spoil(a, sql: "INSERT INTO liveMeta (key, value) VALUES ('', X'deadbeef')")
    let loaded = try await LiveSyncLedger.load(accountID: FakeLiveServer.accountID, from: a.database)
    XCTAssertFalse(loaded.fresh, "corrupt liveMeta row must not wipe the ledger into a fresh join")
    XCTAssertTrue(loaded.state.baseUnread, "corrupt liveMeta row must trigger redownload")
    XCTAssertNotNil(loaded.state.base["workspace/\(seeded.work.id.uuidString)"])
  }

  /// Unreadable encryption state waits for a redownload, so nothing goes up unsealed before it.
  func testCorruptHistoryKeysTriggersRedownload() async throws {
    _ = try await furnishAndConverge()
    try await spoil(a, sql: "INSERT OR REPLACE INTO liveMeta (key, value) VALUES ('historyKeys', '{bad')")
    let loaded = try await LiveSyncLedger.load(accountID: FakeLiveServer.accountID, from: a.database)
    XCTAssertFalse(loaded.fresh)
    XCTAssertTrue(loaded.state.baseUnread)
  }

  /// A `baseUnread` redownload must process incoming `agentretired` rows before `noteEverything()`, so a retired or
  /// made-private agent thread is never re-uploaded to the server.
  func testBaseUnreadRedownloadHonorsIncomingAgentRetirementBeforePushing() async throws {
    let seeded = try await furnishAndConverge()
    let thread = AgentThread(kind: .dewAgent, agentName: "Dew Agent", title: "Soon Retired", sourceWorkspaceID: seeded.work.id,
                             sourceProfileID: nil, surface: .panel, executionMacID: a.deviceID, sourceIsPrivate: false)
    a.library.addAgentThread(thread)
    try await a.round()
    try await b.round()
    XCTAssertNotNil(server.row(LiveSyncRecords.agentThread, thread.id.uuidString))

    // Mac A goes offline with corrupt `liveRecord.base` (`baseUnread`).
    try await spoil(a, sql: "UPDATE liveRecord SET base = '{bad' WHERE key = ?", arguments: ["page/\(seeded.child.id.uuidString)"])
    server.offline = true
    try await a.relaunch()
    XCTAssertTrue(a.live.state.baseUnread)

    // Meanwhile Mac B retires the thread (publishes `agentretired` + deletes `agentthread` on server).
    server.offline = false
    b.library.removeAgentThread(thread.id)
    try await b.round()
    XCTAssertNotNil(server.row(LiveSyncRecords.agentRetired, thread.id.uuidString))
    XCTAssertNotNil(server.row(LiveSyncRecords.agentThread, thread.id.uuidString)?.deletedAt)

    // Mac A reconnects, redownloads, and pushes: it must NOT resurrect the retired thread.
    try await a.round()
    try await b.round()
    XCTAssertNotNil(server.row(LiveSyncRecords.agentThread, thread.id.uuidString)?.deletedAt,
                    "baseUnread redownload must take incoming agentretired before noteEverything so retired thread never resurrects")
    XCTAssertNil(b.library.agentThread(thread.id))
  }

  /// Offline edits on healthy records while `baseUnread == true` keep their timestamps so newer remote edits win (LWW).
  func testOfflineEditOnHealthyRecordDuringBaseUnreadPreservesTimestamp() async throws {
    let seeded = try await furnishAndConverge()
    try await spoil(a, sql: "UPDATE liveRecord SET base = '{bad' WHERE key = ?", arguments: ["page/\(seeded.child.id.uuidString)"])
    server.offline = true
    try await a.relaunch()
    XCTAssertTrue(a.live.state.baseUnread)

    // Mac A edits healthy workspace `work` at t = 100 while offline with `baseUnread`.
    a.clock += 100
    a.library.workspace(withID: seeded.work.id)?.title = "MacA-Older"
    a.session.flushSynchronously()
    await a.session.waitForWrites()

    // Mac B edits the same workspace LATER at t = 200.
    server.offline = false
    b.clock = a.clock + 100
    b.library.workspace(withID: seeded.work.id)?.title = "MacB-Newer"
    try await b.round()

    // Mac A reconnects at t = 300: Mac B's newer edit must win.
    a.clock = b.clock + 100
    try await a.round()
    try await b.round()
    XCTAssertEqual(a.library.workspace(withID: seeded.work.id)?.title, "MacB-Newer", "Mac B's newer edit must not be overwritten by Mac A's older offline edit")
    XCTAssertEqual(b.library.workspace(withID: seeded.work.id)?.title, "MacB-Newer")
  }

  /// `FolderLayout.repair` mutating `sortKey` on healthy tabs when a pinned folder is unreadable must not push the reorder.
  func testUnreadablePinnedFolderDoesNotPushNormalizedTabOrder() async throws {
    let wasEnabled = PinnedSection.isEnabled
    PinnedSection.isEnabled = true
    defer { PinnedSection.isEnabled = wasEnabled }

    let seeded = try await furnishAndConverge()
    let pinnedFolder = PageFolder(name: "PinnedF", isPinned: true)
    seeded.work.insertFolder(pinnedFolder)
    let loosePinned = BrowserTab(url: URL(string: "https://loose-pinned.example")!, title: "LoosePinned")
    loosePinned.pinned = true
    let inFolder = BrowserTab(url: URL(string: "https://in-folder.example")!, title: "InFolder")
    inFolder.setMembership(FolderMembership(folderID: pinnedFolder.id))
    seeded.work.insertIntoTabs(inFolder, at: 0)
    seeded.work.insertIntoTabs(loosePinned, at: 1)
    FolderLayout.normalize(seeded.work)
    try await a.round()
    try await b.round()
    let orderOnB = try XCTUnwrap(b.workspace("Work")?.tabs.first { $0.id == inFolder.id }?.sortKey)

    try await spoil(a, sql: "UPDATE folder SET id = 'bad-folder-id' WHERE id = ?", arguments: [pinnedFolder.id.uuidString])
    try await a.relaunch()
    try await a.round()
    try await b.round()

    XCTAssertEqual(b.workspace("Work")?.tabs.first { $0.id == inFolder.id }?.sortKey, orderOnB,
                   "unreadable pinned folder must not push reordered tab sortKeys to Mac B")
  }
}
