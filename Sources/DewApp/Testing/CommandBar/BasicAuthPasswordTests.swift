#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A server's own sign-in (HTTP Basic, the fixture's /auth/basic) with Dew Keychain, on a Chromium page and on a WebKit
/// page (part of the `cmd` suite): the card asks to save the login once the server takes it (not an answer it turned
/// down), and on the next sign-in to that host (the fixture's other port: the store keeps no port) offers the host's saved
/// logins under its username field, filling the one a touch picks.
extension CommandTrackSuites {
  static func basicAuthTests(_ s: E2ESuite, web: Set<E2ERequirement>) {
    s.test("passwords: a server's sign-in (HTTP Basic) asks to save once the server takes it, and offers its saved logins next time",
           timeout: 90, requires: web) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try await useDewKeychain(ctx, app)
      let tabID = await d.e2eCreateTab(url: try ctx.fixture("/nav/a.html"), workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil,
                                       select: true)
      ctx.onCleanup { await d.e2eCloseTab(id: tabID) }
      try await ctx.waitUntil("the page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
      let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "page browser")
      try await saveThenFill(ctx, app, w, tab: try ctx.unwrap(UUID(uuidString: tabID), "tab id"), browser: browser, captures: "")
    }

    s.test("passwords: a server's sign-in (HTTP Basic) on a WebKit page asks to save once the server takes it, and offers its saved logins next time",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
      // The fixture's other port in WebKit too (`setUp` routes its first).
      let other = try ctx.unwrap(ctx.fixtures, "fixtures").url("/", alt: true)
      DRMRouteMatcher.e2eHosts.insert(try ctx.unwrap(other.host, "alt host") + ":" + String(try ctx.unwrap(other.port, "alt port")))
      try await useDewKeychain(ctx, app)
      let (tab, browser) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/drm/plain.html")
      try ctx.require(browser.pageEngine == .webkit, "a WebKit page")
      try await saveThenFill(ctx, app, w, tab: tab.id, browser: browser, captures: "webkit-")
      ctx.expectEqual(app.runtime.browser(for: tab)?.pageEngine, .webkit, "still a WebKit page")
    }
  }

  /// Dew Keychain the default password manager for the test (`commandTrackShell` puts the profile's back), and the
  /// in-memory store.
  @MainActor private static func useDewKeychain(_ ctx: E2EContext, _ app: AppState) async throws {
    let system = try ctx.unwrap(app.commandSystem, "command system")
    let passwords = try ctx.unwrap(system.passwords, "PasswordsSystem wired")
    try ctx.require(PasswordsSystem.usesTestStore, "E2E uses the in-memory password store (never the Keychain)")
    if let extensions = system.extensions, extensions.currentPasswordManager != ExtensionDefaults.builtIn {
      ctx.log("the profile's default password manager is an extension: Dew Keychain for this test")
      let was = extensions.currentPasswordManager
      extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
      ctx.onCleanup { extensions.model.setDefaultPasswordManager(was) }
    }
    try await ctx.waitUntil("Dew is the default password manager", timeout: 3) { passwords.controller.isActive }
  }

  /// In `browser` (the page `tab`): a wrong password the server turns down offers nothing; the one it takes asks "Save
  /// password?" for the server's host; saved, the fixture's other port's card offers it in the list under its username
  /// field: Esc closes the list and leaves the card, the next Esc cancels it; with no Touch ID the row shows ⏎; with three,
  /// the list reaches past the card and a click on its last row picks it; with two saved logins, a touch on the picked one
  /// fills the card, which waits for Log In, and nothing more is asked.
  @MainActor private static func saveThenFill(_ ctx: E2EContext, _ app: AppState, _ w: NSWindow, tab: UUID, browser: any BrowserHandle,
                                              captures prefix: String) async throws {
    let system = try ctx.unwrap(app.commandSystem, "command system")
    let passwords = try ctx.unwrap(system.passwords, "PasswordsSystem wired")
    let fixtures = try ctx.unwrap(ctx.fixtures, "fixture server")
    let query = ["user": "basic-user", "pass": "basic-pass"]
    let url = fixtures.url("/auth/basic", query)
    let host = try ctx.unwrap(url.host(), "fixture host")
    ctx.onCleanup { try? passwords.controller.store.delete(host: host, username: "basic-user"); passwords.controller.storeDidChange() }

    @MainActor func card() -> HTTPAuthModal? {
      func find(_ view: NSView?) -> HTTPAuthModal? {
        guard let view else { return nil }
        if let modal = view as? HTTPAuthModal { return modal }
        for sub in view.subviews { if let modal = find(sub) { return modal } }
        return nil
      }
      return ([w] + (w.childWindows ?? [])).lazy.compactMap { find($0.contentView?.superview ?? $0.contentView) }.first
    }
    @MainActor func asked() -> KeychainHTTPAuthRequest? {
      if case .httpAuth(let request)? = app.cards.top { return request as? KeychainHTTPAuthRequest } else { return nil }
    }
    @MainActor func savePrompt() -> (host: String, username: String, password: String, editing: Bool)? {
      if case let .savePassword(host, username, password, editing)? = system.env.modals.modal { return (host, username, password, editing) }
      return nil
    }
    @MainActor func signedIn(on url: URL) -> Bool {
      browser.state.documentURL?.port == url.port && browser.state.documentURL?.path == url.path && browser.state.title == "Authorized"
    }

    try await ctx.step("a sign-in the server turns down isn't offered") {
      browser.load(url)
      try await ctx.waitUntil("the sign-in card shows, with Dew Keychain beside it", timeout: 15) { asked() != nil && card() != nil }
      let first = try ctx.unwrap(asked(), "the card's question")
      let modal = try ctx.unwrap(card(), "the card")
      ctx.expectEqual(first.pageID, tab, "its answer is noted for its page")
      // Typed over whatever the card filled (an earlier test's login for this host, if any).
      modal.username.value = "basic-user"
      modal.password.value = "not-it"
      modal.respond(true)
      try await ctx.waitUntil("the server asks again", timeout: 15) {
        (asked().map { $0 !== first } ?? false) && (card().map { $0 !== modal } ?? false)
      }
      ctx.expect(passwords.controller.pendingSaves[tab] == nil, "no save offered for a sign-in the server turned down")
    }

    try await ctx.step("the sign-in the server takes asks \"Save password?\"") {
      let modal = try ctx.unwrap(card(), "the card again")
      modal.username.value = "basic-user"
      modal.password.value = "basic-pass"
      modal.respond(true)
      try await ctx.waitUntil("signed in", timeout: 15) { signedIn(on: url) }
      try await ctx.waitUntil("Save password modal", timeout: 10) { savePrompt() != nil }
      let prompt = try ctx.unwrap(savePrompt(), "the save prompt")
      ctx.expectEqual(prompt.host, host, "saved for the server's host")
      ctx.expectEqual(prompt.username, "basic-user", "the username sent")
      ctx.expectEqual(prompt.password, "basic-pass", "the password the server took")
      ctx.expect(!prompt.editing, "a new login, not an update")
      try await UISuites().windowAtRest(ctx, "save password modal settled", in: w)
      ctx.capture(w, prefix + "basic-auth-save-offer")
      passwords.confirmSave(host: prompt.host, originalUsername: prompt.username, username: prompt.username, password: prompt.password)
      system.env.modals.dismiss()
      try await ctx.waitUntil("saved", timeout: 5) {
        (try? passwords.controller.store.password(host: host, username: "basic-user")) == "basic-pass"
      }
    }

    // Touch ID as the scripted stand-in (`ScriptedTouchIDAuthenticator`): the list's row waits for a touch the test makes.
    let touchID = ScriptedTouchIDAuthenticator()
    let original = passwords.authenticator
    passwords.authenticator = touchID
    SystemTouchIDLook.forget()
    ctx.onCleanup { passwords.authenticator = original }
    // Each opening its own address on the other port (`n`, which the fixture ignores): a fresh navigation each time.
    var opened = 0
    var other = fixtures.url("/auth/basic", query, alt: true)
    try ctx.require(other.port != url.port, "the fixture's second origin is another port")
    @MainActor func esc(_ modal: HTTPAuthModal) throws {
      let window = try ctx.unwrap(modal.window, "the card's window")
      let event = try ctx.unwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                                                  charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53), "Esc")
      NSApp.sendEvent(event)
    }
    /// The other port's card, its list open over it (`logins` rows), and Touch ID waiting on the highlighted row when
    /// there is Touch ID.
    @MainActor func openOther(logins: Int) async throws -> HTTPAuthModal {
      let started = touchID.started
      opened += 1
      other = fixtures.url("/auth/basic", query.merging(["n": String(opened)]) { a, _ in a }, alt: true)
      browser.load(other)
      do {
        try await ctx.waitUntil("the card, its saved logins listed under the username field", timeout: 15) {
          card()?.list?.isHidden == false && asked()?.logins.count == logins
        }
      } catch {
        ctx.log("card \(card() != nil), list hidden \(String(describing: card()?.list?.isHidden)), logins \(String(describing: asked()?.logins.count)), "
                + "fills \(String(describing: asked()?.fills)), page \(browser.state.documentURL?.path ?? "none") \(browser.state.title)")
        throw error
      }
      if touchID.available {
        try await ctx.waitUntil("Touch ID waits on the highlighted row", timeout: 10) {
          touchID.started > started && touchID.current?.isWaiting == true
        }
        try await ctx.waitUntil("stand-in glyph painted", timeout: 3) {
          touchID.current.flatMap { UISuites.firstDescendant(of: NSImageView.self, in: $0.view)?.image } != nil
        }
      }
      try await UISuites().windowAtRest(ctx, "HTTP auth card settled", in: w)
      let modal = try ctx.unwrap(card(), "the card")
      ctx.expect(modal.username.value.isEmpty && modal.password.value.isEmpty, "nothing filled before the person's yes")
      return modal
    }

    try await ctx.step("the next sign-in to that host (another port) lists its saved login; Esc closes the list, the next Esc the card") {
      let modal = try await openOther(logins: 1)
      ctx.capture(w, prefix + "basic-auth-list-one-login")
      let question = try ctx.unwrap(asked(), "the card's question")
      try esc(modal)
      try await ctx.waitUntil("the list closed", timeout: 5) { modal.list?.isHidden == true }
      ctx.expect(card() === modal && asked() === question, "Esc with the list open leaves the card up")
      try esc(modal)
      try await ctx.waitUntil("the card canceled", timeout: 10) { card() == nil }
    }

    try await ctx.step("with no Touch ID, the list's row shows ⏎ instead") {
      touchID.available = false
      defer { touchID.available = true }
      let modal = try await openOther(logins: 1)
      ctx.capture(w, prefix + "basic-auth-list-no-touchid")
      modal.respond(false)
      try await ctx.waitUntil("the card canceled", timeout: 10) { card() == nil }
    }

    try await ctx.step("three saved logins: the list reaches past the card, and a click on its last row there picks it") {
      for user in ["basic-other", "basic-third"] {
        try passwords.controller.store.save(host: host, username: user, password: user + "-pass", label: "")
        ctx.onCleanup { try? passwords.controller.store.delete(host: host, username: user); passwords.controller.storeDidChange() }
      }
      passwords.controller.storeDidChange()
      let modal = try await openOther(logins: 3)
      let question = try ctx.unwrap(asked(), "the card's question")
      let list = try ctx.unwrap(modal.list, "the list")
      let listFrame = list.convert(list.bounds, to: nil)
      let cardView = try ctx.unwrap(modal.subviews.first { $0 is PromptCard }, "the card")
      let cardFrame = cardView.convert(cardView.bounds, to: nil)
      ctx.log("list bottom \(listFrame.minY), card bottom \(cardFrame.minY) (window points)")
      ctx.capture(w, prefix + "basic-auth-list-three-logins")
      // The last row, by the rows' own views (lowest on screen), clicked as the person does: through the window.
      func rows(_ view: NSView) -> [NSView] {
        view.subviews.flatMap { String(describing: type(of: $0)).hasSuffix("RowView") ? [$0] : rows($0) }
      }
      let last = try ctx.unwrap(rows(list).map { $0.convert($0.bounds, to: nil) }.min { $0.midY < $1.midY }, "the list's last row")
      ctx.expect(last.midY < cardFrame.minY, "the last row is past the card's bottom edge (\(last.midY) vs \(cardFrame.minY))")
      ctx.expect(PageCards.cardContains(tabID: tab, windowPoint: NSPoint(x: last.midX, y: last.midY)) == true,
                 "a point on that row counts as the card's, not the dim's")
      let started = touchID.started
      await E2EInput.click(at: NSPoint(x: last.midX, y: last.midY), in: w)
      try await ctx.waitUntil("the clicked login picked, and its fill asked", timeout: 10) {
        question.picked == 2 && touchID.started > started && touchID.current?.isWaiting == true
      }
      // The list's last row, in Dew's order: whichever login that is, with its saved password.
      let login = question.logins[2]
      let saved = try ctx.unwrap(try? passwords.controller.store.password(host: login.host, username: login.username), "its password")
      // Wait for the stand-in glyph to finish painting before touching it.
      try await ctx.waitUntil("stand-in glyph painted", timeout: 3) {
        touchID.current.flatMap { UISuites.firstDescendant(of: NSImageView.self, in: $0.view)?.image } != nil
      }
      touchID.touch(recognized: true)
      do {
        try await ctx.waitUntil("filled with the clicked login", timeout: 10) {
          card().map { $0.username.value == login.username && $0.password.value == saved } ?? false
        }
      } catch {
        ctx.log("filled \(question.filled?.username ?? "nothing"), card \(card() != nil), fields \(card()?.username.value ?? "-"), "
                + "top \(String(describing: app.cards.top.map { PromptCards.viewKey(for: $0) }))")
        throw error
      }
      try ctx.unwrap(card(), "the card").respond(false)
      try await ctx.waitUntil("the card canceled", timeout: 10) { card() == nil }
      ctx.expect(!question.fill(login), "a yes after the card was answered fills nothing")
      // Esc closes the list, and the room it took below the card goes with it: a click there is the dim's again.
      let again = try await openOther(logins: 3)
      let below = NSPoint(x: last.midX, y: last.midY)
      ctx.expect(PageCards.cardContains(tabID: tab, windowPoint: below) == true, "the open list's last row is the card's")
      try esc(again)
      try await ctx.waitUntil("the list closed", timeout: 5) { again.list?.isHidden == true }
      try await ctx.waitUntil("the room below the card gone with the list", timeout: 5) {
        PageCards.cardContains(tabID: tab, windowPoint: below) == false
      }
      try ctx.unwrap(card(), "the card").respond(false)
      try await ctx.waitUntil("the card canceled", timeout: 10) { card() == nil }
      try passwords.controller.store.delete(host: host, username: "basic-third")
      passwords.controller.storeDidChange()
    }

    try await ctx.step("two saved logins: a touch on the picked one fills the card, which waits for Log In") {
      let modal = try await openOther(logins: 2)
      let question = try ctx.unwrap(asked(), "the card's question")
      let index = try ctx.unwrap(question.logins.firstIndex { $0.username == "basic-user" }, "basic-user listed")
      if question.picked != index {
        let started = touchID.started
        modal.pickLogin(index)
        try await ctx.waitUntil("Touch ID waits on the picked row", timeout: 10) {
          touchID.started > started && touchID.current?.isWaiting == true
        }
        try await ctx.waitUntil("stand-in glyph painted", timeout: 3) {
          touchID.current.flatMap { UISuites.firstDescendant(of: NSImageView.self, in: $0.view)?.image } != nil
        }
      }
      try await UISuites().windowAtRest(ctx, "picked login row settled", in: w)
      ctx.capture(w, prefix + "basic-auth-list-two-logins")
      touchID.touch(recognized: true)
      try await ctx.waitUntil("filled with the picked login", timeout: 10) {
        modal.username.value == "basic-user" && modal.password.value == "basic-pass"
      }
      ctx.expect(modal.list?.isHidden == true, "the list closed with the fill")
      let dismissed = await ctx.poll(timeout: 0.4) { card() !== modal }
      ctx.expect(!dismissed && card() === modal, "a touch fills only: the card waits for Log In")
      try await UISuites().windowAtRest(ctx, "filled HTTP auth card settled", in: w)
      ctx.capture(w, prefix + "basic-auth-filled")
      modal.respond(true)
      try await ctx.waitUntil("signed in with the saved login", timeout: 15) { signedIn(on: other) }
      ctx.expect(passwords.controller.pendingSaves[tab] == nil, "already saved: nothing to ask")
      ctx.expect(touchID.sizeMismatches.isEmpty, "every glyph at macOS's own size: \(touchID.sizeMismatches)")
    }
  }
}
