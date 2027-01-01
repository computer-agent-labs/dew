#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// An extension asking for the microphone from its own pages, as meeting recorders do: Dew's card asks, names the
/// extension, and an Allow is the extension's (its offscreen recorder then records too).
extension UISuites {
  func addExtensionMediaTests(_ s: E2ESuite) {
    let shell: Set<E2ERequirement> = [.shellDriver, .realEngine]

    s.test("extensions: an extension's page in a tab asking for the microphone gets Dew's card naming the extension",
           requires: shell) { ctx in
      try ctx.requireSystemMedia(["microphone"])
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ext = try await ctx.micExtension()
      let origin = try ctx.unwrap(URL(string: "chrome-extension://\(ext.id)/"), "the extension's origin")
      Self.forgetMicrophone(ctx, origin)
      let ids = try await ctx.workspace(d, "Extension microphone", tree: [("ext", [])], urls: [origin.appendingPathComponent("page.html")])
      let tabID = try ctx.unwrap(UUID(uuidString: ids["ext"]), "tab id")
      await d.e2eSelectTab(id: ids["ext"])
      let page = try await ctx.readyBrowser(d, w, ids["ext"], fixtureReady: false)
      try await ctx.waitForJS(page, "window.__result && window.__result.ready === true", timeout: 10)
      _ = try await ctx.js(page, "(window.__ask(), true)", userGesture: true)
      let watched = try await Self.card(ctx, w, on: tabID)
      try await Self.expectNamesExtension(ctx, w, ext.name)
      await Self.captureCard(ctx, app, w, "extension-mic-tab-card")
      // An extension's answers: Always allow (Allow once in its ⌄) and Don't allow, where a site's card has Allow once
      // first. Don't allow: the page hears a refusal.
      let answers = try ctx.unwrap(PageCards.answers(for: watched.modal, done: {}), "the card's answers")
      ctx.expectEqual(answers.map(\.title), ["Always allow", "Don't allow"], "Always allow beside Don't allow")
      ctx.expectEqual(answers.first?.more.map(\.title).filter { !$0.isEmpty }, ["Always allow", "Allow once"], "Allow once in its menu")
      try ctx.unwrap(answers.last, "Don't allow").action()
      let refused = try await ctx.waitForJS(page, "window.__result.ask", timeout: 10)
      ctx.expectEqual(refused["error"].string, "NotAllowedError", "Don't allow refuses the page")
    }

    s.test("extensions: an extension's popup asking for the microphone gets Dew's card on the page while the popup stays open",
           requires: shell) { ctx in
      try ctx.requireSystemMedia(["microphone"])
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let extensions = try ctx.unwrap(app.extensions, "extensions system")
      let ext = try await ctx.micExtension()
      let origin = try ctx.unwrap(URL(string: "chrome-extension://\(ext.id)/"), "the extension's origin")
      Self.forgetMicrophone(ctx, origin)
      // A page of its own for the popup to act on.
      let ids = try await ctx.workspace(d, "Extension microphone popup", tree: [("page", [])])
      let tabID = try ctx.unwrap(UUID(uuidString: ids["page"]), "tab id")
      await d.e2eSelectTab(id: ids["page"])
      _ = try await ctx.readyBrowser(d, w, ids["page"])
      ctx.onCleanup { if extensions.popup != nil { extensions.closePopup() } }

      @MainActor func openPopup() async throws -> any BrowserHandle {
        extensions.togglePopup(ext.id)
        try await ctx.waitUntil("its popup is open", timeout: 10) { extensions.popup?.extensionID == ext.id && extensions.popup?.handle != nil }
        let popup = try ctx.unwrap(extensions.popup?.handle, "popup")
        try await ctx.waitForJS(popup, "window.__result && window.__result.ready === true", timeout: 10)
        return popup
      }

      try await ctx.step("the popup's question is Dew's card on the page, and goes when the popup closes") {
        let popup = try await openPopup()
        _ = try await ctx.js(popup, "(window.__ask(), true)", userGesture: true)
        do { _ = try await Self.card(ctx, w, on: tabID) } catch {
          ctx.log("the popup heard \((try? await ctx.js(popup, "window.__result.ask || null"))?.brief() ?? "?")")
          throw error
        }
        try await Self.expectNamesExtension(ctx, w, ext.name)
        // A click on the card (its words, not a button) leaves the popup open: the card is about it.
        let card = try ctx.unwrap(Self.cardFrame(w), "the card's frame")
        await E2EInput.click(at: NSPoint(x: card.midX, y: card.maxY - 20), in: w)
        await ctx.sleep(0.4)
        ctx.expect(extensions.popup?.handle === popup, "the popup stays open with the card")
        await Self.captureCard(ctx, app, w, "extension-mic-popup-card")
        extensions.closePopup()
        try await ctx.waitUntil("the card goes with the popup", timeout: 5) {
          if case .mediaCapture? = PageCards.presenter(for: tabID).current { return false }
          return true
        }
      }

      try await ctx.step("Always allow: the popup gets the microphone, and so does the extension's offscreen recorder") {
        let popup = try await openPopup()
        _ = try await ctx.js(popup, "(window.__ask(), true)", userGesture: true)
        let watched = try await Self.card(ctx, w, on: tabID)
        let allow = try ctx.unwrap(PageCards.answers(for: watched.modal, done: {})?.first, "the main answer")
        ctx.expectEqual(allow.title, "Always allow", "kept for the extension, with Allow once in its menu")
        allow.action()
        let allowed = try await ctx.waitForJS(popup, "window.__result.ask", timeout: 20)
        ctx.expect(allowed["ok"].bool == true, "the popup gets the microphone", allowed.brief())
        _ = try await ctx.js(popup, "(window.__offscreen(), true)")
        let offscreen = try await ctx.waitForJS(popup, "window.__result.offscreen", timeout: 20)
        ctx.expect(offscreen["ok"].bool == true, "the offscreen document gets the microphone", offscreen.brief())
      }
    }

    // On an engine that can't tell Dew of a capture, so its page's row couldn't show it, each is refused at once.
    s.test("extensions: an extension captures the page its popup was opened on with no card", requires: shell.union([.fixtures])) { ctx in
      let rig = try await Self.tabCaptureRig(ctx)
      let captures = DewEngineBootstrap.extensionCaptures
      ctx.log("the engine reports extensions' captures: \(captures)")
      for (key, how, options, tracks) in [
        ("both", "capture", "{video: true, audio: true}", ["audio:live", "video:live"]),
        ("sound", "capture", "{audio: true}", ["audio:live"]),
        ("bothByID", "streamID", "{video: true, audio: true}", ["audio:live", "video:live"]),
        ("soundByID", "streamID", "{audio: true}", ["audio:live"]),
      ] {
        _ = try await ctx.js(rig.popup, "(window.__capture('\(key)', '\(how)', \(options)), true)", userGesture: true)
        let got = try await Self.answered(ctx, rig.popup, "window.__result.\(key)", on: rig.tabID)
        guard captures else {
          ctx.expect(got["ok"].bool == false, "\(key): refused", got.brief())
          continue
        }
        ctx.expect(got["ok"].bool == true, "\(key): captured", got.brief())
        ctx.expectEqual((got["tracks"].array ?? []).compactMap(\.string), tracks, "\(key): its tracks")
        if tracks.count == 2 { ctx.expect((got["width"].int ?? 0) > 0, "\(key): a picture arrives", got.brief()) }
        _ = try await ctx.js(rig.popup, "(window.__release(), true)")
        await ctx.sleep(0.5)   // Chromium allows one capture of a page at a time
      }
    }

    s.test("extensions: a page's stream id whose extension is gone captures nothing and asks nobody", requires: shell.union([.fixtures])) { ctx in
      let rig = try await Self.tabCaptureRig(ctx)
      _ = try await ctx.js(rig.popup, "(window.__pageStreamID(), true)", userGesture: true)
      let stream = try ctx.unwrap(try await ctx.waitForJS(rig.popup, "window.__result.pageStreamID", timeout: 5).string, "a stream id")
      // Its registration goes with it; the id itself still names the page for a few seconds, so Dew is still asked.
      rig.extensions.closePopup()
      try await ctx.engine.extensions.uninstall(rig.id)
      _ = try await ctx.js(rig.page, """
        (navigator.mediaDevices.getUserMedia({video: {mandatory: {chromeMediaSource: 'tab', chromeMediaSourceId: '\(stream)'}}})
          .then(s => { s.getTracks().forEach(t => t.stop()); window.__late = 'captured' }, e => { window.__late = e.name }), true)
        """, userGesture: true)
      let late = try await Self.answered(ctx, rig.page, "window.__late", on: rig.tabID)
      ctx.expect(late.string != nil && late.string != "captured", "refused", late.brief())
    }

    s.test("extensions: a page an extension records shows the sharing mark on its row, whose click stops the recording", timeout: 150,
           requires: shell.union([.fixtures])) { ctx in try await Self.capturedPageMark(ctx) }

    s.test("extensions: an extension asking what to record gets Dew's picker and records only what is picked there", timeout: 150,
           requires: shell.union([.fixtures])) { ctx in try await Self.desktopPick(ctx) }

    s.test("extensions: what to record asked for a page or from a popup, side panel or service worker shows on that page, never with another profile's pages",
           timeout: 150, requires: shell.union([.fixtures])) { ctx in try await Self.desktopPickElsewhere(ctx) }
  }

  /// An extension asking for a window or a screen with no page under it.
  @MainActor private final class PagelessPick: DesktopPickRequest {
    let origin: URL? = nil
    let site: URL? = nil
    let kinds: Set<MediaCaptureKind> = [.screenVideo]
    let screenShare: ScreenShareOptions? = ScreenShareOptions(desktopPickHints: ["window": true, "screen": true])
    let extensionName = "Recorder"
    let recipient: String? = nil
    var mark = DesktopPickMark.recorder
    var onClose: (@MainActor () -> Void)?
    private(set) var allowed: Set<MediaCaptureKind>?
    func offers(_ page: BrowserID) -> Bool { true }
    func respond(allowed: Set<MediaCaptureKind>, remember: Bool) { self.allowed = self.allowed ?? allowed }
  }

  /// The desktop capture fixture, its page in a tab beside two others.
  private struct DesktopPickRig {
    let id: String, d: any E2EShellDriving, w: NSWindow, app: AppState, extensions: ExtensionsSystem, tag: Int
    let tabs: [String: BrowserTab], pages: [String: any BrowserHandle]

    @MainActor func tab(_ key: String, _ ctx: E2EContext) throws -> BrowserTab { try ctx.unwrap(tabs[key], key) }
    @MainActor func page(_ key: String, _ ctx: E2EContext) throws -> any BrowserHandle { try ctx.unwrap(pages[key], key) }
    @MainActor func marked(_ tab: BrowserTab) -> Bool { E2EViewFrames.frame("tabRow.screenShare.stop.\(tab.id.uuidString)", in: w) != nil }

    @MainActor func stop(_ tab: BrowserTab, _ ctx: E2EContext) async throws {
      let at = try ctx.unwrap(E2EViewFrames.frame("tabRow.screenShare.stop.\(tab.id.uuidString)", in: w), "the mark")
      await E2EInput.click(at: NSPoint(x: at.midX, y: at.midY), in: w)
    }

    /// The picker on `tab`'s own cards.
    @MainActor func picker(on tab: BrowserTab, _ ctx: E2EContext) async throws -> (request: WatchedMediaCaptureRequest, picker: ScreenSharePicker) {
      try await ctx.waitUntil("Dew's picker on \(tab.titleForTabRow)", timeout: 10) { self.shownPick(on: tab)?.picker != nil }
      let request = try ctx.unwrap(shownPick(on: tab), "the question")
      return (request, try ctx.unwrap(request.picker, "its picker"))
    }
    @MainActor func shownPick(on tab: BrowserTab) -> WatchedMediaCaptureRequest? {
      guard case .mediaCapture(let request, _, _)? = PageCards.presenter(for: tab.id).current else { return nil }
      return request as? WatchedMediaCaptureRequest
    }

    /// Asks in `handle`, or from the service worker; `call` is `__choose`'s arguments.
    @MainActor func ask(_ handle: any BrowserHandle, _ call: String, fromWorker: Bool = false, _ ctx: E2EContext) async throws {
      _ = try await ctx.js(handle, "(window.\(fromWorker ? "__chooseFromWorker" : "__choose")(\(call)), true)", userGesture: true)
    }
    @MainActor func answer(_ handle: any BrowserHandle, _ ctx: E2EContext) async throws -> JSONValue {
      try await ctx.waitForJS(handle, "window.__result.pick", timeout: 10)
    }
    /// Records with `id` (nil: none), with the "desktop" source's sound.
    @MainActor func record(_ handle: any BrowserHandle, _ id: String?, _ ctx: E2EContext) async throws -> JSONValue {
      _ = try await ctx.js(handle, "(window.__result.record = null, window.__record(\(id.map { "'\($0)'" } ?? "null"), true), true)", userGesture: true)
      return try await ctx.waitForJS(handle, "window.__result.record", timeout: 15)
    }
    /// A page's own getUserMedia with `id`: the error's name, or "captured".
    @MainActor func pageRecords(_ handle: any BrowserHandle, _ id: String, _ ctx: E2EContext) async throws -> String? {
      _ = try await ctx.js(handle, """
        (window.__late = null, navigator.mediaDevices.getUserMedia({video: {mandatory: {chromeMediaSource: 'desktop', chromeMediaSourceId: '\(id)'}}})
          .then(s => { window.__held = s; window.__late = 'captured' }, e => { window.__late = e.name }), true)
        """, userGesture: true)
      return try await ctx.waitForJS(handle, "window.__late", timeout: 15).string
    }
  }

  @MainActor private static func desktopPickRig(_ ctx: E2EContext) async throws -> DesktopPickRig {
    guard DewEngineBootstrap.desktopPicks else { try ctx.envBlocked("this engine doesn't ask Dew what an extension may record") }
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let extensions = try ctx.unwrap(app.extensions, "extensions system")
    let id = try await ctx.engine.extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/desktop-capture"))
    ctx.onCleanup {
      if extensions.popup != nil { extensions.closePopup() }
      app.cards.dismissAllInWindow()
      try? await ctx.engine.extensions.uninstall(id)
    }
    await ctx.engine.extensions.refresh()
    // Its own addresses: the fixture finds a page by its, and one an earlier spec opened may still be closing.
    let tag = Int.random(in: 1000...9999)
    let recorderURL = try ctx.unwrap(URL(string: "chrome-extension://\(id)/recorder.html"), "the recorder's page")
    let ids = try await ctx.workspace(d, "What to record", tree: [("talk", []), ("other", []), ("recorder", [])],
                                      urls: [try ctx.fixture("/nav/a.html", ["rec": "talk\(tag)"]),
                                             try ctx.fixture("/nav/b.html", ["rec": "other\(tag)"]), recorderURL])
    var tabs: [String: BrowserTab] = [:], pages: [String: any BrowserHandle] = [:]
    for key in ["talk", "other", "recorder"] {
      let row = try ctx.unwrap(ids[key], key)
      try await ctx.clickRow(d, w, row)
      pages[key] = try await ctx.readyBrowser(d, w, row, fixtureReady: key != "recorder")
      tabs[key] = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: row), key)), key)
    }
    try await ctx.waitForJS(try ctx.unwrap(pages["recorder"], "recorder"), "window.__result && window.__result.ready === true", timeout: 10)
    return DesktopPickRig(id: id, d: d, w: w, app: app, extensions: extensions, tag: tag, tabs: tabs, pages: pages)
  }

  /// A recorder's page asks: the kinds it named, its name, a page picked there recorded and marked; refused, it
  /// hears nothing was picked; and a "desktop" recording with no pick behind it is refused, with no card.
  @MainActor private static func desktopPick(_ ctx: E2EContext) async throws {
    let rig = try await desktopPickRig(ctx)
    let (recorderTab, talkTab) = (try rig.tab("recorder", ctx), try rig.tab("talk", ctx))
    let (recorder, talk) = (try rig.page("recorder", ctx), try rig.page("talk", ctx))

    /// Asks for a page, picks talk, and gives back the stream id.
    @MainActor func pickedID() async throws -> String {
      try await rig.ask(recorder, "['tab', 'audio']", ctx)
      let asked = try await rig.picker(on: recorderTab, ctx)
      ctx.expect(asked.request.share(.page(talk.id), sound: true), "the engine takes the page")
      PageCards.presenter(for: recorderTab.id).endPageQuestions()
      let got = try await rig.answer(recorder, ctx)
      return try ctx.unwrap(got["id"].string.flatMap { $0.isEmpty ? nil : $0 }, "a stream id")
    }

    try await ctx.step("a page picked in the card is recorded, both rows show it, and Stop ends it") {
      try await rig.ask(recorder, "['tab', 'audio']", ctx)
      let asked = try await rig.picker(on: recorderTab, ctx)
      let offered = Set(asked.picker.pages.map(\.id))
      ctx.expect(offered.isSuperset(of: [talkTab.id, recorderTab.id]), "the open pages")
      ctx.expectEqual(asked.picker.pages.last?.id, recorderTab.id, "the recorder's own page last")
      ctx.expect(!asked.picker.offersWindow && !asked.picker.offersScreen, "only the kind it asked for")
      await ctx.sleep(NSEvent.doubleClickInterval + 0.2)   // its answers wait out a double-click once it's up
      let texts = SelfTestRunner.axTexts(rig.w)
      ctx.expect(texts.contains("Dew E2E Desktop Capture") && texts.contains("Choose what to share with this extension"),
                 "the card names the extension", "\(texts.prefix(40))")
      await Self.captureCard(ctx, rig.app, rig.w, "desktop-pick-recorder")
      let index = try ctx.unwrap(asked.picker.pages.firstIndex { $0.id == talkTab.id }, "talk in the picker")
      let row = try await ctx.visibleControl("modal.screenShare.page.\(index)", in: rig.w, "talk's row")
      await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: rig.w)
      await ctx.sleep(0.3)
      let share = try await ctx.visibleControl("modal.screenShare.share", in: rig.w, "Share")
      await E2EInput.click(at: NSPoint(x: share.midX, y: share.midY), in: rig.w)
      let got = try await rig.answer(recorder, ctx)
      let id = got["id"].string ?? ""
      ctx.expect(!id.isEmpty && got["sound"].bool == true, "a stream id, with sound", got.brief())
      ctx.expect(!rig.marked(talkTab), "nothing is recorded yet")
      let recorded = try await rig.record(recorder, id, ctx)
      ctx.expect(recorded["ok"].bool == true && (recorded["width"].int ?? 0) > 0, "it records, and a picture arrives", recorded.brief())
      ctx.expectEqual((recorded["tracks"].array ?? []).compactMap(\.string), ["audio", "video"], "with its sound")
      try await ctx.waitUntil("both rows are marked", timeout: 5) { rig.marked(talkTab) && rig.marked(recorderTab) }
      ctx.expectEqual(recorder.state.screenShare?.canSwitch, false, "no Share this page instead")
      ctx.capture(rig.w, "desktop-pick-recording")
      try await rig.stop(talkTab, ctx)
      try await ctx.waitForJS(recorder, "window.__ended === 2", timeout: 10)
      try await ctx.waitUntil("the marks go", timeout: 5) { !rig.marked(talkTab) && !rig.marked(recorderTab) }
      // The id was good once.
      let again = try await rig.record(recorder, id, ctx)
      ctx.expectEqual(again["error"].string, "NotAllowedError", "used already: refused")
    }

    try await ctx.step("with no pick behind it, a desktop recording is refused and nobody is asked") {
      for (name, id) in [("no id", nil), ("made up", "bm90IGEgcGljaw==")] as [(String, String?)] {
        let got = try await rig.record(recorder, id, ctx)
        ctx.expectEqual(got["error"].string, "NotAllowedError", name)
      }
      let id = try await pickedID()
      ctx.expectEqual(try await rig.pageRecords(talk, id, ctx), "NotAllowedError", "another page with the extension's id")
      let own = try await rig.record(recorder, id, ctx)
      ctx.expect(own["ok"].bool == true, "the id is still the extension's", own.brief())
      _ = try await ctx.js(recorder, "(window.__release(), true)")
      try await ctx.waitUntil("the mark goes when the extension stops", timeout: 5) { !rig.marked(talkTab) }
      let late = try await pickedID()
      await ctx.sleep(11)   // the engine's own clock: an id is good for 10 seconds
      let expired = try await rig.record(recorder, late, ctx)
      ctx.expectEqual(expired["error"].string, "NotAllowedError", "expired")
      ctx.expect(!rig.marked(talkTab) && rig.shownPick(on: recorderTab) == nil && rig.shownPick(on: talkTab) == nil, "no mark, no card")
    }

    try await ctx.step("refused, the extension hears that nothing was picked; canceled, its card goes") {
      try await rig.ask(recorder, "['screen', 'window', 'tab']", ctx)
      let asked = try await rig.picker(on: recorderTab, ctx)
      ctx.expect(asked.picker.offersWindow && asked.picker.offersScreen && !asked.picker.pages.isEmpty, "all it asked for")
      ctx.expect(!asked.picker.reservesSoundRow, "no sound asked, none offered")
      await ctx.sleep(NSEvent.doubleClickInterval + 0.2)
      await Self.captureCard(ctx, rig.app, rig.w, "desktop-pick-everything")
      let refuse = try await ctx.visibleControl("modal.screenShare.refuse", in: rig.w, "Don't allow")
      await E2EInput.click(at: NSPoint(x: refuse.midX, y: refuse.midY), in: rig.w)
      var got = try await rig.answer(recorder, ctx)
      ctx.expect(got["id"].string == "" && got["error"].string == "", "Don't allow: no id, no error", got.brief())

      try await rig.ask(recorder, "['window', 'screen']", ctx)
      ctx.expect(try await rig.picker(on: recorderTab, ctx).picker.pages.isEmpty, "no pages where it didn't ask for them")
      _ = try await ctx.js(recorder, "(window.__cancel(), true)")
      try await ctx.waitUntil("canceled by the extension: its card goes", timeout: 5) { rig.shownPick(on: recorderTab) == nil }
      // Chromium drops the callback of a request its extension cancels.
      ctx.expect(try await ctx.js(recorder, "window.__result.pick === null").bool == true, "and it hears nothing, as in Chrome")

      try await rig.ask(recorder, "['audio']", ctx)
      got = try await rig.answer(recorder, ctx)
      ctx.expectEqual(got["error"].string, "At least one source type must be specified.", "nothing to pick from: Chrome's error")
    }
  }

  /// Asked for a page, the card is on that page, names its site, and the id is that page's; asked from a popup or a
  /// side panel, the card is on the page under it, whose row shows the recording. Private and other profiles' pages are neither offered nor taken.
  @MainActor private static func desktopPickElsewhere(_ ctx: E2EContext) async throws {
    let rig = try await desktopPickRig(ctx)
    let (talkTab, otherTab, recorderTab) = (try rig.tab("talk", ctx), try rig.tab("other", ctx), try rig.tab("recorder", ctx))
    let (recorder, talk, other) = (try rig.page("recorder", ctx), try rig.page("talk", ctx), try rig.page("other", ctx))

    // Open pages it may not have: a private one, and another profile's.
    let url = try ctx.fixture("/nav/c.html")
    let privateWorkspace = try ctx.unwrap(rig.app.createPrivateWorkspace(), "a private workspace")
    let team = rig.app.actions.createProfile(name: "E2E Recording \(Int.random(in: 1000...9999))")
    ctx.onCleanup {
      await rig.d.e2eDeleteWorkspace(id: privateWorkspace.uuidString)
      rig.app.actions.deleteProfile(team.id)
    }
    let privateID = try ctx.unwrap(rig.app.createTab(url: url, options: TabOpenOptions(switchToTab: true, workspaceID: privateWorkspace)), "a private page")
    let privatePage = try await ctx.readyBrowser(rig.d, rig.w, privateID.uuidString)
    let home = try ctx.unwrap(talkTab.workspace, "the workspace")
    let teamIDs = try await ctx.workspace(rig.d, "Another profile", tree: [("page", [])], urls: [url])
    let teamTab = try ctx.unwrap(UUID(uuidString: teamIDs["page"]).flatMap { rig.app.library.tab(withID: $0) }, "its tab")
    try await ctx.clickRow(rig.d, rig.w, teamTab.id.uuidString)
    _ = try await ctx.readyBrowser(rig.d, rig.w, teamTab.id.uuidString)
    rig.app.actions.setProfile(team.id, for: try ctx.unwrap(teamTab.workspace, "its workspace"))
    try await ctx.waitUntil("its page runs in the other profile", timeout: 30) {
      rig.app.runtime.browser(for: teamTab)?.profile == team.engineProfile && teamTab.liveState.loadState == .loaded(nil)
    }
    let teamPage = try ctx.unwrap(rig.app.runtime.browser(for: teamTab), "its page")
    await rig.d.e2eSelectWorkspace(id: home.id.uuidString)

    try await ctx.step("asked for a page: its card, its site, its id") {
      try await ctx.clickRow(rig.d, rig.w, talkTab.id.uuidString)
      try await rig.ask(recorder, "['tab'], 'talk\(rig.tag)'", ctx)
      let asked = try await rig.picker(on: talkTab, ctx)
      ctx.expectEqual(asked.picker.pages.first?.id, talkTab.id, "the page it's used on first")
      let offered = asked.picker.pages.map(\.browser)
      ctx.expect(!offered.contains(privatePage.id) && !offered.contains(teamPage.id), "no private page, no other profile's")
      let site = try ctx.unwrap(asked.request.desktopPick?.recipient, "the site that gets it")
      ctx.expect(site.hasPrefix(talk.state.url?.host() ?? "?"), "names the page's site", site)
      await ctx.sleep(NSEvent.doubleClickInterval + 0.2)
      ctx.expect(SelfTestRunner.axTexts(rig.w).contains("Choose what to share with \(site)"), "on the card")
      await Self.captureCard(ctx, rig.app, rig.w, "desktop-pick-site")
      for page in [privatePage, teamPage] {
        ctx.expect(asked.request.desktopPick?.offers(page.id) == false, "the engine says no to it too")
      }
      ctx.expect(asked.request.share(.page(other.id), sound: false), "another page picked")
      PageCards.presenter(for: talkTab.id).endPageQuestions()
      let id = try ctx.unwrap(try await rig.answer(recorder, ctx)["id"].string, "an id")
      ctx.expectEqual(try await rig.record(recorder, id, ctx)["error"].string, "NotAllowedError", "the id isn't the extension's own")
      ctx.expectEqual(try await rig.pageRecords(talk, id, ctx), "captured", "the page records")
      try await ctx.waitUntil("both rows are marked", timeout: 5) { rig.marked(talkTab) && rig.marked(otherTab) }
      try await rig.stop(talkTab, ctx)
      try await ctx.waitForJS(talk, "window.__held.getVideoTracks()[0].readyState === 'ended'", timeout: 10)
    }

    try await ctx.step("a page of another profile answered anyway: nothing is picked") {
      try await rig.ask(recorder, "['tab'], 'talk\(rig.tag)'", ctx)
      let asked = try await rig.picker(on: talkTab, ctx)
      ctx.expect(!asked.request.share(.page(teamPage.id), sound: false), "the engine refuses it")
      PageCards.presenter(for: talkTab.id).endPageQuestions()
      ctx.expectEqual(try await rig.answer(recorder, ctx)["id"].string, "", "no id")
    }

    try await ctx.step("the page goes elsewhere: its card goes, nothing is picked") {
      try await rig.ask(recorder, "['tab'], 'other\(rig.tag)'", ctx)
      try await ctx.clickRow(rig.d, rig.w, otherTab.id.uuidString)
      do { _ = try await rig.picker(on: otherTab, ctx) } catch {
        ctx.log("the extension has \(try await ctx.js(recorder, "window.__result.pick").brief())")
        throw error
      }
      _ = try await ctx.js(other, "(location.reload(), true)")
      ctx.expectEqual(try await rig.answer(recorder, ctx)["id"].string, "", "no id")
      try await ctx.waitUntil("its card goes", timeout: 5) { rig.shownPick(on: otherTab) == nil }
    }

    try await ctx.step("asked from a popup: the card on the page under it, whose row alone shows the recording") {
      try await ctx.clickRow(rig.d, rig.w, talkTab.id.uuidString)
      rig.extensions.togglePopup(rig.id)
      try await ctx.waitUntil("its popup is open", timeout: 10) { rig.extensions.popup?.extensionID == rig.id && rig.extensions.popup?.handle != nil }
      let popup = try ctx.unwrap(rig.extensions.popup?.handle, "popup")
      try await ctx.waitForJS(popup, "window.__result && window.__result.ready === true", timeout: 10)
      try await rig.ask(popup, "['tab', 'window', 'screen']", ctx)
      let asked = try await rig.picker(on: talkTab, ctx)
      ctx.expectEqual(asked.picker.pages.first?.id, talkTab.id, "the page under it first")
      ctx.expectEqual(asked.request.desktopPick?.mark, .page(talk.id), "a window or a screen would show on that page")
      ctx.expect(asked.request.share(.page(talk.id), sound: false), "the page is picked")
      PageCards.presenter(for: talkTab.id).endPageQuestions()
      let id = try ctx.unwrap(try await rig.answer(popup, ctx)["id"].string, "an id")
      let recorded = try await rig.record(popup, id, ctx)
      ctx.expect(recorded["ok"].bool == true, "the popup records", recorded.brief())
      try await ctx.waitUntil("the page's row is marked", timeout: 5) { rig.marked(talkTab) }
      try await rig.stop(talkTab, ctx)
      try await ctx.waitUntil("Stop ends it", timeout: 5) { !rig.marked(talkTab) }
      // Closed while it asks: the card goes with it.
      if rig.extensions.popup == nil { rig.extensions.togglePopup(rig.id) }
      try await ctx.waitUntil("its popup is open", timeout: 10) { rig.extensions.popup?.handle != nil }
      let second = try ctx.unwrap(rig.extensions.popup?.handle, "popup")
      try await ctx.waitForJS(second, "window.__result && window.__result.ready === true", timeout: 10)
      try await rig.ask(second, "['tab']", ctx)
      _ = try await rig.picker(on: talkTab, ctx)
      rig.extensions.closePopup()
      try await ctx.waitUntil("the card goes with the popup", timeout: 5) { rig.shownPick(on: talkTab) == nil }
    }

    try await ctx.step("asked from the service worker for a page: its card, its id; for no page, Chrome's error") {
      try await ctx.clickRow(rig.d, rig.w, talkTab.id.uuidString)
      try await rig.ask(recorder, "['tab'], 'talk\(rig.tag)'", fromWorker: true, ctx)
      let asked = try await rig.picker(on: talkTab, ctx)
      let offered = asked.picker.pages.map(\.browser)
      ctx.expect(!offered.contains(privatePage.id) && !offered.contains(teamPage.id), "no private page, no other profile's")
      ctx.expect(asked.request.share(.page(other.id), sound: false), "another page picked")
      PageCards.presenter(for: talkTab.id).endPageQuestions()
      let id = try ctx.unwrap(try await rig.answer(recorder, ctx)["id"].string, "an id")
      ctx.expectEqual(try await rig.record(recorder, id, ctx)["error"].string, "NotAllowedError", "the id isn't the extension's own")
      ctx.expectEqual(try await rig.pageRecords(talk, id, ctx), "captured", "the page records")
      try await ctx.waitUntil("both rows are marked", timeout: 5) { rig.marked(talkTab) && rig.marked(otherTab) }
      try await rig.stop(talkTab, ctx)
      try await ctx.waitUntil("Stop ends it", timeout: 5) { !rig.marked(talkTab) && !rig.marked(otherTab) }

      try await rig.ask(recorder, "['tab']", fromWorker: true, ctx)
      let got = try await rig.answer(recorder, ctx)
      ctx.expect(got["id"].string == "" && got["error"].string?.contains("target tab is required") == true, "no page named", got.brief())
      ctx.expect(rig.shownPick(on: talkTab) == nil && rig.shownPick(on: recorderTab) == nil, "and no card")
    }

    try await ctx.step("asked from a side panel: the card on the page beside it, the recorded page's row shows it") {
      let panels = rig.extensions.sidePanels
      panels.handle(ExtensionSidePanelRequest(kind: .toggle, extensionID: rig.id, tab: talk, scope: .fromOptions))
      ctx.onCleanup { panels.closeShown() }
      try await ctx.waitUntil("its side panel is open", timeout: 10) { panels.shownSession(rig.id) != nil }
      let panel = try ctx.unwrap(panels.shownSession(rig.id)?.handle, "side panel")
      try await ctx.waitForJS(panel, "window.__result && window.__result.ready === true", timeout: 10)
      try await rig.ask(panel, "['tab', 'window', 'screen']", ctx)
      let asked = try await rig.picker(on: talkTab, ctx)
      ctx.expectEqual(asked.picker.pages.first?.id, talkTab.id, "the page beside it first")
      ctx.expectEqual(asked.request.desktopPick?.mark, .page(talk.id), "a window or a screen would show on that page")
      ctx.expect(asked.request.share(.page(other.id), sound: false), "another page is picked")
      PageCards.presenter(for: talkTab.id).endPageQuestions()
      let id = try ctx.unwrap(try await rig.answer(panel, ctx)["id"].string, "an id")
      let recorded = try await rig.record(panel, id, ctx)
      ctx.expect(recorded["ok"].bool == true, "the side panel records", recorded.brief())
      try await ctx.waitUntil("the recorded page's row is marked", timeout: 5) { rig.marked(otherTab) }
      ctx.expect(!rig.marked(talkTab), "and only that one")
      try await rig.stop(otherTab, ctx)
      try await ctx.waitForJS(panel, "window.__ended >= 1", timeout: 10)
      // Closed while it asks: the card goes with it.
      try await rig.ask(panel, "['tab']", ctx)
      _ = try await rig.picker(on: talkTab, ctx)
      panels.closeShown()
      try await ctx.waitUntil("the card goes with the side panel", timeout: 5) { rig.shownPick(on: talkTab) == nil }
    }

    try await ctx.step("asked over a WebKit page: a window or a screen is offered, marked on that page's row, whose Stop ends it") {
      guard #available(macOS 15.4, *), WebKitExtensionBridge.shared.isAvailable else { ctx.log("no WebKit stand-ins here"); return }
      try await ctx.clickRow(rig.d, rig.w, otherTab.id.uuidString)
      rig.app.runtime.switchEngine(otherTab, to: .webkit, url: try ctx.unwrap(other.state.url, "its address"))
      try await ctx.waitUntil("it shows in WebKit", timeout: 20) {
        rig.app.runtime.browser(for: otherTab) is WebKitBrowserHandle && otherTab.liveState.loadState == .loaded(nil)
      }
      let webKit = try ctx.unwrap(rig.app.runtime.browser(for: otherTab) as? WebKitBrowserHandle, "its WebKit page")
      rig.extensions.togglePopup(rig.id)
      try await ctx.waitUntil("its popup is open", timeout: 15) { rig.extensions.popup?.extensionID == rig.id && rig.extensions.popup?.handle != nil }
      let popup = try ctx.unwrap(rig.extensions.popup?.handle, "popup")
      try await ctx.waitForJS(popup, "window.__result && window.__result.ready === true", timeout: 10)
      let standIn = try ctx.unwrap(WebKitExtensionBridge.shared.standIn(for: webKit), "its stand-in")
      try await rig.ask(popup, "['tab', 'window', 'screen']", ctx)
      let asked = try await rig.picker(on: otherTab, ctx)
      ctx.expect(asked.picker.offersWindow && asked.picker.offersScreen, "a window and a screen")
      ctx.expect(!asked.picker.pages.map(\.browser).contains(standIn.id), "the stand-in isn't a page to pick")
      ctx.expectEqual(asked.request.desktopPick?.mark, .page(standIn.id), "either would show on that page")
      // The stand-in itself, recorded: what reports there as a window or a screen would, without macOS's picker.
      ctx.expect(asked.request.share(.page(standIn.id), sound: false), "the engine takes it")
      PageCards.presenter(for: otherTab.id).endPageQuestions()
      let id = try ctx.unwrap(try await rig.answer(popup, ctx)["id"].string, "an id")
      let recorded = try await rig.record(popup, id, ctx)
      ctx.expect(recorded["ok"].bool == true, "the popup records", recorded.brief())
      try await ctx.waitUntil("the WebKit page's row is marked", timeout: 5) { rig.marked(otherTab) }
      // Not by a click, which closes the popup too, and that alone ends its recording.
      rig.app.runtime.stopScreenShare(involving: otherTab)
      try await ctx.waitForJS(popup, "window.__ended >= 1", timeout: 10)
      try await ctx.waitUntil("the mark goes", timeout: 5) { !rig.marked(otherTab) }
      rig.extensions.closePopup()
    }

    try await ctx.step("asked with no page to show it on: nothing is picked, and Dew says to open one") {
      let pick = PagelessPick()
      rig.app.effects.present(mediaCapture: pick, for: nil)
      ctx.expectEqual(pick.allowed, [], "answered at once, nothing picked")
      let said = rig.app.toasts.toasts.filter { $0.title == "Open a page first" }
      ctx.expect(!said.isEmpty, "said")
      for toast in said { rig.app.toasts.dismiss(id: toast.id) }
    }
  }

  /// A recorder's page records another page: that page's row alone shows the sharing mark, whose click ends the
  /// recording and tells the extension; the mark goes when the extension stops, closes or is removed, and a site's share
  /// of the same page shows as the same one mark, which stops both.
  @MainActor private static func capturedPageMark(_ ctx: E2EContext) async throws {
    guard DewEngineBootstrap.extensionCaptures else { try ctx.envBlocked("this engine doesn't report extensions' captures") }
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let extensions = try ctx.unwrap(app.extensions, "extensions system")
    let id = try await ctx.engine.extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/tab-capture"))
    ctx.onCleanup {
      if extensions.popup != nil { extensions.closePopup() }
      ScreenSharePicker.scenarioStopHover = nil
      app.cards.dismissAllInWindow()
      try? await ctx.engine.extensions.uninstall(id)
    }
    await ctx.engine.extensions.refresh()
    let recorderURL = try ctx.unwrap(URL(string: "chrome-extension://\(id)/popup.html"), "the recorder's page")
    let ids = try await ctx.workspace(d, "Recorded page", tree: [("talk", []), ("other", []), ("meet", []), ("recorder", [])],
                                      urls: [try ctx.fixture("/nav/a.html"), try ctx.fixture("/nav/b.html"), try ctx.fixture("/nav/c.html"), recorderURL])
    var tabs: [String: BrowserTab] = [:], pages: [String: any BrowserHandle] = [:]
    for key in ["recorder", "meet", "other", "talk"] {
      let row = try ctx.unwrap(ids[key], key)
      try await ctx.clickRow(d, w, row)
      pages[key] = try await ctx.readyBrowser(d, w, row, fixtureReady: key != "recorder")
      tabs[key] = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: row), key)), key)
    }
    let (talk, other, meet) = (try ctx.unwrap(tabs["talk"], "talk"), try ctx.unwrap(tabs["other"], "other"), try ctx.unwrap(tabs["meet"], "meet"))
    let (recorder, meeting) = (try ctx.unwrap(pages["recorder"], "recorder"), try ctx.unwrap(pages["meet"], "meeting"))
    try await ctx.waitForJS(recorder, "window.__result && window.__result.ready === true", timeout: 10)
    let mark = { (tab: BrowserTab) in E2EViewFrames.frame("tabRow.screenShare.stop.\(tab.id.uuidString)", in: w) }

    let words = { (tab: BrowserTab) in
      let view = E2EViewFrames.tagged("tabRow.screenShare.stop.\(tab.id.uuidString)", in: w)?.view
      return sequence(first: view, next: { $0?.superview }).prefix(3).compactMap { $0?.accessibilityLabel() }.first { !$0.isEmpty }
    }

    @MainActor func record(_ tab: BrowserTab) async throws {
      try await ctx.clickRow(d, w, tab.id.uuidString)
      extensions.togglePopup(id)
      try await ctx.waitUntil("its popup is open", timeout: 10) { extensions.popup?.extensionID == id && extensions.popup?.handle != nil }
      let popup = try ctx.unwrap(extensions.popup?.handle, "popup")
      try await ctx.waitForJS(popup, "window.__result && window.__result.ready === true", timeout: 10)
      _ = try await ctx.js(popup, "(window.__streamID(), true)", userGesture: true)
      let stream = try ctx.unwrap(try await ctx.waitForJS(popup, "window.__result.streamID", timeout: 5).string, "a stream id")
      extensions.closePopup()
      _ = try await ctx.js(recorder, "(window.__result.record = null, window.__record('\(stream)'), true)", userGesture: true)
      let got = try await Self.answered(ctx, recorder, "window.__result.record", on: tab.id)
      ctx.expectEqual(got.string, "recording", "it records")
      try await ctx.waitUntil("the page's row is marked", timeout: 5) { mark(tab) != nil }
    }
    @MainActor func click(_ frame: CGRect?) async throws {
      let at = try ctx.unwrap(frame, "the mark")
      await E2EInput.click(at: NSPoint(x: at.midX, y: at.midY), in: w)
    }

    try await record(talk)
    ctx.expect(tabs.values.filter { $0 !== talk }.allSatisfy { mark($0) == nil }, "no other row is marked, the recorder's own included")
    ctx.expectEqual(words(talk), "Stop capturing", "only an extension uses the page")
    ctx.capture(w, "extension-capture-mark")
    // Another page under the pointer isn't offered in its place.
    other.liveState.sidebarHover = .row
    await ctx.sleep(0.3)
    ctx.expect(E2EViewFrames.frame("tabRow.screenShare.instead.\(other.id.uuidString)", in: w) == nil, "no Share this page instead")
    other.liveState.sidebarHover = .none
    ScreenSharePicker.scenarioStopHover = talk.id
    talk.liveState.sidebarHover = .row
    await ctx.sleep(0.5)
    ctx.capture(w, "extension-capture-mark-hovered")
    ScreenSharePicker.scenarioStopHover = nil
    talk.liveState.sidebarHover = .none
    // Under the real pointer, come over the row: the stop glyph, and a tooltip that says the same (tooltips show only in
    // the app in front).
    if NSApp.isActive, let at = mark(talk) {
      let tip = { w.childWindows?.compactMap { $0 as? ToolTipWindow }.first { $0.isVisible && $0.alphaValue > 0.9 } }
      await E2EInput.hover(to: NSPoint(x: at.minX - 120, y: at.midY), in: w)
      try await ctx.waitUntil("the row has the pointer", timeout: 3) { talk.liveState.sidebarHover == .row }
      await E2EInput.hover(to: NSPoint(x: at.midX, y: at.midY), in: w)
      let button = { () -> TabActionButton? in
        let view = E2EViewFrames.tagged("tabRow.screenShare.stop.\(talk.id.uuidString)", in: w)?.view
        return sequence(first: view, next: { $0?.superview }).prefix(3).compactMap { $0 as? TabActionButton }.first
      }
      try await ctx.waitUntil("the stop glyph", timeout: 3) { button()?.shownSymbol == ScreenSharePicker.stopIcon }
      try await ctx.waitUntil("the mark's tooltip", timeout: 5) { tip()?.rows.isEmpty == false }
      ctx.expectEqual(tip()?.rows.map(\.title), ["Stop capturing"], "the tooltip")
      await ctx.sleep(0.3)
      if E2ECapture.screenCaptureAllowed, let screen = w.screen { ctx.captureScreen(screen, "extension-capture-tooltip") }  // a window of its own
    } else {
      ctx.log("the tooltip isn't checked: the app isn't in front")
    }

    // Its click: both tracks end, the extension hears of it, the mark goes.
    try await click(mark(talk))
    try await ctx.waitForJS(recorder, "window.__ended === 2 && window.__status === 'stopped'", timeout: 10)
    try await ctx.waitUntil("the mark goes with a click", timeout: 5) { mark(talk) == nil }

    // The extension stops by itself.
    try await record(talk)
    _ = try await ctx.js(recorder, "(window.__release(), true)")
    try await ctx.waitUntil("the mark goes when the extension stops", timeout: 5) { mark(talk) == nil }

    // A site shares the page too: one mark, whose click ends both.
    try await record(talk)
    try await ctx.clickRow(d, w, meet.id.uuidString)
    _ = try await ctx.js(meeting, "(navigator.mediaDevices.getDisplayMedia({video: true}).then(s => { window.__share = s }, e => { window.__share = e.name }), true)",
                         userGesture: true)
    var asked: (any MediaCaptureRequest)?
    try await ctx.waitUntil("the site's picker", timeout: 10) {
      if case .mediaCapture(let request, _, _)? = PageCards.presenter(for: meet.id).current { asked = request }
      return asked != nil
    }
    let talkPage = try ctx.unwrap(pages["talk"], "talk")
    ctx.expect(asked?.share(.page(talkPage.id), sound: false) == true, "the page is shared")
    PageCards.presenter(for: meet.id).endPageQuestions()
    try await ctx.waitUntil("shared by the site, recorded by the extension", timeout: 10) {
      talk.liveState.sharedBy == meet.id && talk.liveState.isCapturedByExtension && mark(meet) != nil
    }
    ctx.expectEqual([words(talk), words(meet)], ["Stop sharing", "Stop sharing"], "shared by a site too, and the site's own row")
    ctx.capture(w, "extension-capture-and-site-share")
    try await click(mark(talk))
    try await ctx.waitUntil("both end", timeout: 10) { mark(talk) == nil && mark(meet) == nil }
    try await ctx.waitForJS(recorder, "window.__ended === 2", timeout: 5)
    ctx.expectEqual(try await ctx.js(meeting, "window.__share.getVideoTracks()[0].readyState").string, "ended", "the site's track")

    // The recorded page closes: the extension's capture ends with it.
    try await record(talk)
    await d.e2eCloseTab(id: talk.id.uuidString)
    try await ctx.waitForJS(recorder, "window.__ended === 2", timeout: 10)

    // The extension is removed while it records.
    try await record(other)
    try await ctx.engine.extensions.uninstall(id)
    try await ctx.waitUntil("the mark goes with the extension", timeout: 10) { mark(other) == nil }
  }

  /// The tab capture fixture with its popup open over a page of its own; both go with the test.
  @MainActor private static func tabCaptureRig(_ ctx: E2EContext) async throws
    -> (id: String, tabID: UUID, page: any BrowserHandle, popup: any BrowserHandle, extensions: ExtensionsSystem) {
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let extensions = try ctx.unwrap(app.extensions, "extensions system")
    let id = try await ctx.engine.extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/tab-capture"))
    ctx.onCleanup {
      if extensions.popup != nil { extensions.closePopup() }
      try? await ctx.engine.extensions.uninstall(id)
    }
    await ctx.engine.extensions.refresh()
    let ids = try await ctx.workspace(d, "Extension tab capture", tree: [("page", [])])
    let tabID = try ctx.unwrap(UUID(uuidString: ids["page"]), "tab id")
    await d.e2eSelectTab(id: ids["page"])
    let page = try await ctx.readyBrowser(d, w, ids["page"])
    extensions.togglePopup(id)
    try await ctx.waitUntil("its popup is open", timeout: 10) { extensions.popup?.extensionID == id && extensions.popup?.handle != nil }
    let popup = try ctx.unwrap(extensions.popup?.handle, "popup")
    try await ctx.waitForJS(popup, "window.__result && window.__result.ready === true", timeout: 10)
    return (id, tabID, page, popup, extensions)
  }

  /// What `expression` comes to; a card on the page instead (which would keep it waiting) is named.
  @MainActor private static func answered(_ ctx: E2EContext, _ handle: any BrowserHandle, _ expression: String, on tabID: UUID) async throws -> JSONValue {
    do { return try await ctx.waitForJS(handle, expression, timeout: 12) } catch {
      let card = PageCards.presenter(for: tabID).current.map { String(describing: $0).prefix(80) }
      ctx.expect(card == nil, "no card asks about it", "\(card ?? "")")
      throw error
    }
  }

  /// The extension's origin asks again: its kept microphone answer cleared now and after the test.
  @MainActor private static func forgetMicrophone(_ ctx: E2EContext, _ origin: URL) {
    ctx.engine.setContentSetting(.microphone, origin: origin, value: .default, profile: .shared)
    ctx.onCleanup { ctx.engine.setContentSetting(.microphone, origin: origin, value: .default, profile: .shared) }
  }

  /// The microphone card on the page's list, once it shows.
  @MainActor private static func card(_ ctx: E2EContext, _ w: NSWindow, on tabID: UUID) async throws -> (modal: ModalPresenter.Modal, request: any MediaCaptureRequest) {
    var found: (ModalPresenter.Modal, any MediaCaptureRequest)?
    do {
      try await ctx.waitUntil("Dew's microphone card on the page", timeout: 10) {
        if let modal = PageCards.presenter(for: tabID).current, case .mediaCapture(let request, _, _) = modal {
          found = (modal, request)
          return Self.cardFrame(w) != nil
        }
        return false
      }
    } catch {
      // Where the question went instead, if anywhere.
      if let app = (NSApp.delegate as? AppDelegate)?.appState {
        for list in ModalCards.allPresenters(app) where !(list.stack + list.corner).isEmpty {
          ctx.log("a list holds \((list.stack + list.corner).map { String(describing: $0).prefix(80) }) (the page's: \(list === PageCards.presenter(for: tabID)))")
        }
      }
      ctx.log("card frame: \(Self.cardFrame(w).map { "\($0)" } ?? "none")")
      throw error
    }
    let (modal, request) = try ctx.unwrap(found, "the card")
    ctx.expectEqual(request.kinds, [.microphone], "it asks for the microphone")
    await ctx.sleep(NSEvent.doubleClickInterval + 0.2)   // its answers wait out a double-click once it's up
    return (modal, request)
  }

  @MainActor private static func expectNamesExtension(_ ctx: E2EContext, _ w: NSWindow, _ name: String) async throws {
    await ctx.sleep(0.4)
    let texts = SelfTestRunner.axTexts(w)
    ctx.expect(texts.contains(name), "the card names the extension", "\(texts.prefix(40))")
    ctx.expect(texts.contains("This extension would like to:"), "and says it's an extension", "\(texts.prefix(40))")
  }

  /// The microphone card's frame in the window, where its page's card layer draws it.
  @MainActor private static func cardFrame(_ w: NSWindow) -> NSRect? {
    @MainActor func find(_ view: NSView) -> NSView? {
      if view.accessibilityIdentifier() == "modal.mediaCapture", !view.isHiddenOrHasHiddenAncestor { return view }
      for sub in view.subviews { if let found = find(sub) { return found } }
      return nil
    }
    guard let root = w.contentView?.superview, let card = find(root) else { return nil }
    let frame = card.convert(card.bounds, to: nil)
    return frame.width > 0 && frame.height > 0 ? frame : nil
  }

  /// The window with the card, light and dark; the card's frame logged for cropping.
  @MainActor private static func captureCard(_ ctx: E2EContext, _ app: AppState, _ w: NSWindow, _ name: String) async {
    let saved = app.preferences.colorScheme
    for scheme in [ColorSchemeSetting.light, .dark] {
      app.preferences.colorScheme = scheme
      app.updatePalette()
      await ctx.sleep(0.8)
      _ = ctx.capture(w, "\(name)-\(scheme.rawValue)")
    }
    app.preferences.colorScheme = saved
    app.updatePalette()
    ctx.log("card frame \(Self.cardFrame(w).map { "\($0)" } ?? "none"), window \(w.frame.size), scale \(w.backingScaleFactor)")
  }
}
