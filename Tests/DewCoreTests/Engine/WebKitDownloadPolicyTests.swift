import XCTest
@testable import DewCore

/// What a WebKit page saves rather than shows (`WebKitDownloadPolicy`, Chromium's rules), and where (`DownloadNaming`,
/// `DewEngineCore`'s rules).
final class WebKitDownloadPolicyTests: XCTestCase {
  func testResponses() {
    typealias R = WebKitDownloadPolicy.Response
    let rows: [(String, Bool, String?, String?, Int?, R)] = [
      ("a page", true, "text/html", nil, 200, .show),
      ("a PDF shown inline", true, "application/pdf", "inline; filename=\"bill.pdf\"", 200, .show),
      ("an attachment WebKit can show saves", true, "application/pdf", "attachment; filename=\"bill.pdf\"", 200, .download),
      ("the type is case-insensitive", true, "text/plain", "  Attachment ;filename=a.txt", 200, .download),
      ("an unknown type is an attachment (RFC 6266)", true, "image/png", "x-unknown; filename=a.png", 200, .download),
      ("a filename-only header shows", true, "image/png", "filename=\"a.png\"", 200, .show),
      ("an inline header naming an attachment shows", true, "text/plain", "inline; filename=\"attachment.txt\"", 200, .show),
      ("an empty header shows", true, "text/plain", "", 200, .show),
      ("what WebKit can't show saves", false, "application/octet-stream", nil, 200, .download),
      ("no response type, nothing to show: saves", false, nil, nil, nil, .download),
      ("CSV saves as on Chromium", true, "text/csv", nil, 200, .download),
      ("a calendar saves as on Chromium", true, "text/calendar", nil, 200, .download),
      ("an HTTP error never saves: shown", true, "text/html", "attachment", 404, .show),
      ("an HTTP error never saves: left", false, "application/zip", nil, 500, .cancel),
      ("a blob: or data: response (no status) saves", false, "application/zip", nil, nil, .download),
    ]
    for (label, canShow, mime, disposition, status, expected) in rows {
      XCTAssertEqual(WebKitDownloadPolicy.response(canShowMIMEType: canShow, mimeType: mime, contentDisposition: disposition, statusCode: status),
                     expected, label)
    }
  }

  func testActionsThatSave() {
    func saves(_ download: Bool = false, link: Bool = true, button: Int = 1, option: Bool = false, command: Bool = false,
               shift: Bool = false, control: Bool = false) -> Bool {
      WebKitDownloadPolicy.actionSaves(shouldPerformDownload: download, isLinkClick: link, button: button, option: option, command: command,
                                       shift: shift, control: control)
    }
    XCTAssertTrue(saves(true), "<a download>")
    XCTAssertTrue(saves(true, link: false, button: 0), "a script's <a download> click, a blob: or data: export")
    XCTAssertTrue(saves(option: true), "⌥-click")
    XCTAssertFalse(saves(), "a click")
    XCTAssertFalse(saves(option: true, command: true), "⌘⌥-click is Peek's")
    XCTAssertFalse(saves(option: true, shift: true), "⇧⌥-click")
    XCTAssertFalse(saves(option: true, control: true), "⌃⌥-click")
    XCTAssertFalse(saves(button: 4, option: true), "⌥ with the middle button")
    XCTAssertFalse(saves(link: false, button: 0, option: true), "⌥ held during a script's navigation")
  }

  /// Chrome's limit on downloads a page starts by itself (`DownloadRequestLimiter`).
  func testAutomaticDownloadLimit() {
    var limit = AutomaticDownloadLimit()
    XCTAssertEqual(limit.downloadStarting(), .allow, "the first")
    XCTAssertEqual(limit.downloadStarting(), .ask, "a second nobody clicked for asks")
    limit.userInteracted()
    XCTAssertEqual(limit.downloadStarting(), .allow, "a click allows one more")
    XCTAssertEqual(limit.downloadStarting(), .ask)
    limit.answered(allow: nil)
    XCTAssertEqual(limit.downloadStarting(), .ask, "dismissed: the next asks again")
    limit.answered(allow: true)
    XCTAssertEqual([limit.downloadStarting(), limit.downloadStarting()], [.allow, .allow], "allowed: the page's next ones go")
    limit.userInteracted()
    XCTAssertEqual(limit.status, .allowAll, "a click doesn't undo an answer")
    limit.leftSite()
    XCTAssertEqual([limit.downloadStarting(), limit.downloadStarting()], [.allow, .ask], "another site starts again")
    limit.answered(allow: false)
    limit.userInteracted()
    XCTAssertEqual(limit.downloadStarting(), .refuse, "not allowed: refused, clicks or not, until another site")

    var kept = AutomaticDownloadLimit()
    XCTAssertEqual(kept.downloadStarting(remembered: false), .allow, "the first goes whatever the site's kept answer")
    XCTAssertEqual(kept.downloadStarting(remembered: false), .refuse, "a kept Don't allow answers without asking")
    var keptAllow = AutomaticDownloadLimit()
    _ = keptAllow.downloadStarting(remembered: true)
    XCTAssertEqual([keptAllow.downloadStarting(remembered: true), keptAllow.downloadStarting()], [.allow, .allow], "a kept Allow")
  }

  func testUniqueDestination() {
    let dir = URL(fileURLWithPath: "/tmp/dl", isDirectory: true)
    func name(_ n: String, taken: Set<String> = []) -> String {
      DownloadNaming.uniqueDestination(in: dir, name: n) { taken.contains(($0 as NSString).lastPathComponent) }.lastPathComponent
    }
    XCTAssertEqual(name("bill.pdf"), "bill.pdf")
    XCTAssertEqual(name("bill.pdf", taken: ["bill.pdf"]), "bill (1).pdf")
    XCTAssertEqual(name("bill.pdf", taken: ["bill.pdf", "bill (1).pdf"]), "bill (2).pdf")
    XCTAssertEqual(name("bill.pdf", taken: ["bill.pdf.crdownload"]), "bill (1).pdf", "a download under way holds its name")
    XCTAssertEqual(name("data.tar.gz", taken: ["data.tar.gz"]), "data (1).tar.gz", "split at the first dot")
    XCTAssertEqual(name(".env", taken: [".env"]), ".env (1)", "a leading dot isn't an extension")
    XCTAssertEqual(name(""), "download")
    XCTAssertEqual(name(String(repeating: "a", count: 300) + ".txt"), String(repeating: "a", count: 230) + ".txt")
  }

  /// The name a download shows: the one it's saved under, not the one offered (both engines report the offered one).
  func testShownName() {
    let dir = URL(fileURLWithPath: "/tmp/dl", isDirectory: true)
    XCTAssertEqual(DownloadNaming.shownName(suggested: "bill.pdf", destination: dir.appendingPathComponent("bill (1).pdf")), "bill (1).pdf",
                   "a second of the same name")
    XCTAssertEqual(DownloadNaming.shownName(suggested: "bill.pdf", destination: nil), "bill.pdf", "no place yet")
  }
}
