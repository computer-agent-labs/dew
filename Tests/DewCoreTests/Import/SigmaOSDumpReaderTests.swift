import GRDB
import XCTest
@testable import DewCore

/// A SigmaOS cloud session ("dump") read for the SigmaOS import.
@MainActor
final class SigmaOSDumpReaderTests: XCTestCase {
  private let work = UUID(), archived = UUID(), privateWS = UUID(), shared = UUID()
  private let root = UUID(), child = UUID(), side = UUID(), fresh = UUID(), old = UUID()
  private let tag = UUID()

  /// A dump as SigmaOS 1.19.0.4 writes one, with what such a dump can hold: a second "Shared with me" under another id,
  /// a fresh new page, a duplicated history URL, a Float zoom, SigmaOS's older content blocker switch.
  private func dump(time: Double = 1_790_000_000.25) -> [String: Any] {
    let pins = Data(try! JSONSerialization.data(withJSONObject: [String(repeating: "a", count: 32), "not-an-id"])).base64EncodedString()
    return [
      "properties": ["appBuild": "1.19.0.4", "time": time, "deviceName": "Ann's Mac", "options": ["includeCookies": true, "includePrivate": true]],
      "userData": ["userId": UUID().uuidString, "workspaces": [work.uuidString, shared.uuidString, privateWS.uuidString],
                   "archivedWorkspaces": [archived.uuidString], "currentWorkspace": work.uuidString, "allTags": [tag.uuidString]],
      "workspaces": [
        ["id": work.uuidString, "title": "Work", "icon": "💼", "separateCookies": true, "tabs": [root.uuidString, child.uuidString, side.uuidString, fresh.uuidString],
         "primaryTab": child.uuidString, "secondaryTab": side.uuidString, "pinnedExtensionsData": pins],
        ["id": shared.uuidString, "title": "Shared with me", "tabs": []],
        ["id": privateWS.uuidString, "title": "Secret", "isPrivate": true, "separateCookies": true, "tabs": []],
        ["id": archived.uuidString, "title": "Old", "archivedTimestamp": 1_700_000_000.0, "tabs": [old.uuidString]],
      ],
      "tabs": [
        ["id": root.uuidString, "url": "https://a.com", "title": "A", "children": [child.uuidString], "locked": true, "lockedUrl": "https://a.com"],
        ["id": child.uuidString, "url": "https://a.com/1", "title": "A1", "overriddenTitle": "Mine"],
        ["id": side.uuidString, "url": "https://s.com", "title": "S", "displayInSideView": true],
        ["id": fresh.uuidString, "url": "sigma://newpage", "title": ""],
        ["id": old.uuidString, "url": "https://old.com", "title": "Old page"],
        ["url": "https://no-id.com"],
      ],
      "historyItems": [
        ["url": "https://a.com", "visitCountScore": 200, "tags": [tag.uuidString], "historyVisits": [["visitTime": 1_789_000_000.0, "title": "A", "score": 100]]],
        ["url": "https://a.com", "visitCountScore": 100, "historyVisits": [["visitTime": 1_789_500_000.0, "title": "A again"]]],
        ["url": " not a url"],
      ],
      "tags": [["id": tag.uuidString, "name": "Read", "color": "teal"]],
      "pagePreferences": [
        ["host": "meet.google.com", "enableCamera": 1, "enableMicrophone": 1, "zoomLevel": 1.100000023841858, "enableContentBlockers": true],
        ["enablePopOuts": 1],
      ],
      "cookies": [
        "default": [["domain": ".a.com", "path": "/", "name": "sid", "value": "1", "secure": true, "expires": 1_900_000_000.0],
                    ["domain": "a.com", "name": "temp", "value": "2", "secure": false]],
        work.uuidString: [["domain": "w.com", "path": "/", "name": "w", "value": "3", "secure": false]],
        privateWS.uuidString: [["domain": "p.com", "path": "/", "name": "p", "value": "4", "secure": false]],
        "junk": [["domain": "j.com"]],
      ],
      "todos": [["id": UUID().uuidString, "title": "Not ported"]],
      "sharedPages": [], "nudgeDismissEvents": [],
    ]
  }

  private func data(_ object: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: object) }

  func testReadsWorkspacesPagesHistorySettingsAndCookiesAsTheImportTakesThem() throws {
    let cloud = try SigmaOSDumpReader.read(data(dump()), expectedTime: 1_790_000_000.25)
    let s = cloud.snapshot
    XCTAssertEqual(s.sourceStoreUUID, "sigmaos-cloud:1790000000.25")
    XCTAssertEqual(s.workspaces.map(\.title), ["Work", "Shared with me", "Secret", "Old"])
    XCTAssertEqual(s.workspaces[1].id, SigmaOSWorkspace.sharedWithMeID, "SigmaOS's rule: Shared with me under another id is remapped")
    XCTAssertEqual(s.currentWorkspaceID, work)
    let ws = s.workspaces[0]
    XCTAssertEqual(ws.tabs.map(\.title), ["A", "A1", "S"], "the fresh new page is dropped")
    XCTAssertEqual(ws.tabs[1].parentID, root)
    XCTAssertEqual(ws.primaryTabID, child)
    XCTAssertEqual(ws.secondaryTabID, side)
    XCTAssertEqual(ws.pinnedExtensionIDs, [String(repeating: "a", count: 32)])
    XCTAssertTrue(ws.separateCookies)
    XCTAssertTrue(s.workspaces[3].isArchived)
    XCTAssertEqual(s.workspaces[3].tabs.map(\.title), ["Old page"])
    XCTAssertEqual(s.history.count, 1, "one item per URL")
    XCTAssertEqual(s.history[0].visits.map(\.title), ["A", "A again"])
    XCTAssertEqual(s.history[0].visitCount, 2)
    XCTAssertEqual(s.history[0].visitCountScore, 300)
    XCTAssertEqual(s.history[0].tagIDs, [tag])
    XCTAssertEqual(s.tags.map(\.name), ["Read"])
    XCTAssertEqual(s.pagePreferences.count, 2)
    XCTAssertEqual(s.pagePreferences[0].zoomFactor, 1.1)
    XCTAssertEqual(s.pagePreferences[0].adBlocker, 1)
    XCTAssertNil(s.pagePreferences[1].host, "the default row comes last")
    XCTAssertEqual(s.pagePreferences[1].popOutsEnabled, false)
    XCTAssertEqual(cloud.cookies[.userDefault]?.map(\.name), ["sid", "temp"])
    XCTAssertEqual(cloud.cookies[.userDefault]?[1].path, "/")
    XCTAssertNil(cloud.cookies[.userDefault]?[1].expiresDate, "a session cookie")
    XCTAssertEqual(cloud.cookies[.workspace(work)]?.map(\.name), ["w"])
    XCTAssertNil(cloud.cookies[.workspace(privateWS)], "private workspaces have no store")
    XCTAssertEqual(cloud.cookieCount, 3)
  }

  func testTheImportMergesItLikeTheLocalDataOnce() throws {
    let db = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    let service = SigmaOSImportService(library: library, database: db)
    let cloud = try SigmaOSDumpReader.read(data(dump()))
    let summary = try service.apply(cloud.snapshot)
    XCTAssertEqual(summary.workspaces, 2, "Work and Secret; Shared with me is empty")
    XCTAssertEqual(summary.archivedWorkspaces, 1)
    XCTAssertEqual(summary.tabs, 4)
    XCTAssertEqual(summary.historyItems, 1)
    XCTAssertEqual(summary.visits, 2)
    XCTAssertEqual(library.workspaces.first { $0.id == work }?.primaryTab?.title, "A1")
    XCTAssertTrue(try service.apply(cloud.snapshot).alreadyImported, "the same cloud session twice")
    XCTAssertFalse(try service.apply(try SigmaOSDumpReader.read(data(dump(time: 1_790_000_100))).snapshot).alreadyImported, "a newer one is another")
  }

  func testOnlyPagesDewOpensComeFromACloudSession() throws {
    let ws = UUID(), ok = UUID(), js = UUID(), file = UUID(), dataPage = UUID(), wrapped = UUID(), child = UUID(), dew = UUID()
    let dump: [String: Any] = [
      "properties": ["time": 1.0],
      "userData": ["workspaces": [ws.uuidString]],
      "workspaces": [["id": ws.uuidString, "title": "W", "tabs": [ok, js, child, file, dataPage, wrapped, dew].map(\.uuidString)]],
      "tabs": [
        ["id": ok.uuidString, "url": "https://a.com", "title": "A"],
        ["id": js.uuidString, "url": "javascript:alert(1)", "title": "JS", "children": [child.uuidString]],
        ["id": child.uuidString, "url": "https://child.com", "title": "Child"],
        ["id": file.uuidString, "url": "file:///etc/passwd", "title": "File"],
        ["id": dataPage.uuidString, "url": "data:text/html,<script>1</script>", "title": "Data"],
        ["id": wrapped.uuidString, "url": "sigmaos-history://restore?url=javascript%3Aalert(1)", "title": "Wrapped"],
        ["id": dew.uuidString, "url": "sigma://settings", "title": "Not a page of Dew's"],
      ],
      "historyItems": [["url": "https://a.com"], ["url": "javascript:alert(1)"], ["url": "file:///etc/passwd"], ["url": "sigma://settings"]],
    ]
    let s = try SigmaOSDumpReader.read(data(dump)).snapshot
    XCTAssertEqual(s.workspaces.first?.tabs.map(\.title), ["A", "Child"], "a SigmaOS page other than its New Page doesn't come")
    XCTAssertNil(s.workspaces.first?.tabs.first { $0.title == "Child" }?.parentID, "its parent didn't come, so it moves up")
    XCTAssertEqual(s.history.map(\.url), ["https://a.com"])
  }

  func testRefusesWhatIsntADumpOrChangedWhileDownloading() {
    XCTAssertThrowsError(try SigmaOSDumpReader.read(Data("nope".utf8))) { XCTAssertEqual($0 as? SigmaOSDumpReader.ReadError, .notADump) }
    XCTAssertThrowsError(try SigmaOSDumpReader.read(data(["workspaces": []]))) { XCTAssertEqual($0 as? SigmaOSDumpReader.ReadError, .notADump) }
    XCTAssertThrowsError(try SigmaOSDumpReader.read(data(dump()), expectedTime: 1_790_000_000.5)) {
      XCTAssertEqual($0 as? SigmaOSDumpReader.ReadError, .changedWhileDownloading)
    }
    // Wrong shapes everywhere: skipped, never a crash.
    let hostile: [String: Any] = ["properties": ["time": 1], "userData": "x", "workspaces": [1, "a", ["id": 3]], "tabs": [NSNull()],
                                  "historyItems": [["url": 5]], "cookies": ["default": "x"], "pagePreferences": [["zoomLevel": -1]]]
    XCTAssertNoThrow(try SigmaOSDumpReader.read(data(hostile)))
  }
}
