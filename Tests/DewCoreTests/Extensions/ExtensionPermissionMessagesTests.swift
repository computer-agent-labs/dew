import XCTest
@testable import DewCore

final class ExtensionPermissionMessagesTests: XCTestCase {
  private func lines(_ manifest: [String: Any]) -> [String] { ExtensionPermissionMessages.lines(manifest) }

  func testSiteAccessInChromesWords() {
    XCTAssertEqual(lines(["host_permissions": ["<all_urls>"]]), ["Read and change all your data on all websites"])
    XCTAssertEqual(lines(["host_permissions": ["*://*/*"]]), ["Read and change all your data on all websites"])
    XCTAssertEqual(lines(["content_scripts": [["matches": ["https://*/*"]]]]), ["Read and change all your data on all websites"],
                   "content scripts' sites count")
    XCTAssertEqual(lines(["host_permissions": ["https://mail.example.com/*"]]), ["Read and change your data on mail.example.com"])
    XCTAssertEqual(lines(["host_permissions": ["https://*.example.com/*", "https://a.test:8080/*"]]),
                   ["Read and change your data on all example.com sites and a.test"])
    XCTAssertEqual(lines(["host_permissions": ["https://a.test/*", "https://b.test/*", "https://c.test/*"]]),
                   ["Read and change your data on a.test, b.test, and c.test"])
    XCTAssertEqual(lines(["host_permissions": ["https://a.test/*", "https://b.test/*", "https://c.test/*", "https://d.test/*"]]),
                   ["Read and change your data on a number of websites"])
    XCTAssertEqual(lines(["permissions": ["https://a.test/*", "storage"]]), ["Read and change your data on a.test"], "MV2 hosts")
    XCTAssertEqual(lines(["host_permissions": ["file:///*", "chrome://favicon/*"]]), [], "not websites")
  }

  func testMergesAsChromeDoes() {
    XCTAssertEqual(lines(["permissions": ["tabs"]]), ["Read your browsing history"])
    XCTAssertEqual(lines(["permissions": ["tabs", "history"]]), ["Read and change your browsing history on all your signed-in devices"])
    XCTAssertEqual(lines(["permissions": ["tabs", "notifications"], "host_permissions": ["<all_urls>"]]),
                   ["Read and change all your data on all websites", "Display notifications"], "every site takes in the tabs' line")
    XCTAssertEqual(lines(["permissions": ["debugger"]]), ["Read and change all your data on all websites", "Access the page debugger backend"])
    XCTAssertEqual(lines(["permissions": ["storage", "alarms", "userScripts", "activeTab", "scripting"]]), [], "no warnings")
  }

  /// uBO Lite's copy without site access vs. its current version: the new line is the site access.
  func testWhatsNewBetweenTwoManifests() {
    let copy: [String: Any] = ["permissions": ["declarativeNetRequest", "storage"]]
    let current: [String: Any] = ["permissions": ["declarativeNetRequest", "storage"], "host_permissions": ["<all_urls>"]]
    let had = lines(copy), wanted = lines(current)
    XCTAssertEqual(wanted.filter { !had.contains($0) }, ["Read and change all your data on all websites"])
    XCTAssertEqual(ExtensionPermissionMessages.lines(forManifest: "not json"), [])
  }

  /// One line under an extension's name: a few words for each, two shown, then a count.
  func testSummaryInAFewWords() {
    let all = ExtensionPermissionMessages.allSites
    XCTAssertEqual(ExtensionPermissionMessages.summary([all, "Communicate with cooperating native applications", "Display notifications"]),
                   "All sites · Native app · +1 more")
    XCTAssertEqual(ExtensionPermissionMessages.summary(["Read and change your data on example.com and api.example.com"]),
                   "example.com, api.example.com")
    XCTAssertEqual(ExtensionPermissionMessages.summary(["Read and change your data on all example.com sites"]), "All example.com sites")
    XCTAssertEqual(ExtensionPermissionMessages.summary(["Read data you copy and paste", "Modify data you copy and paste"]), "Clipboard",
                   "the same words once")
    XCTAssertEqual(ExtensionPermissionMessages.summary([]), "Asks for no special access")
  }
}
