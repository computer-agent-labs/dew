import XCTest
@testable import DewCore

/// Chromium net error → error page copy.
final class ErrorPageContentTests: XCTestCase {
  private let url = URL(string: "https://docs.example.co.uk/some/page")!

  private func page(_ code: Int, url: URL? = URL(string: "https://www.example.com/a")!, canGoBack: Bool = false, seed: UInt64 = 1) -> ErrorPageContent? {
    ErrorPageContent.make(code: code, url: url, canGoBack: canGoBack, seed: seed)
  }

  func testAbortedShowsNoPage() {
    XCTAssertNil(page(-3))
  }

  func testDefaultPageShowsTheCode() throws {
    let p = try XCTUnwrap(page(-1234))
    XCTAssertEqual(p.title, "Something is going on…")
    XCTAssertEqual(p.text, "If it means anything to you, the error code is -1234.")
    XCTAssertEqual(p.action, .reload)
    XCTAssertTrue(ErrorPageContent.confusedIcons.contains(p.icon))
  }

  func testNameNotResolvedIsABadHostWithEditLink() throws {
    let p = try XCTUnwrap(page(-105))
    XCTAssertTrue(ErrorPageContent.mythicalIcons.contains(p.icon))
    XCTAssertTrue(ErrorPageContent.mythWords.map { "Is this website \($0)?" }.contains(p.title), p.title)
    XCTAssertEqual(p.text, "This website doesn't seem to exist… If it means anything to you, we call this a \"bad host\".")
    XCTAssertEqual(p.action, .editURL)
  }

  func testInvalidURLIsABadURLWithTryAgain() throws {
    let p = try XCTUnwrap(page(-300))
    XCTAssertEqual(p.text, "This website doesn't seem to exist… If it means anything to you, we call this a \"bad URL\".")
    XCTAssertEqual(p.action, .reload)
  }

  func testTimeoutsUseSlowAnimalsAndTheSite() throws {
    for code in [-7, -118] {
      let p = try XCTUnwrap(page(code))
      XCTAssertTrue(ErrorPageContent.slowIcons.contains(p.icon))
      XCTAssertEqual(p.title, "This website is sloooow!")
      XCTAssertEqual(p.text, "Something seems to be wrong with the server at example.com.")
      XCTAssertEqual(p.action, .reload)
    }
  }

  func testUnknownSchemeMentionsTheScheme() throws {
    let p = try XCTUnwrap(page(-302, url: URL(string: "zoommtg://join?id=1")))
    XCTAssertEqual(p.icon, "🙈")
    XCTAssertEqual(p.title, "Dew can't open this page…")
    XCTAssertEqual(p.text, "It's probably related to the \"zoommtg://\" at the start of the link.")
    XCTAssertEqual(p.action, .editURL)
    XCTAssertEqual(try XCTUnwrap(page(-302, url: nil)).text, "It's probably related to the \"scheme\" at the start of the link.")
  }

  func testBlockedChromiumPageIsDewCantOpenWithEditLink() throws {
    let p = try XCTUnwrap(page(-22, url: URL(string: "chrome://history-sync-optin/"), canGoBack: true))
    XCTAssertEqual(p.icon, "🙈")
    XCTAssertEqual(p.title, "Dew can't open this page…")
    XCTAssertEqual(p.text, "It's probably related to the \"chrome://\" at the start of the link.")
    XCTAssertEqual(p.action, .editURL)
  }

  func testOnlyABlockedPageShowsDewsCardInAMiniWindow() {
    XCTAssertTrue(ErrorPageContent.showsInMiniWindow(code: -22))
    for code in [-105, -106, -302, -301, -200, -3] {
      XCTAssertFalse(ErrorPageContent.showsInMiniWindow(code: code), "\(code): Chromium's own page, which retries")
    }
  }

  func testWebsiteDown() throws {
    for code in [-102, -104, -109] {
      let p = try XCTUnwrap(page(code))
      XCTAssertEqual(p.icon, "💥")
      XCTAssertEqual(p.title, "Website is down!")
      XCTAssertEqual(p.text, "The servers for example.com seem to be down. Maybe contact them?")
      XCTAssertEqual(p.action, .reload)
    }
  }

  func testConnectionDroppedAndOffline() throws {
    for code in [-101, -21, -100] {
      let p = try XCTUnwrap(page(code))
      XCTAssertEqual(p.icon, "😭")
      XCTAssertEqual(p.title, "Internet dropped!")
    }
    let offline = try XCTUnwrap(page(-106))
    XCTAssertEqual(offline.title, "No internet!")
    XCTAssertEqual(offline.text, "Oops, it looks like your internet connection is down.")
  }

  func testRedirectsAndGibberish() throws {
    XCTAssertEqual(try XCTUnwrap(page(-310)).title, "Diiizzzzyyyy")
    let gibberish = try XCTUnwrap(page(-324))
    XCTAssertEqual(gibberish.title, "Confused!")
    XCTAssertEqual(gibberish.action, .editURL)
    XCTAssertEqual(try XCTUnwrap(page(-320, canGoBack: true)).action, .goBack)
  }

  func testFileNotFoundUsesSiteAndBackOrEdit() throws {
    let p = try XCTUnwrap(page(-6, url: url))
    XCTAssertTrue(ErrorPageContent.mythWords.map { "Is this webpage \($0)?" }.contains(p.title))
    XCTAssertEqual(p.text, "This webpage doesn't seem to exist on example.co.uk.")
    XCTAssertEqual(p.action, .editURL)
    XCTAssertEqual(try XCTUnwrap(page(-6, canGoBack: true)).action, .goBack)
  }

  func testSSLAndCertificates() throws {
    let ssl = try XCTUnwrap(page(-107))
    XCTAssertEqual(ssl.title, "This connection is not secure.")
    XCTAssertEqual(ssl.text, "We can't connect safely to example.com due to something called an \"SSL error\".")
    for code in [-200, -202, -219, -299] {
      let cert = try XCTUnwrap(page(code))
      XCTAssertEqual(cert.icon, "✋")
      XCTAssertEqual(cert.title, "This connection is not private")
      XCTAssertEqual(cert.action, .forceReload)
      XCTAssertTrue(cert.text.contains("“www.example.com”"))
    }
    let client = try XCTUnwrap(page(-110))
    XCTAssertEqual(client.icon, "🌸")
    XCTAssertEqual(client.title, "Oopsy Daisy")
    XCTAssertEqual(try XCTUnwrap(page(-117, canGoBack: true)).action, .goBack)
  }

  func testActionTitles() {
    XCTAssertEqual(ErrorPageContent.Action.reload.rawValue, "Try Again")
    XCTAssertEqual(ErrorPageContent.Action.forceReload.rawValue, "Ignore and Continue")
    XCTAssertEqual(ErrorPageContent.Action.editURL.rawValue, "Edit Link")
    XCTAssertEqual(ErrorPageContent.Action.goBack.rawValue, "Go Back")
  }

  func testSeedIsStableAndVaries() {
    XCTAssertEqual(page(-105, seed: 42), page(-105, seed: 42))
    let icons = Set((0..<64).compactMap { page(-105, seed: UInt64($0))?.icon })
    XCTAssertGreaterThan(icons.count, 3)
    let titles = Set((0..<64).compactMap { page(-105, seed: UInt64($0))?.title })
    XCTAssertEqual(titles.count, 3)
  }

  func testSecondLevelDomain() {
    XCTAssertEqual(SiteName.secondLevelDomain(of: URL(string: "https://a.b.example.com/x")), "example.com")
    XCTAssertEqual(SiteName.secondLevelDomain(of: URL(string: "https://www.bbc.co.uk")), "bbc.co.uk")
    XCTAssertEqual(SiteName.secondLevelDomain(of: URL(string: "http://localhost:8080")), "localhost")
    XCTAssertNil(SiteName.secondLevelDomain(of: URL(string: "about:blank")))
    XCTAssertEqual(SiteName.origin(of: URL(string: "https://intranet.example.com:8443/a")), "https://intranet.example.com:8443")
  }
}
