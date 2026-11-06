import AppKit
import XCTest
@testable import DewCore

/// Pages left behind once they did their job (`LeftoverPages`): the rules, and the runtime closing them.
@MainActor
final class LeftoverPagesTests: XCTestCase {
  private final class Host: TabRuntimeHost {
    var popups: [(any BrowserHandle, BrowserTab)] = []
    var closedPopups: [any BrowserHandle] = []
    var appQuestions: [any ExternalProtocolRequest] = []
    func presentPopup(_ popup: any BrowserHandle, for source: BrowserTab) { popups.append((popup, source)) }
    func popupDidClose(_ popup: any BrowserHandle) { closedPopups.append(popup) }
    func present(externalProtocol: any ExternalProtocolRequest, for tab: BrowserTab?) { appQuestions.append(externalProtocol) }
  }

  private var engine: MockBrowserEngine!
  private var library: BrowserLibrary!
  private var ws: Workspace!
  private var actions: BrowserActions!
  private var runtime: TabRuntime!
  private var host: Host!
  private var effects: RecordingEffects!
  private var opened: [URL] = []

  override func setUp() async throws {
    engine = MockBrowserEngine(loadDuration: .zero)
    library = BrowserLibrary()
    ws = Workspace(title: "W")
    library.addToWorkspaces(ws)
    library.currentWorkspace = ws
    effects = RecordingEffects()
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: "leftover-\(UUID())")!), effects: effects)
    runtime = TabRuntime(engine: engine, library: library, actions: actions, preferences: actions.preferences, history: nil)
    host = Host()
    runtime.host = host
    // Its default reads the keys held right now on this Mac: a ⌘ pressed anywhere during a run changes where links open.
    runtime.linkClickModifiers = { [] }
    runtime.signInGrace = 0.05
    opened = []
    runtime.openInOtherApp = { [weak self] url in self?.opened.append(url); return true }
    runtime.hasAppToOpen = { _ in true }
  }

  private func openTab(_ url: String) async -> BrowserTab {
    let tab = actions.createTab(in: ws, url: URL(string: url)!, switchToTab: true)!
    runtime.ensureBrowser(for: tab)
    await settle()
    return tab
  }

  private func mock(_ tab: BrowserTab) -> MockBrowserHandle { runtime.browser(for: tab) as! MockBrowserHandle }

  private func settle(_ seconds: Double = 0.02) async {
    await Task.yield()
    try? await Task.sleep(for: .seconds(seconds))
  }

  /// `source` opens `url` as a switched-to subpage, shown on screen.
  private func openSubpage(_ url: String, from source: BrowserTab) async throws -> BrowserTab {
    let before = Set(source.childTabs.map(\.id))
    mock(source).simulateWindowOpen(url: URL(string: url)!, disposition: .newForegroundTab)
    await settle()
    let child = try XCTUnwrap(source.childTabs.first { !before.contains($0.id) }, "subpage")
    runtime.setVisibleTabs([child])
    return child
  }

  // MARK: Rules

  func testSignInPages() {
    for url in ["https://accounts.google.com/o/oauth2/v2/auth?client_id=1", "https://github.com/login/oauth/authorize?client_id=1",
                "https://acme.okta.com/app/x", "https://slack.com/openid/connect/authorize", "https://www.facebook.com/v19.0/dialog/oauth",
                "https://discord.com/oauth2/authorize", "https://example.com/?client_id=a&redirect_uri=https%3A%2F%2Fb.com",
                "https://zoom.us/signin", "https://login.microsoftonline.com/common/oauth2/v2.0/authorize"] {
      XCTAssertTrue(LeftoverPages.isSignInPage(URL(string: url)!), url)
    }
    for url in ["https://example.com/blog/post", "https://example.com/?client_id=a", "https://news.site/authors/jane",
                "mailto:a@b.c", "https://example.com/connect"] {
      XCTAssertFalse(LeftoverPages.isSignInPage(URL(string: url)!), url)
    }
  }

  func testSignInTrail() throws {
    var trail = try XCTUnwrap(LeftoverPages.SignInTrail(openerURL: URL(string: "https://www.app.test/home")))   // a pop-up
    trail.navigated(to: URL(string: "https://app.test/google-start")!, sentByPage: false)
    XCTAssertFalse(trail.signingIn)
    trail.navigated(to: URL(string: "https://accounts.google.com/o/oauth2/auth")!, sentByPage: true)
    XCTAssertTrue(trail.signingIn)
    XCTAssertFalse(trail.returned)
    trail.navigated(to: URL(string: "https://auth.app.test/callback?code=1")!, sentByPage: true)
    XCTAssertTrue(trail.returned, "back on the opener's site (same site, another host), sent by the provider")
    trail.navigated(to: URL(string: "https://app.test/dashboard")!, sentByPage: true)
    XCTAssertTrue(trail.returned, "the site's own redirect after the callback")

    var clickedBack = try XCTUnwrap(LeftoverPages.SignInTrail(openerURL: URL(string: "https://app.test/")))
    clickedBack.navigated(to: URL(string: "https://accounts.google.com/signin")!, sentByPage: false)
    clickedBack.navigated(to: URL(string: "https://app.test/pricing")!, sentByPage: false)
    XCTAssertFalse(clickedBack.returned, "the person went back to the site themselves")

    var notSignIn = try XCTUnwrap(LeftoverPages.SignInTrail(openerURL: URL(string: "https://app.test/")))
    notSignIn.navigated(to: URL(string: "https://docs.other.test/guide")!, sentByPage: false)
    notSignIn.navigated(to: URL(string: "https://app.test/")!, sentByPage: true)
    XCTAssertFalse(notSignIn.returned, "another site that isn't a sign-in")

    var silentSSO = try XCTUnwrap(LeftoverPages.SignInTrail(openerURL: URL(string: "https://mail.company.test/"), fromSignInPageOnly: true))
    silentSSO.navigated(to: URL(string: "https://wiki.company.test/page")!, sentByPage: false)
    silentSSO.navigated(to: URL(string: "https://company.okta.com/app/sso")!, sentByPage: true)
    silentSSO.navigated(to: URL(string: "https://wiki.company.test/page")!, sentByPage: true)
    XCTAssertFalse(silentSSO.returned, "a page the person opened, signed in by itself on the way: the page they wanted")
    var signInSubpage = try XCTUnwrap(LeftoverPages.SignInTrail(openerURL: URL(string: "https://mail.company.test/"), fromSignInPageOnly: true))
    signInSubpage.navigated(to: URL(string: "https://company.okta.com/app/sso")!, sentByPage: false)
    signInSubpage.navigated(to: URL(string: "https://wiki.company.test/callback")!, sentByPage: true)
    XCTAssertTrue(signInSubpage.returned, "a subpage opened at a sign-in page")

    XCTAssertNil(LeftoverPages.SignInTrail(openerURL: URL(string: "about:blank")))
  }

  func testBackOffset() {
    let zoom = URL(string: "https://us02web.zoom.us/j/1#success")!
    func entries(_ urls: [String]) -> [NavigationEntry] {
      urls.enumerated().map { NavigationEntry(offset: $0.offset - (urls.count - 1), url: URL(string: $0.element), title: "") }
    }
    XCTAssertNil(LeftoverPages.backOffset(in: entries(["https://zoom.us/j/1", "https://us02web.zoom.us/j/1", zoom.absoluteString]), from: zoom),
                 "only the launcher's own pages: it closes")
    XCTAssertEqual(LeftoverPages.backOffset(in: entries(["https://calendar.test/", "https://zoom.us/j/1", zoom.absoluteString]), from: zoom), -2,
                   "back past the launcher's redirect to the page before it")
    XCTAssertNil(LeftoverPages.backOffset(in: entries(["about:blank", zoom.absoluteString]), from: zoom))

    // A sign-in the app started (a link from the app): its sign-in pages are spent, never gone back to.
    let google = "https://accounts.google.com/signin/oauth/consent?authuser=0&client_id=1"
    let superhuman = URL(string: "https://mail.superhuman.com/~auth/google/callback?code=1")!
    XCTAssertNil(LeftoverPages.backOffset(in: entries(["https://accounts.google.com/o/oauth2/v2/auth?client_id=1&redirect_uri=x",
                                                      google, superhuman.absoluteString]), from: superhuman),
                 "Google's \"Continue\" page, then the app's page that opened it: it closes")
    XCTAssertNil(LeftoverPages.backOffset(in: entries(["https://zoom.us/signin", google, zoom.absoluteString]), from: zoom),
                 "Zoom's own sign-in, then Google's: it closes")
    XCTAssertEqual(LeftoverPages.backOffset(in: entries(["https://calendar.test/", "https://zoom.us/signin", google,
                                                        zoom.absoluteString]), from: zoom), -3,
                   "back past the sign-in to the page the person was on")
  }

  // MARK: App links

  func testSubpageThatOpenedAnAppClosesAndItsOpenerIsBack() async throws {
    let source = await openTab("https://calendar.test/event")
    let child = try await openSubpage("https://zoom.test/j/1", from: source)
    XCTAssertTrue(ws.primaryTab === child)
    let link = URL(string: "zoommtg://zoom.us/join?confno=1")!
    let engineRequest = mock(child).simulateExternalProtocol(link)
    let question = try XCTUnwrap(host.appQuestions.last, "\"Open <App>?\" asked")
    XCTAssertTrue(opened.isEmpty)
    question.respond(open: true, remember: false)
    XCTAssertEqual(opened, [link], "the runtime opens the app")
    XCTAssertEqual(engineRequest.response?.open, false, "never the engine")
    await settle()
    XCTAssertTrue(child.liveState.pendingDeletion, "the subpage closed")
    XCTAssertTrue(ws.primaryTab === source, "its opener is back")
    let toast = try XCTUnwrap(effects.toasts.last)
    XCTAssertTrue(toast.title.hasPrefix("Opened in "), toast.title)
    XCTAssertTrue(toast.showsUndo)

    effects.performUndo()
    XCTAssertFalse(child.liveState.pendingDeletion, "Undo brings it back")
    XCTAssertTrue(ws.tabsArray.contains(child))
    runtime.ensureBrowser(for: child)
    await settle()
    mock(child).simulateExternalProtocol(link)
    host.appQuestions.last?.respond(open: true, remember: false)
    await settle()
    XCTAssertFalse(child.liveState.pendingDeletion, "brought back, it stays when it opens the app again as it loads")
  }

  func testNoQuestionForALinkNoAppOpens() async throws {
    let tab = await openTab("https://zoom.test/j/1")
    runtime.hasAppToOpen = { _ in false }
    let engineRequest = mock(tab).simulateExternalProtocol(URL(string: "zoommtg://zoom.us/join?confno=1")!)
    XCTAssertTrue(host.appQuestions.isEmpty, "no \"Open another app?\"")
    XCTAssertEqual(engineRequest.response?.open, false, "the engine is told no")
    XCTAssertTrue(opened.isEmpty)
    await settle()
    XCTAssertFalse(tab.liveState.pendingDeletion, "the page stays")
  }

  func testLauncherPageInATabWithEarlierPagesGoesBack() async throws {
    let tab = await openTab("https://news.test/")
    mock(tab).load(URL(string: "https://calendar.test/event")!)
    await settle()
    mock(tab).load(URL(string: "https://zoom.test/j/1")!)
    await settle()
    for _ in 0..<2 {   // asked again before it's gone: still one page back
      mock(tab).simulateExternalProtocol(URL(string: "zoommtg://zoom.us/join?confno=1")!)
      host.appQuestions.last?.respond(open: true, remember: false)
    }
    await settle()
    XCTAssertFalse(tab.liveState.pendingDeletion, "the page stays")
    XCTAssertEqual(mock(tab).state.url?.host(), "calendar.test", "back on the page before the launcher")
  }

  func testLinkFromAnotherAppThatSignedInAndOpenedTheAppCloses() async throws {
    // Superhuman's (or Zoom's) "Sign in with Google": the app opens Google's page, Continue, the app's page opens it.
    let tab = await openTab("https://accounts.google.com/o/oauth2/v2/auth?client_id=1&redirect_uri=x")
    XCTAssertNil(tab.liveState.opener, "a link from another app has no opener")
    mock(tab).load(URL(string: "https://accounts.google.com/signin/oauth/consent?client_id=1")!)
    await settle()
    mock(tab).load(URL(string: "https://mail.superhuman.test/~auth/google/callback?code=1")!)
    await settle()
    mock(tab).simulateExternalProtocol(URL(string: "superhuman://auth?code=1")!)
    host.appQuestions.last?.respond(open: true, remember: false)
    await settle()
    XCTAssertTrue(tab.liveState.pendingDeletion, "closes, not back on Google's \"Continue\" page")
    XCTAssertTrue(try XCTUnwrap(effects.toasts.last).showsUndo)
  }

  func testPagesStayWhenTheClickWasTheirs() async throws {
    let source = await openTab("https://open.spotify.test/track/1")
    let child = try await openSubpage("https://open.spotify.test/album/2", from: source)
    let link = URL(string: "spotify:album:2")!
    mock(child).simulateExternalProtocol(link, userGesture: true)
    host.appQuestions.last?.respond(open: true, remember: false)
    await settle()
    XCTAssertEqual(opened, [link])
    XCTAssertFalse(child.liveState.pendingDeletion, "\"Open in app\" clicked: the person is using the page")

    mock(child).simulateExternalProtocol(link)
    host.appQuestions.last?.respond(open: false, remember: false)
    await settle()
    XCTAssertFalse(child.liveState.pendingDeletion, "Cancel: the page stays")
    mock(child).simulateExternalProtocol(link, userGesture: true)
    host.appQuestions.last?.respond(open: true, remember: false)
    await settle()
    XCTAssertTrue(child.liveState.pendingDeletion, "it had asked by itself first (Zoom's \"Launch Meeting\" after a Cancel)")

    let reopened = try await openSubpage("https://open.spotify.test/album/3", from: source)
    mock(reopened).simulateExternalProtocol(link)
    host.appQuestions.last?.respond(open: false, remember: false)
    mock(reopened).load(URL(string: "https://open.spotify.test/album/4")!)
    await settle()
    mock(reopened).simulateExternalProtocol(link, userGesture: true)
    host.appQuestions.last?.respond(open: true, remember: false)
    await settle()
    XCTAssertFalse(reopened.liveState.pendingDeletion, "a new page in it is no launcher")
  }

  /// Another app's link (`otherapp://`): the navigation is the engine's to hand on (the page and a
  /// frame alike), and its ask is "Open <App>?", the app opened only once the person says so.
  func testAnotherAppsLinkIsAskedBeforeItOpens() async throws {
    let page = await openTab("https://site.test/")
    let handle = mock(page)
    let link = URL(string: "otherapp://00000000-0000-0000-0000-000000000000/token")!
    for isMainFrame in [true, false] {
      let request = NavigationRequest(url: link, isMainFrame: isMainFrame, userGesture: true, isRedirect: false, transition: "link")
      XCTAssertEqual(handle.delegate?.browser(handle, decidePolicyFor: request), .allow, "main frame: \(isMainFrame)")
    }
    let engineRequest = handle.simulateExternalProtocol(link, userGesture: true)
    XCTAssertEqual(host.appQuestions.map(\.url), [link], "asked")
    XCTAssertTrue(opened.isEmpty, "nothing opened before the answer")
    host.appQuestions.last?.respond(open: true, remember: false)
    XCTAssertEqual(opened, [link])
    XCTAssertEqual(engineRequest.response?.open, false, "the runtime opens it, never the engine")
  }

  func testAlwaysAllowIsKeptAndNotAskedAgain() async throws {
    let link = URL(string: "facetime:e2e@example.invalid")!
    guard let appID = NSWorkspace.shared.urlForApplication(toOpen: link).flatMap({ Bundle(url: $0)?.bundleIdentifier }) else {
      throw XCTSkip("no facetime: handler")
    }
    let page = await openTab("https://site.test/")
    mock(page).simulateExternalProtocol(link, userGesture: true)
    host.appQuestions.last?.respond(open: true, remember: true)
    XCTAssertEqual(actions.preferences.appsOpenedWithoutAsking, [appID])
    let asked = host.appQuestions.count
    let engineRequest = mock(page).simulateExternalProtocol(link, userGesture: true)
    XCTAssertEqual(host.appQuestions.count, asked, "not asked again")
    XCTAssertEqual(opened, [link, link])
    XCTAssertEqual(engineRequest.response?.open, false)
  }

  func testPopupThatOpenedAnAppCloses() async throws {
    let source = await openTab("https://site.test/")
    mock(source).simulateWindowOpen(url: URL(string: "https://zoom.test/j/1")!, disposition: .newPopup)
    await settle()
    let popup = try XCTUnwrap(host.popups.last?.0 as? MockBrowserHandle)
    popup.simulateExternalProtocol(URL(string: "zoommtg://zoom.us/join?confno=1")!)
    host.appQuestions.last?.respond(open: true, remember: false)
    XCTAssertEqual(opened.count, 1)
    await settle()
    XCTAssertTrue(host.closedPopups.contains { $0 === popup })
    XCTAssertNil(source.liveState.popupBrowserID)
  }

  // MARK: Sign-in pages

  func testSignInSubpageSentBackClosesAndItsOpenerReloads() async throws {
    let source = await openTab("https://app.test/login")
    let reloads = mock(source).reloadCount
    let child = try await openSubpage("https://accounts.google.com/o/oauth2/auth?client_id=1", from: source)
    mock(child).simulateNavigation(to: URL(string: "https://app.test/auth/callback?code=1")!)
    await settle()
    XCTAssertFalse(child.liveState.pendingDeletion, "it gets a moment to close itself")
    await settle(0.15)
    XCTAssertTrue(child.liveState.pendingDeletion, "then closes")
    XCTAssertTrue(ws.primaryTab === source, "the page the sign-in started from is shown")
    XCTAssertEqual(mock(source).reloadCount, reloads + 1, "and reloaded, signed in")
    let toast = try XCTUnwrap(effects.toasts.last)
    XCTAssertEqual(toast.title, "Signed in")
    XCTAssertTrue(toast.showsUndo)
  }

  func testSignInSubpageThatClosesItselfGoesBackToItsOpener() async throws {
    let source = await openTab("https://app.test/login")
    let other = await openTab("https://other.test/")
    actions.goToTab(source)
    let reloads = mock(source).reloadCount
    let child = try await openSubpage("https://accounts.google.com/o/oauth2/auth?client_id=1", from: source)
    other.lastAccessed = Date().addingTimeInterval(10)   // the last page shown isn't the opener
    mock(child).simulateNavigation(to: URL(string: "https://app.test/auth/callback?code=1")!)
    mock(child).simulateWindowClose()
    XCTAssertTrue(child.liveState.pendingDeletion)
    XCTAssertTrue(ws.primaryTab === source, "back to the opener")
    await settle(0.15)
    XCTAssertEqual(mock(source).reloadCount, reloads, "the page handled it: not reloaded")
    XCTAssertFalse(effects.toasts.contains { $0.title == "Signed in" })
  }

  func testSignInSubpageStaysWhenThePersonGoesBackThemselves() async throws {
    let source = await openTab("https://app.test/login")
    let child = try await openSubpage("https://accounts.google.com/o/oauth2/auth?client_id=1", from: source)
    mock(child).simulateNavigation(to: URL(string: "https://app.test/pricing")!, userGesture: true, isRedirect: false)
    await settle(0.2)
    XCTAssertFalse(child.liveState.pendingDeletion)
  }

  func testSignInSubpageStaysWhenItsOpenerIsGone() async throws {
    let source = await openTab("https://app.test/login")
    let child = try await openSubpage("https://accounts.google.com/o/oauth2/auth?client_id=1", from: source)
    child.parent = nil
    actions.removeTab(source, userInitiated: false)
    mock(child).simulateNavigation(to: URL(string: "https://app.test/auth/callback?code=1")!)
    await settle(0.2)
    XCTAssertFalse(child.liveState.pendingDeletion, "the signed-in page is the only one left")
  }

  func testASignInPeekSentBackClosesAndItsLockedPageReloads() async throws {
    let source = await openTab("https://app.test/login")
    source.locked = true
    source.lockedURL = source.url
    mock(source).simulateWindowOpen(url: URL(string: "https://accounts.google.com/o/oauth2/auth?client_id=1")!, disposition: .newForegroundTab)
    await settle()
    let peek = try XCTUnwrap(host.popups.last?.0 as? MockBrowserHandle)
    XCTAssertTrue(runtime.isPeek(peek))
    let reloads = mock(source).reloadCount
    peek.simulateNavigation(to: URL(string: "https://app.test/auth/callback?code=1")!)
    await settle(0.2)
    XCTAssertTrue(host.closedPopups.contains { $0 === peek })
    XCTAssertEqual(mock(source).reloadCount, reloads + 1)
    XCTAssertEqual(effects.toasts.last?.title, "Signed in")
  }

  func testSignInPopupSentBackCloses() async throws {
    let source = await openTab("https://app.test/login")
    mock(source).simulateWindowOpen(url: URL(string: "https://accounts.google.com/o/oauth2/auth?client_id=1")!, disposition: .newPopup)
    await settle()
    let popup = try XCTUnwrap(host.popups.last?.0 as? MockBrowserHandle)
    let reloads = mock(source).reloadCount
    popup.simulateNavigation(to: URL(string: "https://app.test/auth/callback?code=1")!)
    await settle(0.2)
    XCTAssertTrue(host.closedPopups.contains { $0 === popup })
    XCTAssertEqual(mock(source).reloadCount, reloads + 1)
    XCTAssertEqual(effects.toasts.last?.title, "Signed in")
  }
}
