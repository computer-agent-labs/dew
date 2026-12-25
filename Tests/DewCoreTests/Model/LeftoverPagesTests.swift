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
    func present(externalProtocol: any ExternalProtocolRequest, for tab: BrowserTab?, asking browser: (any BrowserHandle)?) { appQuestions.append(externalProtocol) }
  }

  private var engine: MockBrowserEngine!
  private var library: BrowserLibrary!
  private var ws: Workspace!
  private var actions: BrowserActions!
  private var runtime: TabRuntime!
  private var host: Host!
  private var effects: RecordingEffects!
  private var opened: [URL] = []
  /// The sign-in grace's clock: `settle` moves it, so no test waits in real time.
  private let time = VirtualTime()

  override func setUp() async throws {
    engine = MockBrowserEngine(loadDuration: .zero)
    library = BrowserLibrary()
    ws = Workspace(title: "W")
    library.addToWorkspaces(ws)
    library.currentWorkspace = ws
    effects = RecordingEffects()
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("leftover-"))!), effects: effects)
    runtime = TabRuntime(engine: engine, library: library, actions: actions, preferences: actions.preferences, history: nil)
    host = Host()
    runtime.host = host
    // Its default reads the keys held right now on this Mac: a ⌘ pressed anywhere during a run changes where links open.
    runtime.linkClickModifiers = { [] }
    runtime.signInGrace = 0.05
    let time = self.time
    // A grace still waiting when the test ends is woken by `finish()` in tearDown: what it closes then is this test's own.
    runtime.signInSleep = { await time.sleep($0) }
    opened = []
    runtime.openInOtherApp = { [weak self] url in self?.opened.append(url); return true }
    runtime.hasAppToOpen = { _ in true }
  }

  override func tearDown() async throws {
    time.finish()
    try await super.tearDown()
  }

  private func openTab(_ url: String) async -> BrowserTab {
    let tab = actions.createTab(in: ws, url: URL(string: url)!, switchToTab: true)!
    runtime.ensureBrowser(for: tab)
    await settle()
    return tab
  }

  private func mock(_ tab: BrowserTab) -> MockBrowserHandle { runtime.browser(for: tab) as! MockBrowserHandle }

  /// Lets the runtime's work run and moves the sign-in grace's clock on by `seconds`: what's due by then has run.
  private func settle(_ seconds: Double = 0.02) async {
    await time.advance(by: .seconds(seconds))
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

  func testASignInLinksTrailEndsOnTheOpenersOwnSiteAndOnAnother() throws {
    // A bank: its site's "Log in" is its app's sign-in, on another domain; a one-page app, signed in at once.
    var fin = try XCTUnwrap(LeftoverPages.SignInTrail(openerURL: URL(string: "https://fin.test/"), fromSignInPageOnly: true))
    fin.navigated(to: URL(string: "https://app.finapp.test/login")!, sentByPage: false)
    XCTAssertTrue(fin.signingIn)
    fin.addressChanged(to: URL(string: "https://app.finapp.test/login/verify")!)
    XCTAssertFalse(fin.ended, "a second step is still signing in")
    fin.addressChanged(to: URL(string: "https://app.finapp.test/login/verify#code")!)
    XCTAssertFalse(fin.ended, "the same page")
    fin.addressChanged(to: URL(string: "https://app.finapp.test/dashboard")!)
    XCTAssertTrue(fin.landedElsewhere, "signed in, on the app's own site")
    XCTAssertFalse(fin.returned)

    var subpage = try XCTUnwrap(LeftoverPages.SignInTrail(openerURL: URL(string: "https://news.test/story"), fromSignInPageOnly: true))
    subpage.navigated(to: URL(string: "https://news.test/login")!, sentByPage: false)
    subpage.navigated(to: URL(string: "https://news.test/account")!, sentByPage: true)
    XCTAssertFalse(subpage.ended, "a subpage signed in on its own site is the person's page")

    var ownSite = try XCTUnwrap(LeftoverPages.SignInTrail(openerURL: URL(string: "https://news.test/story"), fromSignInPageOnly: true,
                                                          followsOwnSite: true))
    ownSite.navigated(to: URL(string: "https://news.test/login")!, sentByPage: false)
    ownSite.navigated(to: URL(string: "https://news.test/forgot-password")!, sentByPage: false)
    XCTAssertFalse(ownSite.ended, "a forgotten password is on the way")
    ownSite.navigated(to: URL(string: "https://news.test/login")!, sentByPage: false)
    ownSite.navigated(to: URL(string: "https://news.test/account")!, sentByPage: true)
    XCTAssertTrue(ownSite.returned, "the site's own sign-in, sent on by the site")

    var form = try XCTUnwrap(LeftoverPages.SignInTrail(openerURL: URL(string: "https://github.test/"), fromSignInPageOnly: true, followsOwnSite: true))
    form.navigated(to: URL(string: "https://github.test/login")!, sentByPage: false)
    form.navigated(to: URL(string: "https://github.test/session")!, sentByPage: false, formSubmitted: true)
    XCTAssertFalse(form.ended, "a sent form may answer a wrong password")
    form.navigated(to: URL(string: "https://github.test/")!, sentByPage: true)
    XCTAssertTrue(form.returned, "the form's redirect: signed in")

    var viaGoogle = try XCTUnwrap(LeftoverPages.SignInTrail(openerURL: URL(string: "https://site.test/"), fromSignInPageOnly: true))
    viaGoogle.navigated(to: URL(string: "https://site.test/login")!, sentByPage: false)
    viaGoogle.navigated(to: URL(string: "https://accounts.google.com/o/oauth2/auth")!, sentByPage: false)
    viaGoogle.navigated(to: URL(string: "https://site.test/signup")!, sentByPage: true)
    XCTAssertFalse(viaGoogle.ended, "back from Google to the site's own sign-up step: not done")
    viaGoogle.navigated(to: URL(string: "https://site.test/home")!, sentByPage: true)
    XCTAssertTrue(viaGoogle.returned)

    var clickedAway = try XCTUnwrap(LeftoverPages.SignInTrail(openerURL: URL(string: "https://news.test/"), fromSignInPageOnly: true))
    clickedAway.navigated(to: URL(string: "https://news.test/login")!, sentByPage: false)
    clickedAway.navigated(to: URL(string: "https://news.test/pricing")!, sentByPage: false)
    XCTAssertFalse(clickedAway.ended, "the person clicked away")

    var sitePopup = try XCTUnwrap(LeftoverPages.SignInTrail(openerURL: URL(string: "https://app.test/")))
    sitePopup.navigated(to: URL(string: "https://app.test/login")!, sentByPage: false)
    sitePopup.navigated(to: URL(string: "https://app.test/home")!, sentByPage: true)
    XCTAssertFalse(sitePopup.ended, "a site's own pop-up: only a sign-in on another site is followed, as before")
    sitePopup.addressChanged(to: URL(string: "https://app.test/next")!)
    XCTAssertFalse(sitePopup.ended, "nor its address changes")

    var byEmail = try XCTUnwrap(LeftoverPages.SignInTrail(openerURL: URL(string: "https://fin.test/"), fromSignInPageOnly: true,
                                                          followsOwnSite: true))
    byEmail.navigated(to: URL(string: "https://app.finapp.test/login")!, sentByPage: false)
    for step in ["check-your-email", "verify-email", "email-sent", "two-step-verification", "enter-code"] {
      byEmail.addressChanged(to: URL(string: "https://app.finapp.test/\(step)")!)
      XCTAssertFalse(byEmail.ended, "\(step): still signing in")
    }
    byEmail.addressChanged(to: URL(string: "https://app.finapp.test/?code=1&state=2")!)
    XCTAssertFalse(byEmail.ended, "an answer the app hasn't taken yet")
    byEmail.addressChanged(to: URL(string: "https://app.finapp.test/home")!)
    XCTAssertTrue(byEmail.landedElsewhere)

    var token = try XCTUnwrap(LeftoverPages.SignInTrail(openerURL: URL(string: "https://fin.test/"), fromSignInPageOnly: true,
                                                        followsOwnSite: true))
    token.navigated(to: URL(string: "https://app.finapp.test/login")!, sentByPage: false)
    token.navigated(to: URL(string: "https://app.finapp.test/#access_token=1")!, sentByPage: true)
    XCTAssertFalse(token.ended, "an answer the app hasn't taken yet")
    token.addressChanged(to: URL(string: "https://app.finapp.test/")!)
    XCTAssertTrue(token.landedElsewhere, "taken: the app cleared it from the address")

    var payment = try XCTUnwrap(LeftoverPages.SignInTrail(openerURL: URL(string: "https://shop.test/cart"), fromSignInPageOnly: true))
    payment.navigated(to: URL(string: "https://secure.pay.test/checkout")!, sentByPage: false)
    payment.navigated(to: URL(string: "https://shop.test/order/42/thanks")!, sentByPage: true)
    XCTAssertFalse(payment.ended, "a subpage at a payment's `secure.` host isn't a sign-in")
  }

  func testProviderSignInLinks() {
    for url in ["https://chat.test/auth/google", "https://chat.test/sso/start", "https://chat.test/oauth2/authorize",
                "https://chat.test/api/auth/signin/google", "https://chat.test/auth/login/github",
                "https://github.test/login/oauth/authorize?client_id=1&redirect_uri=x"] {
      XCTAssertTrue(LeftoverPages.startsProviderSignIn(URL(string: url)!), url)
    }
    for url in ["https://chat.test/auth/login", "https://chat.test/api/auth/signin", "https://chat.test/sso/login", "https://chat.test/login"] {
      XCTAssertFalse(LeftoverPages.startsProviderSignIn(URL(string: url)!), "\(url): the site's own form, in the page")
    }
  }

  func testAuthorizationPages() {
    for url in ["https://accounts.google.com/AddSession", "https://acme.okta.com/", "https://github.com/login/oauth/authorize?client_id=1&redirect_uri=x",
                "https://idp.test/saml?SAMLRequest=1",
                // WorkOS: its authorize request, and AuthKit's hosted page with nothing in the address.
                "https://api.workos.com/user_management/authorize?client_id=c&redirect_uri=x&response_type=code", "https://acme.authkit.app/",
                "https://clever-cat-12.accounts.dev/sign-in", "https://acme.kinde.com/",
                // A provider on a company's own domain, by the standards alone.
                "https://login.acme.test/oauth2/default/v1/authorize", "https://sso.acme.test/realms/main/protocol/openid-connect/auth",
                "https://login.acme.test/adfs/ls/?wa=wsignin1.0&wtrealm=x", "https://idp.acme.test/as/authorization.oauth2",
                "https://acme.test/__/auth/handler?apiKey=1", "https://abc.supabase.test/auth/v1/authorize?provider=google",
                "https://login.acme.test/authorize?client_id=1&request_uri=urn:par:1", "https://login.acme.test/oauth2/auth?client_id=1&scope=openid%20email",
                "https://login.acme.test/oauth2/authorize?client_id=1", "https://login.acme.test/as/1/authorize?redirect_uri=x&response_type=code",
                "https://api.x.test/oauth/authenticate?oauth_token=1", "https://hydra.acme.test/login?login_challenge=1",
                "https://steamcommunity.com/openid/login?openid.mode=checkid_setup&openid.return_to=x", "https://oauth.telegram.org/auth?bot_id=1"] {
      XCTAssertTrue(LeftoverPages.isAuthorizationPage(URL(string: url)!), url)
    }
    for url in ["https://developers.google.test/identity/protocols/oauth2", "https://docs.test/Headers/Authorization", "https://app.test/login",
                "https://docs.acme.test/reference/authorize", "https://shop.test/checkout?client_id=1", "https://app.test/settings/connect",
                "https://stytch.com/docs/guides", "https://github.com/login/device", "https://acme.okta.com/oauth/device",
                // The services' own sites.
                "https://docs.kinde.com/get-started", "https://developer.okta.com/docs", "https://www.workos.com/pricing"] {
      XCTAssertFalse(LeftoverPages.isAuthorizationPage(URL(string: url)!), url)
    }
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
    XCTAssertTrue(effects.toasts.isEmpty, "the page's own script: no toast")

    _ = mock(tab).simulateExternalProtocol(URL(string: "zoommtg://zoom.us/join?confno=1")!, userGesture: true, fromMainFrame: false)
    XCTAssertTrue(effects.toasts.isEmpty, "a frame's click: no toast")

    let clicked = mock(tab).simulateExternalProtocol(URL(string: "zoommtg://zoom.us/join?confno=1")!, userGesture: true)
    XCTAssertEqual(clicked.response?.open, false, "a click: the engine is told no too")
    XCTAssertTrue(host.appQuestions.isEmpty, "still no \"Open another app?\"")
    let toast = try XCTUnwrap(effects.toasts.last, "the person's click: a toast says no app opens it")
    XCTAssertEqual(toast.title, "No app on your Mac opens this link")
    XCTAssertNil(toast.actionTitle)
    XCTAssertFalse(toast.showsUndo)
    XCTAssertFalse(toast.sticky, "it goes away by itself")
    XCTAssertEqual(toast.showsDismissButton, true, "with its ✕")
    _ = mock(tab).simulateExternalProtocol(URL(string: "zoommtg://zoom.us/join?confno=1")!, userGesture: true)
    XCTAssertEqual(effects.toasts.count, 2)
    XCTAssertNotNil(toast.id, "a repeat takes the first one's place")
    XCTAssertEqual(effects.toasts.last?.id, toast.id, "a repeat takes the first one's place")
    XCTAssertTrue(opened.isEmpty)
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

  private func pinnedTab(_ url: String) async -> BrowserTab {
    let tab = await openTab(url)
    tab.pinned = true
    tab.pinnedURL = tab.url
    return tab
  }

  func testAnIdentityProvidersSignInShowsInTheSignInPopupAndClosesSignedIn() async throws {
    let source = await pinnedTab("https://app.test/login")
    mock(source).simulateWindowOpen(url: URL(string: "https://accounts.google.com/o/oauth2/auth?client_id=1")!, disposition: .newForegroundTab)
    await settle()
    let peek = try XCTUnwrap(host.popups.last?.0 as? MockBrowserHandle)
    XCTAssertFalse(runtime.isPeek(peek), "Google's account picker: the sign-in pop-up, not Peek")
    XCTAssertEqual(ws.tabs.count, 1, "no page added")
    let reloads = mock(source).reloadCount
    peek.simulateNavigation(to: URL(string: "https://app.test/auth/callback?code=1")!)
    await settle(0.2)
    XCTAssertTrue(host.closedPopups.contains { $0 === peek })
    XCTAssertNil(source.liveState.popupBrowserID)
    XCTAssertEqual(mock(source).reloadCount, reloads + 1, "the page it started from, reloaded signed in")
    XCTAssertEqual(effects.toasts.last?.title, "Signed in")
  }

  /// The same, the opener's site set to load as Edge: the identity provider's redirect back is held for Edge's user
  /// agent and loaded again by Dew, and it's still the provider sending the pop-up back (not the person), so the
  /// sign-in ends the same.
  func testASignInPopupSentBackToAPresetOpenerClosesSignedIn() async throws {
    let preset = PagePreference(host: "app.test")
    preset.userAgent = "Edge"
    library.addPagePreference(preset)
    let source = await pinnedTab("https://app.test/login")
    mock(source).simulateWindowOpen(url: URL(string: "https://accounts.google.com/o/oauth2/auth?client_id=1")!, disposition: .newForegroundTab)
    await settle()
    let popup = try XCTUnwrap(host.popups.last?.0 as? MockBrowserHandle)
    let reloads = mock(source).reloadCount
    popup.simulateNavigation(to: URL(string: "https://app.test/auth/callback?code=1")!)
    XCTAssertEqual(popup.userAgentOverride, SiteUserAgent.value(for: "Edge"), "the callback loads with the opener's site's user agent")
    await settle(0.2)
    XCTAssertTrue(host.closedPopups.contains { $0 === popup }, "the sign-in ended: the pop-up closed")
    XCTAssertEqual(mock(source).reloadCount, reloads + 1, "the page it started from, reloaded signed in")
  }

  func testAPinnedPagesSignInLinkOnItsOwnSiteOpensInThePage() async throws {
    // Slack's favorite: its "Sign in" (target=_blank) is slack.com's own sign-in, which sends the page back to the app.
    let source = await pinnedTab("https://app.test/")
    mock(source).simulateWindowOpen(url: URL(string: "https://app.test/login")!, disposition: .newForegroundTab)
    await settle()
    XCTAssertTrue(host.popups.isEmpty, "no Peek, no pop-up")
    XCTAssertEqual(ws.tabs.count, 1, "no page added")
    XCTAssertEqual(mock(source).loadedURLs.last, URL(string: "https://app.test/login")!, "signed in in the page itself")
  }

  func testASignInPeekKeptAsAPageWhileItsSignInEndsStays() async throws {
    let source = await pinnedTab("https://fin.test/")
    mock(source).simulateWindowOpen(url: URL(string: "https://app.finapp.test/login")!, disposition: .newForegroundTab)
    await settle()
    let peek = try XCTUnwrap(host.popups.last?.0 as? MockBrowserHandle)
    peek.simulateNavigation(to: URL(string: "https://fin.test/welcome")!)
    let kept = try XCTUnwrap(runtime.keepPeek(peek), "kept by the person during the grace")
    await settle(0.2)
    XCTAssertFalse(kept.liveState.pendingDeletion, "their page now: not closed as signed in")
  }

  func testASignInPeekSignedInOnAnotherSiteClosesAndItsPageGoesThere() async throws {
    // A bank: fin.test's "Log in" (target=blank) is app.finapp.test's, a one-page app.
    let source = await pinnedTab("https://fin.test/")
    mock(source).simulateWindowOpen(url: URL(string: "https://app.finapp.test/login")!, disposition: .newForegroundTab)
    await settle()
    let popup = try XCTUnwrap(host.popups.last?.0 as? MockBrowserHandle)
    XCTAssertTrue(runtime.isPeek(popup))
    let before = mock(source)
    popup.simulateAddressChange(to: URL(string: "https://app.finapp.test/dashboard")!)
    await settle(0.2)
    XCTAssertTrue(host.closedPopups.contains { $0 === popup }, "the Peek is gone")
    XCTAssertNil(runtime.popupHandle(for: source))
    XCTAssertEqual(ws.tabs.count, 1, "no page added")
    XCTAssertTrue(runtime.browser(for: source) === popup,
                  "the page it was opened from is the Peek's page, signed in (with what the site kept only in that page)")
    XCTAssertFalse(popup.isClosed)
    XCTAssertTrue(before.isClosed, "its own browser is gone")
    XCTAssertEqual(source.url, URL(string: "https://app.finapp.test/dashboard")!)
    XCTAssertFalse(runtime.isPeek(popup))
    XCTAssertEqual(effects.toasts.last?.title, "Signed in")
  }

  /// A sign-in Peek whose browser's id changed after it was registered (made after its card showed): its page,
  /// given to the page it was opened from, still stays when the sign-in page's late `window.close()` comes.
  func testASignInPeekWhoseBrowserIDChangedKeepsItsSignedInPageOnALateClose() async throws {
    let source = await pinnedTab("https://fin.test/")
    mock(source).simulateWindowOpen(url: URL(string: "https://app.finapp.test/login")!, disposition: .newForegroundTab)
    await settle()
    let popup = try XCTUnwrap(host.popups.last?.0 as? MockBrowserHandle)
    XCTAssertTrue(runtime.isPeek(popup))
    popup.simulateIdentifierDetached()
    popup.simulateAddressChange(to: URL(string: "https://app.finapp.test/dashboard")!)
    await settle(0.2)
    XCTAssertTrue(runtime.browser(for: source) === popup, "the page it was opened from is the Peek's page, signed in")
    popup.simulateWindowClose()
    await settle(0.2)
    XCTAssertTrue(ws.tabs.contains { $0 === source }, "the signed-in page stays")
    let reloaded = try XCTUnwrap(runtime.browser(for: source), "loaded again, signed in")
    XCTAssertFalse(reloaded === popup)
    XCTAssertEqual(source.url, URL(string: "https://app.finapp.test/dashboard")!)
  }

  func testASignInPeekSentBackToItsSitesAppGoesThere() async throws {
    let source = await pinnedTab("https://www.product.test/pricing")
    mock(source).simulateWindowOpen(url: URL(string: "https://login.idp.test/login")!, disposition: .newForegroundTab)
    await settle()
    let peek = try XCTUnwrap(host.popups.last?.0 as? MockBrowserHandle)
    XCTAssertTrue(runtime.isPeek(peek))
    peek.simulateNavigation(to: URL(string: "https://app.product.test/dashboard")!)
    await settle(0.2)
    XCTAssertTrue(host.closedPopups.contains { $0 === peek })
    XCTAssertTrue(runtime.browser(for: source) === peek, "the app the sign-in sent it to")
    XCTAssertEqual(source.url, URL(string: "https://app.product.test/dashboard")!)
  }

  func testASignInPeekThatFailsToLoadStays() async throws {
    let source = await pinnedTab("https://fin.test/")
    mock(source).simulateWindowOpen(url: URL(string: "https://app.finapp.test/login")!, disposition: .newForegroundTab)
    await settle()
    let peek = try XCTUnwrap(host.popups.last?.0 as? MockBrowserHandle)
    peek.simulateNavigation(to: URL(string: "https://error.test/-105")!)
    await settle(0.2)
    XCTAssertFalse(host.closedPopups.contains { $0 === peek }, "its error stays, to retry")
    XCTAssertNotEqual(effects.toasts.last?.title, "Signed in")
  }

  func testASignInPeekClosedMidSignInReloadsItsPageAndUndoKeepsFollowingIt() async throws {
    let source = await pinnedTab("https://fin.test/")
    mock(source).simulateWindowOpen(url: URL(string: "https://app.finapp.test/login")!, disposition: .newForegroundTab)
    await settle()
    let changedMind = try XCTUnwrap(host.popups.last?.0 as? MockBrowserHandle)
    let reloads = mock(source).reloadCount
    runtime.closePeek(changedMind)
    XCTAssertEqual(mock(source).reloadCount, reloads, "closed at the sign-in page: the page is left as it was")
    mock(source).simulateWindowOpen(url: URL(string: "https://app.finapp.test/login")!, disposition: .newForegroundTab)
    await settle()
    let peek = try XCTUnwrap(host.popups.last?.0 as? MockBrowserHandle)
    peek.simulateNavigation(to: URL(string: "https://app.finapp.test/two-step-verification")!)
    runtime.closePeek(peek)
    XCTAssertEqual(mock(source).reloadCount, reloads + 1, "signed in elsewhere meanwhile (a magic link): the page shows it")
    effects.performUndo()
    await settle()
    let back = try XCTUnwrap(host.popups.last?.0 as? MockBrowserHandle)
    XCTAssertFalse(back === peek)
    back.simulateAddressChange(to: URL(string: "https://app.finapp.test/dashboard")!)
    await settle(0.2)
    XCTAssertTrue(host.closedPopups.contains { $0 === back }, "brought back at its code step, still followed: signed in, it closes")
    XCTAssertTrue(runtime.browser(for: source) === back)
  }

  func testAnIdentityProviderLinkSignedInOnAnotherSiteClosesAndItsPageGoesThere() async throws {
    let source = await pinnedTab("https://fin.test/")
    mock(source).simulateWindowOpen(url: URL(string: "https://arc.auth.us-east-1.amazoncognito.com/login?client_id=1&redirect_uri=x")!,
                                    disposition: .newForegroundTab)
    await settle()
    let popup = try XCTUnwrap(host.popups.last?.0 as? MockBrowserHandle)
    XCTAssertFalse(runtime.isPeek(popup), "the sign-in pop-up")
    popup.simulateNavigation(to: URL(string: "https://app.finapp.test/?code=1&state=2")!)
    await settle(0.2)
    XCTAssertFalse(host.closedPopups.contains { $0 === popup }, "the app hasn't taken the answer yet")
    popup.simulateAddressChange(to: URL(string: "https://app.finapp.test/dashboard")!)
    await settle(0.2)
    XCTAssertTrue(host.closedPopups.contains { $0 === popup })
    XCTAssertTrue(runtime.browser(for: source) === popup, "the sign-in pop-up's page is the page's")
    XCTAssertEqual(source.url, URL(string: "https://app.finapp.test/dashboard")!)
  }

  func testAnIdentityProviderOnThePinnedPagesOwnSiteOpensInThePage() async throws {
    // Gmail's "Add another account": Google's own sign-in, on Gmail's site.
    let source = await pinnedTab("https://mail.google.com/mail/u/0/")
    mock(source).simulateWindowOpen(url: URL(string: "https://accounts.google.com/AddSession")!, disposition: .newForegroundTab)
    await settle()
    XCTAssertTrue(host.popups.isEmpty)
    XCTAssertEqual(mock(source).loadedURLs.last, URL(string: "https://accounts.google.com/AddSession")!)

    // The site's link that starts Google's sign-in: the sign-in pop-up, which Google sends back through its opener.
    let chat = await pinnedTab("https://chat.test/")
    mock(chat).simulateWindowOpen(url: URL(string: "https://chat.test/auth/google")!, disposition: .newForegroundTab)
    await settle()
    let popup = try XCTUnwrap(host.popups.last?.0 as? MockBrowserHandle)
    XCTAssertFalse(runtime.isPeek(popup))
  }

  func testASitesOwnPopupSignedInOnAnotherSiteStaysAPopup() async throws {
    let source = await openTab("https://fin.test/")
    mock(source).simulateWindowOpen(url: URL(string: "https://app.finapp.test/login")!, disposition: .newPopup)
    await settle()
    let popup = try XCTUnwrap(host.popups.last?.0 as? MockBrowserHandle)
    popup.simulateNavigation(to: URL(string: "https://app.finapp.test/dashboard")!)
    await settle(0.2)
    XCTAssertFalse(host.closedPopups.contains { $0 === popup }, "the site's pop-up is the site's: as before")
    XCTAssertEqual(ws.tabs.count, 1)
  }

  func testABlankPeekThatGoesSigningInClosesSignedIn() async throws {
    let source = await pinnedTab("https://chat.test/")
    mock(source).simulateWindowOpen(url: nil, disposition: .newForegroundTab)
    await settle()
    let peek = try XCTUnwrap(host.popups.last?.0 as? MockBrowserHandle)
    peek.simulateNavigation(to: URL(string: "https://accounts.google.com/o/oauth2/auth?client_id=1")!)
    XCTAssertFalse(runtime.isPeek(peek), "a blank page given Google's address: the sign-in pop-up")
    let reloads = mock(source).reloadCount
    peek.simulateNavigation(to: URL(string: "https://chat.test/auth/callback?code=1")!)
    await settle(0.2)
    XCTAssertTrue(host.closedPopups.contains { $0 === peek }, "signed in: closed")
    XCTAssertNil(runtime.popupHandle(for: source))
    XCTAssertEqual(mock(source).reloadCount, reloads + 1, "a pop-up answered its page, which is reloaded")
  }

  func testASignInPeekSentBackToItsPagesSiteIsItsPage() async throws {
    let source = await pinnedTab("https://chat.test/")
    mock(source).simulateWindowOpen(url: URL(string: "https://login.idp.test/login")!, disposition: .newForegroundTab)
    await settle()
    let peek = try XCTUnwrap(host.popups.last?.0 as? MockBrowserHandle)
    XCTAssertTrue(runtime.isPeek(peek))
    let before = mock(source)
    peek.simulateNavigation(to: URL(string: "https://chat.test/auth/callback?code=1")!)
    await settle(0.2)
    XCTAssertTrue(host.closedPopups.contains { $0 === peek }, "signed in: closed")
    XCTAssertTrue(runtime.browser(for: source) === peek, "its page is the Peek's page, signed in (its answer taken, never spent twice)")
    XCTAssertTrue(before.isClosed)
    XCTAssertEqual(effects.toasts.last?.title, "Signed in")
  }

  func testAPeekSentOnToAnIdentityProviderBecomesTheSignInPopup() async throws {
    // A site's own log-in address sends the page on to its Okta (WorkOS's and Auth0's "initiate login" address).
    let source = await pinnedTab("https://fin.test/")
    mock(source).simulateWindowOpen(url: URL(string: "https://slow.test/login")!, disposition: .newForegroundTab)
    await settle()
    let peek = try XCTUnwrap(host.popups.last?.0 as? MockBrowserHandle)
    XCTAssertTrue(runtime.isPeek(peek))
    peek.simulateNavigation(to: URL(string: "https://acme.okta.com/oauth2/v1/authorize?client_id=1&redirect_uri=x")!)
    XCTAssertFalse(runtime.isPeek(peek), "sent on to Okta before it showed a page: the sign-in pop-up")
    XCTAssertTrue(host.popups.last?.0 === peek, "shown as the pop-up")
    XCTAssertTrue(runtime.popupHandle(for: source) === peek)
    await settle()
    let reloads = mock(source).reloadCount
    peek.simulateNavigation(to: URL(string: "https://fin.test/auth/callback?code=1")!)
    await settle(0.2)
    XCTAssertTrue(host.closedPopups.contains { $0 === peek }, "signed in, it closes")
    XCTAssertEqual(mock(source).reloadCount, reloads + 1, "its page reloaded, signed in")

    // A Peek that showed a page stays one.
    mock(source).simulateWindowOpen(url: URL(string: "https://docs.test/start")!, disposition: .newForegroundTab)
    await settle()
    let shown = try XCTUnwrap(host.popups.last?.0 as? MockBrowserHandle)
    shown.simulateNavigation(to: URL(string: "https://accounts.google.com/o/oauth2/auth?client_id=1&redirect_uri=x")!)
    XCTAssertTrue(runtime.isPeek(shown))
  }

  func testAPeekOfAPageSentToSignInFirstStaysThePersonsPeek() async throws {
    // A link to a page (a Google Doc, signed out of Google): sent to Google first, then to the page. Never followed as
    // a sign-in that ends in the pinned page.
    let source = await pinnedTab("https://fin.test/")
    let before = mock(source)
    mock(source).simulateWindowOpen(url: URL(string: "https://slow.test/document/1")!, disposition: .newForegroundTab)
    await settle()
    let peek = try XCTUnwrap(host.popups.last?.0 as? MockBrowserHandle)
    peek.simulateNavigation(to: URL(string: "https://accounts.google.com/o/oauth2/auth?client_id=1&redirect_uri=x")!)
    XCTAssertTrue(runtime.isPeek(peek), "a page the person opened, not a sign-in link: still their Peek")
    peek.simulateNavigation(to: URL(string: "https://slow.test/document/1")!)
    await settle(0.2)
    XCTAssertFalse(host.closedPopups.contains { $0 === peek })
    XCTAssertTrue(runtime.browser(for: source) === before, "the locked page is as it was")
    XCTAssertFalse(before.isClosed)
  }

  func testALinkASignInPeekOpensInItselfIsNoSignInThatEnded() async throws {
    let source = await pinnedTab("https://fin.test/")
    let before = mock(source)
    mock(source).simulateWindowOpen(url: URL(string: "https://bank.test/login")!, disposition: .newForegroundTab)
    await settle()
    let peek = try XCTUnwrap(host.popups.last?.0 as? MockBrowserHandle)
    XCTAssertTrue(runtime.isPeek(peek))
    // The log-in page's "Privacy" link (target=_blank): loaded in the Peek, by the person.
    peek.simulateWindowOpen(url: URL(string: "https://bank.test/privacy")!, disposition: .newForegroundTab)
    await settle(0.2)
    XCTAssertEqual(peek.loadedURLs.last, URL(string: "https://bank.test/privacy")!)
    XCTAssertFalse(host.closedPopups.contains { $0 === peek }, "not signed in: the Peek stays")
    XCTAssertTrue(runtime.browser(for: source) === before, "the locked page is as it was")
  }

  func testAPageThatSignedInClosingItselfLateStays() async throws {
    let source = await pinnedTab("https://chat.test/")
    mock(source).simulateWindowOpen(url: URL(string: "https://login.idp.test/login")!, disposition: .newForegroundTab)
    await settle()
    let peek = try XCTUnwrap(host.popups.last?.0 as? MockBrowserHandle)
    peek.simulateNavigation(to: URL(string: "https://chat.test/home")!)
    await settle(0.2)
    XCTAssertTrue(runtime.browser(for: source) === peek, "signed in: the Peek's page is the page's")
    // The sign-in page's own `window.close()`, after the grace.
    peek.simulateWindowClose()
    await settle()
    XCTAssertFalse(source.liveState.pendingDeletion, "never closed: it's signed in")
    XCTAssertNotNil(source.workspace)
    let again = try XCTUnwrap(runtime.browser(for: source) as? MockBrowserHandle, "loaded again")
    XCTAssertFalse(again === peek)
    XCTAssertEqual(again.loadedURLs.last, URL(string: "https://chat.test/home")!)

    // Closed at the sign-in's last step: its answer is never sent twice, the page's own address loads.
    let other = await pinnedTab("https://mail.test/inbox")
    mock(other).simulateWindowOpen(url: URL(string: "https://login.idp.test/login")!, disposition: .newForegroundTab)
    await settle()
    let callback = try XCTUnwrap(host.popups.last?.0 as? MockBrowserHandle)
    callback.simulateNavigation(to: URL(string: "https://mail.test/auth/callback?code=1&state=2")!)
    await settle(0.2)
    XCTAssertTrue(runtime.browser(for: other) === callback)
    callback.simulateWindowClose()
    await settle()
    XCTAssertEqual((runtime.browser(for: other) as? MockBrowserHandle)?.loadedURLs.last, URL(string: "https://mail.test/inbox")!)
  }

  func testALinkAPeekOpensInANewPageLoadsInThePeek() async throws {
    let source = await pinnedTab("https://chat.test/")
    mock(source).simulateWindowOpen(url: URL(string: "https://docs.test/file")!, disposition: .newForegroundTab)
    await settle()
    let peek = try XCTUnwrap(host.popups.last?.0 as? MockBrowserHandle)
    let tabs = ws.tabs.count
    peek.simulateWindowOpen(url: URL(string: "https://docs.test/next")!, disposition: .newForegroundTab)
    await settle()
    XCTAssertEqual(ws.tabs.count, tabs, "no page opened behind it")
    XCTAssertEqual(peek.loadedURLs.last, URL(string: "https://docs.test/next")!, "the Peek goes there")
    XCTAssertTrue(runtime.isPeek(peek))
    XCTAssertTrue(host.popups.last?.0 === peek, "the same Peek")

    // An identity provider's page keeps its pop-up's way (it answers its opener).
    peek.simulateWindowOpen(url: URL(string: "https://accounts.google.com/o/oauth2/auth?client_id=1")!, disposition: .newForegroundTab)
    await settle()
    XCTAssertNotEqual(peek.loadedURLs.last?.host(), "accounts.google.com")

    // A window a script opens by itself (an ad's), or a blank one, never takes the Peek's page.
    peek.simulateWindowOpen(url: URL(string: "https://ads.test/")!, disposition: .newForegroundTab, userGesture: false)
    peek.simulateWindowOpen(url: URL(string: "about:blank")!, disposition: .newForegroundTab)
    await settle()
    XCTAssertEqual(peek.loadedURLs.last, URL(string: "https://docs.test/next")!)
  }

  func testAPeekOfAPageThatSignsInLaterStays() async throws {
    let source = await pinnedTab("https://chat.test/")
    mock(source).simulateWindowOpen(url: URL(string: "https://docs.test/file")!, disposition: .newForegroundTab)
    await settle()
    let peek = try XCTUnwrap(host.popups.last?.0 as? MockBrowserHandle)
    peek.simulateNavigation(to: URL(string: "https://docs.test/login")!)
    peek.simulateNavigation(to: URL(string: "https://docs.test/file")!)
    await settle(0.2)
    XCTAssertFalse(host.closedPopups.contains { $0 === peek }, "a page the person opened, not a sign-in link")
    XCTAssertTrue(runtime.isPeek(peek))
  }

  func testASignInSubpageOnItsOwnSiteStays() async throws {
    let source = await openTab("https://news.test/story")
    let child = try await openSubpage("https://news.test/login", from: source)
    mock(child).simulateNavigation(to: URL(string: "https://news.test/account")!)
    await settle(0.2)
    XCTAssertFalse(child.liveState.pendingDeletion, "a page signed in is the person's: never closed")
  }

  func testASignInSubpageOnAnotherSiteStaysThePage() async throws {
    let source = await openTab("https://fin.test/")
    let child = try await openSubpage("https://app.finapp.test/login", from: source)
    mock(child).simulateAddressChange(to: URL(string: "https://app.finapp.test/dashboard")!)
    await settle(0.2)
    XCTAssertFalse(child.liveState.pendingDeletion, "the signed-in app is the page")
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
