#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// One variant's film: its name, a running count for the captures' order, and the manifest.
private final class TourFilm {
  let variant: String
  var n = 0
  var lines: [[String: Any]] = []
  /// The whole variant on video, when asked for (`DEW_E2E_RECORD_VIDEO=1`), with its marks.
  var video: E2EWindowFilm?
  init(_ variant: String) { self.variant = variant }
}

/// The person's way through: the cards' own buttons, or what the cards ask for (keys, clicks).
private enum TourWay { case showMe, own }

/// Tips in the real app: a compact hint is a toast that never takes the keyboard, typing
/// and modals hold a hint back, Tips off shows nothing, Reset tips starts over, a card hint shows in its panel beside
/// its control and answers to clicks there, one teaching surface shows at a time, and the tour runs its five steps in
/// the Playground from its cards and puts it away without a trace.
///
/// Tips are off in automated runs: run these with `--hints` (`scripts/run-e2e.sh "ui/tips*" --extra "--hints"`); without
/// it they skip. Nothing here waits on the clock for pacing or for a card left unread: Tips' own clock is moved
/// (`HintSystem.advance`). The cards are the real ones: clicks go to the card's panel through its own event path.
extension UISuites {
  func addHintsTests(_ s: E2ESuite) {
    @MainActor func tips(_ ctx: E2EContext, used seconds: TimeInterval = 31 * 60, keepOverview: Bool = false) throws -> (AppState, HintSystem) {
      try TipsE2E.tips(ctx, used: seconds, keepOverview: keepOverview)
    }

    @MainActor func wait(_ ctx: E2EContext, _ hints: HintSystem, _ what: String, timeout: TimeInterval = 5,
                         _ condition: @MainActor () -> Bool) async throws {
      try await TipsE2E.wait(ctx, hints, what, timeout: timeout, condition)
    }

    /// If the dormant sidebar step is active, click Next through its parts; otherwise wait for Lazy Search directly.
    @MainActor func pastSidebar(_ ctx: E2EContext, _ hints: HintSystem, _ w: NSWindow) async throws {
      try await wait(ctx, hints, "the first card is up", timeout: 8) {
        (hints.tourCard?.step == .sidebar || hints.tourCard?.step == .lazySearch) && hints.tourCard?.hidden == false
      }
      for _ in 0..<4 where hints.tourCard?.step == .sidebar {
        let title = hints.tourCard?.title
        try await clickOnCard(ctx, hints, w, "tour.card.showMe")
        try await wait(ctx, hints, "Next went on") { hints.tourCard?.step != .sidebar || hints.tourCard?.title != title }
      }
      try await wait(ctx, hints, "the Lazy Search card is up") { hints.tourCard?.step == .lazySearch && hints.tourCard?.hidden == false }
    }

    /// Waits for the shown hint/tour card panel (and its spotlight ring/arrow when `withConnector` is true) to finish animating.
    @MainActor func cardAtRest(_ ctx: E2EContext, _ w: NSWindow, _ what: String = "card at rest", withConnector: Bool = false) async throws {
      _ = await ctx.poll(timeout: 4) {
        guard let presenter = HintPresenter.lastShown, let panel = cardPanel(w) else { return false }
        guard presenter.stage == .shown, !presenter.holding, !presenter.gliding, panel.alphaValue >= 0.99 else { return false }
        if withConnector, let spotlight = presenter.spotlight, let root = spotlight.layer {
          var shapes: [CAShapeLayer] = []
          func collect(_ l: CALayer) {
            if let s = l as? CAShapeLayer { shapes.append(s) }
            for sub in l.sublayers ?? [] { collect(sub) }
          }
          collect(root)
          if shapes.contains(where: { $0.strokeEnd < 0.99 || ($0.animationKeys()?.isEmpty == false) }) { return false }
        }
        return true
      }
      if let panel = cardPanel(w), let view = panel.contentView {
        try await self.waitViewAtRest(ctx, what) { view }
      }
      if withConnector, let spotlight = HintPresenter.lastShown?.spotlight {
        try await self.waitViewAtRest(ctx, "\(what) connector") { spotlight }
      }
    }

    /// A step just done: its card stays, says what happened in place of what to do, and waits for Next (no timer).
    /// `holds`: it is still up after 2.5 s. Then Next.
    @MainActor func pastResult(_ ctx: E2EContext, _ hints: HintSystem, _ w: NSWindow, _ step: TourStep, said: String? = nil,
                               holds: Bool = false) async throws {
      try await wait(ctx, hints, "\(step.rawValue) done: its card says so, with Next") {
        hints.tourCard?.step == step && hints.tourCard?.result != nil && hints.tourCard?.hidden == false && onCard(w, "tour.card.next") != nil
      }
      if let said { ctx.expectEqual(hints.tourCard?.result, said, "what the \(step.rawValue) card says") }
      // (The step's words fade out over 0.25 s as the result's come in.)
      _ = await ctx.poll(timeout: 2) { onCard(w, "tour.card.showMe") == nil && onCard(w, "tour.card.result") != nil }
      try await cardAtRest(ctx, w, "\(step.rawValue) result settled")
      ctx.expect(onCard(w, "tour.card.showMe") == nil && onCard(w, "tour.card.result") != nil, "its result in place of its instructions, no Show me")
      // VoiceOver reads the result line by its id, `tour.card.result` (the card once drew it with no element). Only
      // where an assistive app reads the card at all (a shown desktop): there, the card itself is found by its id.
      let cardInTree = UISuites.axHasIdentifier("tour.card")
      ctx.log("\(step.rawValue): the card in the accessibility tree: \(cardInTree), its result line reads \(UISuites.axWords("tour.card.result"))")
      if cardInTree {
        // This step's own words (an earlier step's line left in the tree doesn't count).
        let result = hints.tourCard?.result ?? ""
        ctx.expect(!result.isEmpty && UISuites.axWords("tour.card.result").contains { $0.contains(result) },
                   "an assistive app finds the \(step.rawValue) card's result line", "\(UISuites.axWords("tour.card.result"))")
      }
      if holds {
        _ = await ctx.poll(timeout: 2.5) {
          hints.tourCard?.step != step || hints.tourCard?.result == nil || onCard(w, "tour.card.next") == nil
        }
        ctx.expect(hints.tourCard?.step == step && hints.tourCard?.result != nil && onCard(w, "tour.card.next") != nil,
                   "it stays until Next: no timer moves it on")
      }
      try await clickOnCard(ctx, hints, w, "tour.card.next")
      try await wait(ctx, hints, "Next went on from \(step.rawValue)") { hints.tourStep != step || !hints.isTourRunning }
    }

    /// After Show me on `step`'s card: its result card's Next, or nothing (the sidebar's and Workspaces' Next, Turn on AI,
    /// Ask Dew's, whose panel shows with no card over it and goes on by itself).
    @MainActor func onFromShowMe(_ ctx: E2EContext, _ hints: HintSystem, _ w: NSWindow, _ step: TourStep) async throws {
      try await wait(ctx, hints, "Show me did the \(step.rawValue) step") {
        hints.tourCard.map { $0.step != step || $0.result != nil && !$0.hidden } == true || !hints.isTourRunning
      }
      if hints.tourCard?.step == step, hints.tourCard?.result != nil { try await pastResult(ctx, hints, w, step) }
    }

    /// Next on the result card that's up: the card holds still while the window changes for the next step, then goes
    /// there as one card (its panel never leaves the screen), and only then is it a card with buttons again.
    @MainActor func nextGlides(_ ctx: E2EContext, _ app: AppState, _ hints: HintSystem, _ w: NSWindow) async throws {
      let from = try ctx.unwrap(hints.tourStep, "a step")
      let presenter = try ctx.unwrap(HintPresenter.lastShown, "the card's presenter")
      let start = try await clickOnCard(ctx, hints, w, "tour.card.next")
      var held = false, glided = false, gone = false, movedWhileHeld = false
      // Animations off: the card fades out, and back in already at the next step's place: every frame seen while it
      // fades back in is the frame it ends at (it came back at its old place, then jumped).
      var faded = false, out = false
      var fadingIn: [NSRect] = []
      _ = await ctx.poll(timeout: 3, interval: 0.016) {
        let panel = cardPanel(w)
        if panel == nil { gone = true }
        if let panel {
          if panel.alphaValue < 0.99 { faded = true }
          if panel.alphaValue < 0.05 { out = true }
          if out, panel.alphaValue >= 0.05, panel.alphaValue < 0.99 { fadingIn.append(panel.frame) }
        }
        if presenter.holding {
          held = true
          if let f = panel?.frame, f != start { movedWhileHeld = true }
        }
        if presenter.gliding { glided = true }
        return hints.tourStep != from && !presenter.holding && !presenter.gliding && held && onCard(w, "tour.card.skip") != nil
      }
      let moves = app.preferences.enableAnimations && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      ctx.expect(!gone, "the card never left the screen between the two steps")
      ctx.expect(held, "it held for the window to change first")
      ctx.expect(!movedWhileHeld, "and held still meanwhile")
      if moves {
        ctx.expect(glided, "then glided to the next step's place")
      } else {
        ctx.expect(faded && out, "with animations off it faded out instead of gliding")
        let end = cardPanel(w)?.frame
        let elsewhere = fadingIn.filter { $0 != end }
        ctx.expect(!fadingIn.isEmpty, "it was seen fading back in")
        ctx.expect(elsewhere.isEmpty, "it faded back in already at the next step's place, with no jump after",
                   "\(elsewhere.count) of \(fadingIn.count) looks elsewhere (first \(elsewhere.first.map { "\($0)" } ?? "-")), ends at \(end.map { "\($0)" } ?? "-")")
      }
      ctx.expect(hints.tourStep != from, "on to the next step")
    }

    @MainActor func footerTip(_ hints: HintSystem) -> HintCardModel? { hints.footerCard }

    @MainActor func cardPanel(_ w: NSWindow) -> HintPanel? { TipsE2E.cardPanel(w) }

    @MainActor func keepWithCard(_ ctx: E2EContext, _ w: NSWindow, _ name: String) { TipsE2E.keepWithCard(ctx, w, name) }

    /// Every Tips panel the app holds, on screen or not (a window that showed a card and closed must leave none).
    @MainActor func panelsAlive() -> Int { NSApp.windows.filter { $0 is HintPanel }.count }

    @MainActor func onCard(_ w: NSWindow, _ id: String) -> NSRect? { TipsE2E.onCard(w, id) }

    @discardableResult
    @MainActor func clickOnCard(_ ctx: E2EContext, _ hints: HintSystem, _ w: NSWindow, _ id: String,
                               film: E2EWindowFilm? = nil) async throws -> NSRect {
      try await TipsE2E.clickOnCard(ctx, hints, w, id, film: film)
    }

    /// The pointer moves over the card's panel, at a point of the panel's (handed to the card's own view, which is
    /// what tells the pointer is on the card: a posted move reaches no tracking area on a desktop that isn't shown).
    @MainActor func pointer(at point: NSPoint, in panel: HintPanel) {
      guard let view = panel.contentView as? HintHostingView,
            let event = E2EInput.mouseEvent(.mouseMoved, at: point, in: panel, clickCount: 0, pressure: 0) else { return }
      view.mouseMoved(with: event)
    }

    /// The practice page in front keeps its words clear of the tour's card: they end within the page's top 120 pt, and
    /// the card on screen doesn't lie over them. (Measured in the page itself: a run with the mock engine has no page
    /// to ask, and says so.)
    @MainActor func practiceWordsAreClear(_ ctx: E2EContext, _ app: AppState, _ w: NSWindow) async throws {
      guard let page = app.currentWorkspace?.primaryTab, page.isPlaygroundPractice, let handle = app.services.runtime.browser(for: page),
            let panel = cardPanel(w) else { return ctx.log("no practice page with a card over it to measure") }
      let script = "(function(){ var h = document.querySelector('h1'), p = document.querySelector('p'); if (!h || !p) return null; "
        + "var a = h.getBoundingClientRect(), b = p.getBoundingClientRect(); "
        + "return {top: a.top, bottom: b.bottom, left: Math.min(a.left, b.left), right: Math.max(a.right, b.right)}; })()"
      var measured: JSONValue?
      _ = await ctx.poll(timeout: 5) {
        measured = try? await ctx.js(handle, script)
        return measured?["bottom"].double != nil
      }
      guard let r = measured, let top = r["top"].double, let bottom = r["bottom"].double, let left = r["left"].double,
            let right = r["right"].double else { return ctx.log("the practice page's words can't be measured in this run (no page script)") }
      ctx.expect(bottom <= 120, "the practice page's words end within its top 120 pt", "they end at \(bottom)")
      let view = handle.view
      let words = view.convert(NSRect(x: left, y: view.isFlipped ? top : view.bounds.height - bottom, width: right - left, height: bottom - top), to: nil)
      // The card inside its panel: the panel has clear room round it.
      let room = HintPresenter.shownRoom
      let whole = w.convertFromScreen(panel.frame)
      let card = NSRect(x: whole.minX + room.left, y: whole.minY + room.bottom, width: whole.width - room.left - room.right,
                        height: whole.height - room.top - room.bottom)
      ctx.expect(!card.intersects(words), "the card doesn't lie over the page's words", "card \(card), words \(words)")
      ctx.log("practice page words \(words) (end \(Int(bottom)) pt down the page), card \(card)")
    }

    /// Triggers the Overview card anchored at All Workspaces, then waits its 1.5 s settle delay.
    @MainActor func bringOverviewCard(_ hints: HintSystem) {
      hints.send(.signal(.agentsHubOpened))
      hints.statOverrides = [.workspaces: 3]
      hints.flagOverrides = [.regularWorkspace]
      hints.send(.signal(.workspaceCreated))
      hints.advance(by: 2)
      hints.statOverrides = [:]
      hints.flagOverrides = []
    }

    /// Three pointer Dones, then the 1.5 s a hint waits after what set it off.
    @MainActor func bringDoneKeyHint(_ hints: HintSystem) {
      for _ in 0..<3 { hints.send(.signal(.doneByPointer)) }
      hints.advance(by: 2)
    }

    /// A right-click at `point` through the app's event queue, as a mouse gives it: the menu it opens (nil: none in
    /// 2 s) and its row titles; it closes once it has been on screen 0.4 s.
    @MainActor func rightClickMenu(_ ctx: E2EContext, at point: NSPoint, in w: NSWindow) async -> NSMenu? {
      let seen = TipMenuSeen()
      let beginObserver = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
        guard let menu = note.object as? NSMenu, menu.supermenu == nil else { return }
        nonisolated(unsafe) let tracked = menu
        // The menu tracks in its own loop: a timer in the common modes still fires there.
        RunLoop.main.add(Timer(timeInterval: 0.4, repeats: false) { _ in
          MainActor.assumeIsolated {
            seen.menu = tracked
            tracked.cancelTracking()
          }
        }, forMode: .common)
      }
      let endObserver = NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { note in
        guard let menu = note.object as? NSMenu, menu.supermenu == nil else { return }
        nonisolated(unsafe) let ended = menu
        MainActor.assumeIsolated {
          if seen.menu === ended { seen.ended = true }
        }
      }
      defer {
        NotificationCenter.default.removeObserver(beginObserver)
        NotificationCenter.default.removeObserver(endObserver)
      }
      SyntheticInput.mouse(.rightMouseDown, at: point, in: w, post: true)
      SyntheticInput.mouse(.rightMouseUp, at: point, in: w, post: true)
      _ = await ctx.poll(timeout: 2) { seen.menu != nil && seen.ended }
      return seen.menu
    }

    s.test("tips: the sidebar's nudges wait for the tour, not just Set Up, and show the moment it's over",
           timeout: 120, requires: [.shellDriver, .fixtures]) { ctx in
      let (_, w) = try await ctx.shell()
      let (app, hints) = try tips(ctx, used: 0)
      try DewSyncSuites.refusePrivateRun(ctx)
      try await E2EDew.resetMock(ctx)
      let backend = try E2EDew.backend(ctx)
      let sync = try ctx.unwrap(backend.sync, "cloud sync")
      let live = try ctx.unwrap(app.liveSync, "live sync")
      try await E2EDew.signIn(ctx, email: "tips-nudge@example.com")
      let savedAutoSync = sync.autoSync
      ctx.onCleanup {
        sync.setAutoSync(savedAutoSync, showNotification: false)
        EncryptionOffer.forgetNudge(live: live, defaults: app.defaults)
        app.encryptionNudgeChanged += 1
      }
      EncryptionOffer.forgetNudge(live: live, defaults: app.defaults)
      let card = { E2EViewFrames.frame("sidebar.encryptionNudge", in: w) }

      // The tour runs, as it does once Set Up is done; then the turn-on-encryption nudge is due.
      ctx.expect(hints.setupFinished(cohort: .fresh, tour: true), "the tour starts")
      try await wait(ctx, hints, "the tour runs") { hints.isTourRunning }
      try await E2EDew.mock(ctx, "POST", "/__mock/encrypted-sync-rollout", body: ["stage": "nudge"])
      sync.setAutoSync([.session], showNotification: false)
      try await ctx.waitUntil("the nudge is due", timeout: 30, poll: 0.3) {
        await live.syncNow()
        return live.encryption?.nudge == true
      }
      _ = await ctx.poll(timeout: 0.8) { app.showsEncryptionNudge || card() != nil }
      ctx.expect(!app.showsEncryptionNudge && card() == nil, "no nudge while the tour runs")

      // Tips off silences the tour: it shows nothing, so it holds nothing back. Back on, it holds the nudge again.
      app.setBoolPreference(.enableNudges, false)
      try await ctx.waitUntil("the nudge, with Tips off", timeout: 5) { app.showsEncryptionNudge && card() != nil }
      app.setBoolPreference(.enableNudges, true)
      try await ctx.waitUntil("held again with Tips on", timeout: 5) { !app.showsEncryptionNudge && card() == nil }

      // The tour is over: the nudge shows at once, with no relaunch.
      hints.send(.tourSkip)
      try await ctx.waitUntil("the nudge, once the tour is over", timeout: 5) {
        !hints.isTourRunning && app.showsEncryptionNudge && card() != nil
      }
    }

    // An extension's own page (its `tabs.create`) and "From folders on your Mac" wait while the tour after Set Up runs:
    // under its cards they were the first pages seen. Once it's over they come at once, the folder page in front.
    s.test("tips: what extensions open by themselves and From folders on your Mac wait for the tour after Set Up, then come with the folder page in front",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let (app, hints) = try tips(ctx, used: 0)
      let pages = try ctx.unwrap(app.services.extensionPagesAfterTour, "extension pages after the tour")
      let extensions = try ctx.unwrap(app.commandSystem?.extensions, "extensions system")
      let probe = try await ctx.probeExtension()
      let a = try await ctx.workspace(d, "Extension pages wait", tree: [("page", [])], urls: [try ctx.fixture("/tab", ["n": "waits"])])
      await d.e2eSelectWorkspace(id: a.ws)
      try await ctx.clickRow(d, w, a["page"])
      let b = try await ctx.readyBrowser(d, w, a["page"])
      _ = try await ctx.waitForJS(b, "document.documentElement.getAttribute('data-dewprobe') === 'cs-ran'", timeout: 15)

      // An import found an extension from a folder, not in Dew: its page opens by itself after Set Up.
      let recordBefore = extensions.unpackedRecord
      let defaults = app.services.defaults
      ctx.onCleanup {
        defaults.removeObject(forKey: ExtensionPagesAfterTour.armedKey)
        defaults.removeObject(forKey: ExtensionPagesAfterTour.savedKey)
        app.runtime.closeHeldChromeMadeTabs { _ in true }
        extensions.unpackedRecord = recordBefore
        extensions.unpackedStore.save(recordBefore)
        extensions.unpackedOffer = nil
        for tab in app.commandSystem?.env.context.tabs ?? [] where DewPage.page(tab.url) == .unpackedExtensions {
          app.commandSystem?.env.context.closeTab(tab.id, source: .app, stackUndo: false, userInitiated: false, canUndo: false)
        }
      }
      extensions.unpackedRecord = UnpackedExtensionsRecord(entries: [.init(
        id: String(repeating: "f", count: 32), name: "Fixture Dev Tool", folder: "/nonexistent/fixture-dev-tool", browser: "Arc",
        manifest: nil, isEnabled: true, icon: nil)])
      extensions.unpackedOffer = nil
      @MainActor func folderPageTabs() -> [BrowserTab] {
        app.library.workspaces.flatMap(\.tabs).filter { DewPage.page($0.url) == .unpackedExtensions }
      }

      // Set Up shows, then ends with the tour to come; the tour starts.
      pages.setupStarted()
      pages.setupEnded(tourComes: true)
      ctx.expect(hints.setupFinished(cohort: .fresh, tour: true), "the tour starts")
      pages.tourStartAnswered()
      try await wait(ctx, hints, "the tour runs") { hints.isTourRunning }
      ctx.expect(folderPageTabs().isEmpty, "no folder page as Set Up ends with a tour to come")

      // A pop-up window it opens by itself (an unlock or passkey confirmation, a sign-in) never waits: the person is in
      // the middle of something.
      let windowURL = try ctx.fixture("/popup/child.html", ["via": "chrome-windows-create"])
      _ = try await ctx.js(b, "(window.postMessage({type: 'dewprobe-request', what: 'open-window', url: '\(windowURL.absoluteString)'}, '*'), true)")
      try await ctx.waitUntil("the extension's pop-up window shows during the tour", timeout: 15) { d.e2ePresentedPopupTabID() != nil }
      ctx.expect(app.runtime.heldChromeMadeTabs.isEmpty, "not held")
      ctx.expect(hints.isTourRunning, "the tour still runs")
      ctx.capture(w, "extension-pages-popup-window-tour-running")
      _ = try await ctx.js(b, "(window.postMessage({type: 'dewprobe-request', what: 'close-window'}, '*'), true)")
      try await ctx.waitUntil("its window closed", timeout: 10) { d.e2ePresentedPopupTabID() == nil }

      // The extension opens a page by itself: it waits, alive, not a page.
      @MainActor func openByItself(_ n: String) async throws -> URL {
        let url = try ctx.fixture("/tab", ["n": n])
        let before = app.runtime.heldChromeMadeTabs.count
        _ = try await ctx.js(b, "(window.postMessage({type: 'dewprobe-request', what: 'open-tab', url: '\(url.absoluteString)'}, '*'), true)")
        try await ctx.waitUntil("the extension's page waits", timeout: 15) { app.runtime.heldChromeMadeTabs.count > before }
        return url
      }
      @MainActor func isPage(_ url: URL) -> Bool { app.library.workspaces.flatMap(\.tabs).contains { $0.url == url } }
      let target = try await openByItself("extension-welcome")
      let opener = app.runtime.heldChromeMadeTabs.last?.browser.extensionOpener
      if opener?.isTagged == true {
        // Chromium's tag (patch 0060): the probe's, and no click asked for it.
        ctx.expectEqual(opener?.extensionID, probe.id, "Chromium says which extension opened it")
        ctx.expect(opener?.byClick == false, "and that no click asked for it")
      } else {
        ctx.expect(opener == nil, "no tag and no import: nothing says whose it is")
      }
      _ = await ctx.poll(timeout: 0.8) { isPage(target) || !folderPageTabs().isEmpty }
      ctx.expect(!isPage(target), "not a page while the tour runs")
      ctx.expect(folderPageTabs().isEmpty, "no folder page while the tour runs")
      let front = app.mainPaneTab
      ctx.expect(front?.url != target && front?.dewPage != .unpackedExtensions,
                 "neither the waiting page nor the folder page in front while the tour runs")
      ctx.expect(pages.savedPages.contains { $0.url == target }, "its address kept, for a quit")
      ctx.capture(w, "extension-pages-held-tour-running")

      var later: URL?
      if opener?.isTagged == true {
        // The person clicks the extension's button (pinned in the top bar): its waiting page comes instead of its
        // pop-up, in front, though the tour runs. The next click opens the pop-up.
        let wsID = try ctx.unwrap(UUID(uuidString: a.ws), "workspace id")
        extensions.model.setPinned(probe.id, in: wsID, pinned: true)
        ctx.onCleanup { extensions.model.setPinned(probe.id, in: wsID, pinned: false) }
        @MainActor func clickButton() async throws {
          let id = "extension.pinned.\(a.ws).\(probe.id)"
          try await ctx.waitUntil("the extension's button in the top bar", timeout: 5) { E2EViewFrames.frame(id, in: w) != nil }
          let button = try ctx.unwrap(E2EViewFrames.frame(id, in: w), "the extension's button")
          await E2EInput.click(at: NSPoint(x: button.midX, y: button.midY), in: w)
        }
        try await clickButton()
        try await ctx.waitUntil("the extension's page comes in front once the person clicks its button", timeout: 5) {
          app.mainPaneTab?.url == target
        }
        _ = await ctx.poll(timeout: 1) { extensions.popup != nil || app.mainPaneTab?.url != target }
        ctx.expect(extensions.popup == nil, "no pop-up on that click")
        ctx.expect(app.mainPaneTab?.url == target, "and the page stays in front")
        ctx.expect(app.runtime.heldChromeMadeTabs.isEmpty, "nothing of it waits")
        ctx.expect(hints.isTourRunning, "the tour still runs")
        ctx.capture(w, "extension-pages-button-brings-held-page")
        try await clickButton()
        try await ctx.waitUntil("the next click opens its pop-up", timeout: 10) { extensions.popup?.extensionID == probe.id }
        extensions.closePopup()
        // In use now: what it opens by itself later, with no click, comes at once for the rest of the tour.
        let url = try ctx.fixture("/tab", ["n": "extension-welcome-2"])
        _ = try await ctx.js(b, "(window.postMessage({type: 'dewprobe-request', what: 'open-tab', url: '\(url.absoluteString)'}, '*'), true)")
        try await ctx.waitUntil("a later page from the opened extension comes at once", timeout: 10) { isPage(url) }
        ctx.expect(app.runtime.heldChromeMadeTabs.isEmpty, "nothing of it waits")
        ctx.expect(hints.isTourRunning, "the tour still runs")
        later = url
      } else {
        // No tag (an engine before patch 0060): a page that comes within 3 s of the person opening an extension is
        // their click's, and comes at once; the earlier one, whose extension nothing says, waits for the tour.
        extensions.togglePopup(probe.id)
        let clicked = try ctx.fixture("/tab", ["n": "extension-clicked"])
        _ = try await ctx.js(b, "(window.postMessage({type: 'dewprobe-request', what: 'open-tab', url: '\(clicked.absoluteString)'}, '*'), true)")
        try await ctx.waitUntil("a page right after the person opened the extension comes at once", timeout: 10) { isPage(clicked) }
        ctx.expect(!isPage(target), "the earlier one still waits")
        extensions.closePopup()
        _ = await ctx.poll(timeout: 0.8) { isPage(target) || !folderPageTabs().isEmpty }
        ctx.expect(!isPage(target), "and still waits while the tour runs")
        ctx.expect(folderPageTabs().isEmpty, "no folder page while the tour runs")
      }

      // The tour is over: the extension's page comes behind, the folder page in front, at once.
      hints.send(.tourSkip)
      try await ctx.waitUntil("the folder page in front once the tour is over", timeout: 10) {
        !hints.isTourRunning && app.currentWorkspace?.primaryTab?.dewPage == .unpackedExtensions
      }
      try await ctx.waitUntil("the extension's page is a page", timeout: 5) { isPage(target) }
      if let later { ctx.expect(app.library.workspaces.flatMap(\.tabs).filter { $0.url == later }.count == 1, "the later page once") }
      ctx.expect(app.runtime.heldChromeMadeTabs.isEmpty, "nothing waits any more")
      ctx.expect(extensions.unpackedRecord.openedAfterSetup, "the folder page remembered as opened")
      ctx.expect(!pages.isArmed && pages.savedPages.isEmpty, "nothing kept for later")
      _ = try await ctx.visibleControl("unpacked.list", in: w, "the folder page's rows", timeout: 5)
      try await self.windowAtRest(ctx, "unpacked list settled", in: w)
      ctx.capture(w, "extension-pages-tour-over-folder-page-in-front")
    }

    // The ✓ on three rows (real hover and clicks) brings "Mark pages done faster" as a sidebar footer strip with
    // the Done key; the window's keyboard focus is what it was, and clicking its ✓ counts as "Got it!".
    s.test("tips: three ✓ clicks bring the Done key's hint in the sidebar footer, the keyboard stays where it was, ✓ retires it",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let (app, hints) = try tips(ctx)
      let t = try await ctx.workspace(d, "Tips done", tree: [("a", []), ("b", []), ("c", []), ("d", []), ("e", [])])
      try await ctx.clickRow(d, w, t["e"])
      try await ctx.waitUntil("page e in front", timeout: 3) { d.e2eActiveTabID() == t["e"] }
      try await self.windowAtRest(ctx, "page e settled", in: w)
      // The page takes the keyboard once it's shown, up to 100 ms after the click and later still while it loads.
      _ = await ctx.poll(timeout: 3) {
        guard let page = d.e2eBrowser(tabID: t["e"])?.view else { return false }
        return (w.firstResponder as? NSView)?.isDescendant(of: page) == true
      }
      let responder = w.firstResponder

      for name in ["a", "b", "c"] {
        let id = t[name]
        let row = try ctx.unwrap(await ctx.rowFrame(d, id), "row \(name)")
        await E2EInput.hover(to: NSPoint(x: row.midX, y: row.midY), in: w)
        try await ctx.waitUntil("the ✓ of \(name) shows", timeout: 3) { E2EViewFrames.frame("tabRow.done.\(id)", in: w) != nil }
        let done = try ctx.unwrap(E2EViewFrames.frame("tabRow.done.\(id)", in: w), "✓ of \(name)")
        await E2EInput.click(at: NSPoint(x: done.midX, y: done.midY), in: w)
        try await ctx.waitUntil("\(name) marked done", timeout: 3) { app.library.tab(withID: UUID(uuidString: id)!) == nil }
      }
      ctx.expectEqual(hints.ledger.sessionCounts["doneByPointer"], 3, "three ✓ clicks counted, one each")
      ctx.expect(hints.openChances.contains(.doneKey), "a chance for the Done key's hint", "\(hints.openChances)")
      ctx.expect(footerTip(hints) == nil, "nothing shows at once: a hint waits a moment after what set it off")

      hints.advance(by: 2)
      let tip = try ctx.unwrap(footerTip(hints), "the sidebar footer tip (busy: \(HintText.names(of: hints.busyNow())))")
      ctx.expectEqual(tip.title, "Mark pages done faster", "the Done key's title")
      ctx.expectEqual(tip.keys, app.keycaps(.doneMainPage), "with the Done key as it is in this mode")
      ctx.expect(hints.card == nil, "a compact hint is a sidebar footer strip, not an anchored panel card")
      ctx.expectEqual(hints.ledger.records["done-key"]?.shows, 1, "counted as shown")
      ctx.expect(w.firstResponder === responder, "the keyboard's first responder is unchanged",
                 "\(String(describing: responder)) → \(String(describing: w.firstResponder))")
      try await ctx.waitUntil("the footer tip and its ✓ button are on screen", timeout: 3) {
        E2EViewFrames.frame("sidebar.tipCard", in: w) != nil && E2EViewFrames.frame("hint.card.gotIt", in: w) != nil
      }
      ctx.capture(w, "tips-done-key-footer")

      hints.advance(by: 3)
      let close = try ctx.unwrap(E2EViewFrames.frame("hint.card.gotIt", in: w), "the footer tip's ✓")
      await E2EInput.click(at: NSPoint(x: close.midX, y: close.midY), in: w)
      try await wait(ctx, hints, "the ✓ took the hint away", timeout: 3) { hints.footerCard == nil }
      ctx.expectEqual(hints.ledger.records["done-key"]?.retired, .gotIt, "the ✓ is \"Got it!\": retired")
      ctx.expect(w.firstResponder === responder, "and the first responder still is what it was")
      bringDoneKeyHint(hints)
      ctx.expect(hints.footerCard == nil && hints.openChances.isEmpty, "a retired hint doesn't come back")
    }

    // A tip never times out: untouched it stays; its moment passing (here the sidebar hiding)
    // hides it without retiring it, for two hours; "Hide tip" takes one down as "Got it!"; doing what it teaches
    // retires it without it ever showing.
    s.test("tips: a compact hint stays untouched, its moment passing hides it for two hours, Hide tip is Got it, doing the thing retires it",
           requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let (app, hints) = try tips(ctx)
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      await E2EInput.hover(to: NSPoint(x: w.frame.width / 2, y: w.frame.height / 2), in: w)
      ctx.expect(env.row(.hideTip)?.disabled == true, "Hide tip has nothing to hide yet")
      try await wait(ctx, hints, "nothing holds a hint back") { hints.busyNow().isEmpty }

      bringDoneKeyHint(hints)
      let token = try ctx.unwrap(hints.footerCard?.token, "the sidebar footer tip (busy: \(HintText.names(of: hints.busyNow())))")
      ctx.expect(env.row(.hideTip)?.disabled == false, "Hide tip is offered while a hint shows")
      hints.advance(by: 5 * 60, using: true)
      ctx.expect(hints.footerCard?.token == token, "still there after five minutes untouched")
      // Its moment passes: the sidebar hides.
      let floating = app.layout.leftPanelFloatingEnabled
      app.layout.showLeftPanel = false
      ctx.onCleanup { app.setLeftPanel(showing: true, floating: floating) }
      try await wait(ctx, hints, "the sidebar hiding hid it", timeout: 3) { hints.footerCard == nil }
      ctx.expect(hints.ledger.records["done-key"]?.retired == nil, "not retired: it may come back")
      let held = hints.ledger.records["done-key"]?.notBefore.map { $0.timeIntervalSince(hints.now) } ?? 0
      ctx.expect(abs(held - 2 * 3600) < 60, "back no sooner than two hours", "\(Int(held)) s")
      app.layout.showLeftPanel = true

      // Another profile-fresh start: Hide tip.
      hints.startOverForTests()
      hints.advance(by: 31 * 60, using: true)
      bringDoneKeyHint(hints)
      ctx.expect(hints.footerCard != nil, "the hint shows again on a fresh start")
      hints.advance(by: 2)
      env.run(.hideTip)
      ctx.expect(hints.footerCard == nil, "Hide tip took it down")
      ctx.expectEqual(hints.ledger.records["done-key"]?.retired, .gotIt, "as its Got it!")

      // Doing it: two Dones by key retire the hint though it never showed.
      hints.startOverForTests()
      hints.send(.signal(.doneByKey))
      hints.send(.signal(.doneByKey))
      ctx.expectEqual(hints.ledger.records["done-key"]?.retired, .mastered, "learned by doing")
    }

    // The Folder card points at one of the 3+ pages of a site whose row is on screen; with none on screen it has nothing
    // to point at, also in a run with the test harness (only the tips gallery's staged Folder card falls back to the
    // page in front).
    s.test("tips: the Folder card points at a row of the repeated site on screen, and at nothing with none on screen",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let (app, hints) = try tips(ctx)
      let pages = try (1...3).map { try ctx.fixture("/tab", ["n": "folder-\($0)"]) }
      let t = try await ctx.workspace(d, "Tips folder target", tree: [("1", []), ("2", []), ("3", [])], urls: pages)
      let ids = Set(t.order.compactMap(UUID.init(uuidString:)))
      // A page in front, one of the site's: what the card had fallen back to.
      try await ctx.clickRow(d, w, t.order[0])
      try await ctx.waitUntil("a page in front", timeout: 3) { app.currentWorkspace?.primaryTab.map { ids.contains($0.id) } == true }
      @MainActor func target() -> UUID? {
        _ = hints.contextNow()
        return HintAnchors.targets[w.windowNumber]?[.folderTarget]
      }
      try await ctx.waitUntil("the rows are on screen", timeout: 3) { ids.allSatisfy { HintAnchors.pageRowFrame($0, in: w) != nil } }
      ctx.expect(target().map(ids.contains) == true, "with the site's rows on screen, one of them", "\(target().map { "\($0)" } ?? "none")")
      let floating = app.layout.leftPanelFloatingEnabled
      app.layout.showLeftPanel = false
      ctx.onCleanup { app.setLeftPanel(showing: true, floating: floating) }
      try await ctx.waitUntil("none of the rows on screen", timeout: 3) { ids.allSatisfy { HintAnchors.pageRowFrame($0, in: w) == nil } }
      ctx.expect(target() == nil, "with none on screen, nothing (not the page in front)", "\(target().map { "\($0)" } ?? "none")")
    }

    // Lazy Search open, or a field being typed in: the hint waits; it shows once the moment is quiet again. The
    // sidebar's footer strip covers nothing, so once up it stays through typing, and gives way
    // to Lazy Search as a card does.
    s.test("tips: a modal or typing holds a hint back, and the sidebar strip stays through typing but not Lazy Search",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let (app, hints) = try tips(ctx)
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      let t = try await ctx.workspace(d, "Tips quiet", tree: [("a", []), ("b", [])])

      try await ctx.step("a modal") {
        env.presentLazySearch()
        try await ctx.waitUntil("Lazy Search open", timeout: 3) { env.modals.modal != nil }
        ctx.expect(hints.busyNow().contains(.modal), "Lazy Search is a quiet moment", HintText.names(of: hints.busyNow()).joined(separator: ","))
        bringDoneKeyHint(hints)
        ctx.expect(hints.footerCard == nil, "no hint over Lazy Search")
        ctx.expectEqual(hints.waitingHint, .doneKey, "it waits")
        env.modals.dismiss()
        try await ctx.waitUntil("Lazy Search closed", timeout: 3) { env.modals.modal == nil }
        _ = await ctx.poll(timeout: 1) { !hints.busyNow().contains(.modal) && !(w.firstResponder is NSTextView) }
        try await self.windowAtRest(ctx, "focus hand-back after modal", in: w)
        hints.advance(by: 6)
        ctx.expect(hints.footerCard != nil, "it shows once Lazy Search is gone", HintText.names(of: hints.busyNow()).joined(separator: ","))
      }

      try await ctx.step("typing leaves it up") {
        let shown = hints.ledger.records["done-key"]?.shows
        ctx.expectEqual(shown, 1, "shown once")
        let token = hints.footerCard?.token
        // A row's rename field takes the keyboard, and a letter is typed into it.
        app.sidebar.renamingTabID = UUID(uuidString: t["a"])
        try await ctx.waitUntil("the rename field has the keyboard", timeout: 3) { w.firstResponder is NSTextView }
        ctx.expect(hints.busyNow().contains(.typing), "a field with the keyboard is typing")
        await E2EInput.press("x", in: w)
        _ = await ctx.poll(timeout: 0.5) { hints.footerCard?.token != token }
        hints.send(.contextChanged)
        ctx.expect(hints.footerCard?.token == token && token != nil, "the strip is still up")
        ctx.expectEqual(hints.ledger.stats.outcomes["done-key"]?["withdrawn"] ?? 0, 0, "not taken down")
        app.sidebar.renamingTabID = nil
        w.makeFirstResponder(nil)
      }

      try await ctx.step("Lazy Search takes the strip down") {
        ctx.expect(hints.footerCard != nil, "the strip is up")
        env.presentLazySearch()
        try await ctx.waitUntil("Lazy Search open", timeout: 3) { env.modals.modal != nil }
        // Nothing sent by hand: the quiet watch sees the modal and takes the strip down.
        try await wait(ctx, hints, "the strip gives way to Lazy Search", timeout: 3) { hints.footerCard == nil }
        ctx.expect(hints.ledger.records["done-key"]?.retired == nil, "hidden, not retired")
        env.modals.dismiss()
        try await ctx.waitUntil("Lazy Search closed", timeout: 3) { env.modals.modal == nil }
      }

      try await ctx.step("typing holds one back") {
        hints.startOverForTests()
        hints.advance(by: 31 * 60, using: true)
        app.sidebar.renamingTabID = UUID(uuidString: t["b"])
        try await ctx.waitUntil("the rename field has the keyboard", timeout: 3) { w.firstResponder is NSTextView }
        bringDoneKeyHint(hints)
        ctx.expect(hints.footerCard == nil, "no hint while a field is typed in")
        app.sidebar.renamingTabID = nil
        w.makeFirstResponder(nil)
        try await ctx.waitUntil("the field let go", timeout: 3) { !(w.firstResponder is NSTextView) }
        hints.advance(by: 6)
        ctx.expect(hints.footerCard != nil, "it shows once the typing is over", HintText.names(of: hints.busyNow()).joined(separator: ","))
      }
    }

    // Settings › "Tips and shortcut hints" off: no hint, a hint that's up goes at once, and what the person does is
    // still learned. The switch writes Tips and, as its opposite, the slower-tooltips setting.
    s.test("tips: with Tips off nothing shows and a hint that's up goes, but doing things is still learned",
           requires: [.shellDriver]) { ctx in
      _ = try await ctx.shell()
      let (app, hints) = try tips(ctx)
      bringDoneKeyHint(hints)
      _ = try ctx.unwrap(hints.footerCard, "a hint is up")
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      // "Fewer hints" was on: the Tips switch (the Disable tips command writes the same) leaves it as it was.
      app.setBoolPreference(.reduceHints, true)
      env.run(.toggleNudges)
      ctx.expect(!app.preferences.enableNudges, "Disable tips turns Tips off")
      ctx.expect(app.preferences.reduceHints, "and leaves \"fewer hints\" as it was")
      ctx.expect(hints.footerCard == nil, "the hint went with the switch")

      hints.startOverForTests()
      hints.advance(by: 31 * 60, using: true)
      bringDoneKeyHint(hints)
      hints.advance(by: 30)
      ctx.expect(hints.footerCard == nil && hints.openChances.isEmpty && hints.waitingHint == nil, "nothing shows or waits with Tips off")
      ctx.expectEqual(hints.ledger.totals["doneByPointer"], 3, "but it's counted")
      hints.send(.signal(.doneByKey))
      hints.send(.signal(.doneByKey))
      ctx.expectEqual(hints.ledger.records["done-key"]?.retired, .mastered, "and what the person does is still learned")
      // Restart walkthrough still works with Tips off (Help's is the person asking).
      env.run(.toggleNudges)
      ctx.expect(app.preferences.enableNudges, "and back on")
      ctx.expect(app.preferences.reduceHints, "\"fewer hints\" still as it was after the round trip")
      app.setBoolPreference(.reduceHints, false)
    }

    // Reset tips (the command, and Settings'): what was learned and shown starts over, with a toast; nothing pops up
    // at once.
    s.test("tips: Reset tips starts over with a toast and shows nothing at once", requires: [.shellDriver]) { ctx in
      _ = try await ctx.shell()
      let (app, hints) = try tips(ctx)
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      bringDoneKeyHint(hints)
      hints.advance(by: 3)
      hints.endVisible(.gotIt)
      ctx.expectEqual(hints.ledger.records["done-key"]?.retired, .gotIt, "retired before the reset")

      env.run(.resetNudges)
      ctx.expect(app.toasts.toasts.contains { $0.title == "Tips will show again" }, "the toast says so",
                 app.toasts.toasts.map(\.title).joined(separator: " | "))
      ctx.expect(hints.ledger.records.isEmpty && hints.ledger.totals.isEmpty, "what was learned and shown is forgotten")
      ctx.expectEqual(hints.ledger.impressions.count, 1, "the pacing stays")
      bringDoneKeyHint(hints)
      ctx.expect(hints.footerCard == nil, "nothing pops up right after a reset (two hours of use between hints)")
      ctx.expectEqual(hints.openChances, [.doneKey], "but the hint is live again")
    }

    // A card hint: creating a third workspace brings "See every workspace" as a unified card in its panel beside the
    // All workspaces button, in the window with the keyboard, which keeps the keyboard. Clicking its ✓ retires it, and
    // doing what it teaches while it's up plays its ✓ and takes it home.
    s.test("tips: a card hint shows in its panel beside its control, Got it answers from the card, and a mastered card goes home",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (_, w) = try await ctx.shell()
      let (app, hints) = try tips(ctx, keepOverview: true)
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      let key = NSApp.keyWindow, responder = w.firstResponder
      bringOverviewCard(hints)
      let card = try ctx.unwrap(hints.card, "the card's model (busy: \(HintText.names(of: hints.busyNow())) \(hints.state()["typing"] ?? ""), "
        + "first responder: \(w.firstResponder.map { String(describing: type(of: $0)) } ?? "none"), anchors: \(hints.contextNow().visibleAnchors))")
      ctx.expectEqual(card.hint, .overview, "overview")
      ctx.expectEqual(card.title, "See every workspace", "its title")
      ctx.expectEqual(card.anchor, .allWorkspacesButton, "beside the All workspaces button")
      ctx.expectEqual(card.windowNumber, w.windowNumber, "in the main window with the keyboard")
      ctx.expectEqual(card.keys, app.keycaps(.showAllWorkspaces), "its keys as they are now")
      ctx.expect(!card.body.contains("{keys}") && !card.bodyParts.isEmpty, "the body is cut around its keycaps", card.body)
      ctx.expect(hints.footerCard == nil, "an anchored card isn't a footer strip")

      try await ctx.step("the card is in its panel beside the All workspaces button, and the keyboard stays where it was") {
        try await wait(ctx, hints, "the card UI shows it") { hints.isCardOnScreen && onCard(w, "hint.card.gotIt") != nil }
        ctx.expectEqual(hints.ledger.records["overview"]?.shows, 1, "counted once it's on screen")
        let panel = try ctx.unwrap(cardPanel(w), "the card's panel")
        ctx.expect(panel.parent === w, "the panel is the main window's child")
        ctx.expect(!panel.canBecomeKey && !panel.canBecomeMain && !panel.isKeyWindow, "a panel that can't take the keyboard")
        ctx.expect(NSApp.keyWindow === key, "the key window is the one it was", "\(String(describing: NSApp.keyWindow))")
        ctx.expect(w.firstResponder === responder, "and so is its first responder", "\(String(describing: w.firstResponder))")
        ctx.capture(w, "tips card window")
      }

      try await ctx.step("Got it!, clicked on the card, retires it") {
        try await clickOnCard(ctx, hints, w, "hint.card.gotIt")
        try await wait(ctx, hints, "the card is answered") { hints.card == nil }
        ctx.expectEqual(hints.lastCardEnding?.ending, .gotIt, "as Got it!")
        ctx.expectEqual(hints.ledger.records["overview"]?.retired, .gotIt, "retired")
        ctx.expect(NSApp.keyWindow === key && w.firstResponder === responder, "the click moved no keyboard focus")
        try await ctx.waitUntil("the card's panel leaves", timeout: 3) { cardPanel(w) == nil }
      }

      try await ctx.step("doing what it teaches while it's up: the card goes home") {
        hints.startOverForTests()
        hints.advance(by: 31 * 60, using: true)
        bringOverviewCard(hints)
        try await wait(ctx, hints, "the card again") { hints.isCardOnScreen && cardPanel(w) != nil }
        try await cardAtRest(ctx, w, "overview card settled")
        let panel = try ctx.unwrap(cardPanel(w), "the card's panel")
        let view = try ctx.unwrap(panel.contentView as? HintHostingView, "the panel's view")
        let middle = NSPoint(x: panel.frame.width / 2, y: panel.frame.height / 2)
        ctx.expect(view.isOnCard(middle), "a press on the shown card is the card's")
        hints.send(.command(.showAllWorkspaces, via: .other))
        ctx.expect(hints.card?.mastered == true, "done while it's up: mastered")
        ctx.expectEqual(hints.ledger.records["overview"]?.retired, .mastered, "retired as learned")
        _ = await ctx.poll(timeout: 0.3) { cardPanel(w) == nil }
        ctx.expect(cardPanel(w) != nil, "the card is still there, playing its ✓")
        ctx.expect(!view.isOnCard(middle), "on its way out it takes no press: each is handed on to the window")
        try await ctx.waitUntil("then it goes home and the model is dropped", timeout: 4) { hints.card == nil && cardPanel(w) == nil }
        ctx.expect(hints.lastCardEnding == nil, "nobody answered it: nothing is told of one")
        ctx.expect(NSApp.keyWindow === key && w.firstResponder === responder, "the keyboard is where it was all along")
      }

      try await ctx.step("mastered, then Lazy Search opens during its ✓: the card goes at once, not over the modal") {
        hints.startOverForTests()
        hints.advance(by: 31 * 60, using: true)
        bringOverviewCard(hints)
        try await wait(ctx, hints, "the card again") { hints.isCardOnScreen && cardPanel(w) != nil }
        try await cardAtRest(ctx, w, "overview card settled again")
        hints.send(.command(.showAllWorkspaces, via: .other))
        ctx.expect(hints.card?.mastered == true && cardPanel(w) != nil, "mastered, its ✓ showing")
        let began = ProcessInfo.processInfo.systemUptime
        env.presentLazySearch()
        // (Its own way home takes a second: 0.7 s of ✓, then 0.3 s back to its control.)
        try await ctx.waitUntil("the card is gone", timeout: 0.6) { hints.card == nil && cardPanel(w) == nil }
        ctx.log("gone \(Int((ProcessInfo.processInfo.systemUptime - began) * 1000)) ms after Lazy Search was asked for")
        ctx.expectEqual(hints.ledger.records["overview"]?.retired, .mastered, "still learned")
        env.modals.dismiss()
        try await ctx.waitUntil("Lazy Search closed", timeout: 3) { env.modals.modal == nil }
        try await self.windowAtRest(ctx, "focus hand-back after modal", in: w)
        if w.firstResponder is NSTextView { w.makeFirstResponder(nil) }
      }
    }

    // The card that says where the workspaces went, for a profile set up before they moved: the walkthrough's large card
    // beside the sidebar, its circle round the whole bottom bar and its arrow to it. Kept in light and dark, and with the
    // box hidden (its words name the workspace's name then).
    s.test("tips: after the update a card circles the bottom bar, where the workspaces are now, and Got it or opening the list ends it",
           timeout: 180, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let (app, hints) = try tips(ctx, used: 0)
      let saved = app.preferences.colorScheme, classic = app.preferences.classicSidebar, appearance = NSApp.appearance
      let side = app.sidebarPlacement
      ctx.onCleanup {
        app.sidebarPlacement = side
        app.preferences.colorScheme = saved
        NSApp.appearance = appearance
        app.updatePalette()
        app.setBoolPreference(.classicSidebar, classic)
        if app.workspaceRow.isPinned { app.workspaceRow.dismiss() }
      }
      app.setBoolPreference(.classicSidebar, false)
      for name in ["Trip", "Studio", "Reading"] {
        _ = try await ctx.workspace(d, name, tree: [("page \(name)", [])], urls: [try ctx.fixture("/tab", ["n": name])])
      }
      try await ctx.waitUntil("the bottom bar shows the workspaces") { HintAnchors.visibleFrame(.workspaceBar, in: w) != nil && app.workspaceRow.opensFromCorner }

      // Set up with the workspaces in the bottom bar already (every one of them made now): nothing moved, so no card.
      hints.startOverForTests(before: true)
      hints.advance(by: 6 * 60, using: true)
      hints.advance(by: 2)
      _ = await ctx.poll(timeout: 1.2) { hints.card != nil || cardPanel(w) != nil }
      ctx.expect(hints.card == nil && cardPanel(w) == nil, "no card for someone who never knew the old place")
      let old = try ctx.unwrap(app.library.workspaces.first { !$0.isPrivate && !$0.isBuiltIn }, "a workspace")
      let made = old.createdAt
      ctx.onCleanup { old.createdAt = made }
      old.createdAt = HintCatalog.bottomBarArrived.addingTimeInterval(-86_400)

      /// As an update leaves it: set up before, five minutes of use (the quiet after the tour), then the settle.
      @MainActor func bring() async throws {
        if w.firstResponder is NSTextView { w.makeFirstResponder(nil) }
        hints.startOverForTests(before: true)
        // (A card still up from the last round goes first: a new one starts from its own number again.)
        try await ctx.waitUntil("no card is up", timeout: 3) { cardPanel(w) == nil }
        hints.advance(by: 6 * 60, using: true)
        hints.advance(by: 2)
        try await wait(ctx, hints, "the card is up") { hints.card?.hint == .workspacesMoved && hints.isCardOnScreen && onCard(w, "hint.card.gotIt") != nil }
        try await cardAtRest(ctx, w, "workspaces-moved card settled", withConnector: true)
      }

      for (placed, scheme) in [(SidebarPlacement.left, ColorSchemeSetting.light), (.left, .dark), (.right, .light), (.right, .dark)] {
        let name = "\(placed.rawValue), \(scheme.rawValue)"
        NSApp.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        app.preferences.colorScheme = scheme
        app.updatePalette()
        app.sidebarPlacement = placed
        try await self.waitAppearance(ctx, in: w, dark: scheme == .dark)
        try await self.windowAtRest(ctx, "\(name): layout settled", in: w)
        try await bring()
        let bar = try ctx.unwrap(HintAnchors.visibleFrame(.workspaceBar, in: w), "\(name): the bottom bar")
        let placement = try ctx.unwrap(HintPresenter.lastShown?.placement, "\(name): the card's place")
        let ring = try ctx.unwrap(placement.target, "\(name): its circle")
        ctx.expect(abs(ring.width - bar.width) <= 8 && abs(ring.midX - bar.midX) <= 1, "\(name): the circle is round the whole bar",
                   "circle \(ring), bar \(bar)")
        // As it's drawn: it holds both ends of the bar, by either edge of the window.
        let circle = HandCircle(around: ring, within: try ctx.unwrap(w.contentView, "the window's content").bounds)
        let (from, to) = (circle.center.x - circle.halfWidth(right: false), circle.center.x + circle.halfWidth(right: true))
        ctx.expect(from <= bar.minX && to >= bar.maxX, "\(name): the drawn circle holds the whole bar", "circle \(from) to \(to), bar \(bar)")
        let line = try ctx.unwrap(placement.line, "\(name): an arrow from the card to it")
        ctx.expect(placement.plate == nil, "\(name): no tint under the bar")
        // The card is over the page and the arrow comes in from there, whichever side the sidebar is on.
        let onRight = placed == .right
        ctx.expect(onRight ? placement.card.maxX < ring.minX : placement.card.minX > ring.maxX, "\(name): the card is on the page's side",
                   "card \(placement.card), circle \(ring)")
        ctx.expect(abs(line.end.x - (onRight ? ring.minX : ring.maxX)) <= 1, "\(name): the arrow meets the circle there", "\(line)")
        let width = w.contentView?.bounds.width ?? 0
        ctx.expect(placement.card.minX >= 0 && placement.card.maxX <= width, "\(name): the card is inside the window", "\(placement.card)")
        keepWithCard(ctx, w, "moved-\(placed.rawValue)-\(scheme.rawValue)")
      }
      let words = try ctx.unwrap(hints.card, "the card").bodyParts
      ctx.expect(words.contains(.icon("box")), "the words show the box's own icon", cardWords(words))
      ctx.expect(HintText.spoken(words).contains("Click the Workspaces icon to see them all."), "and VoiceOver hears its name", HintText.spoken(words))
      try await clickOnCard(ctx, hints, w, "hint.card.gotIt")
      try await wait(ctx, hints, "Got it takes it down") { hints.card == nil && cardPanel(w) == nil }
      ctx.expectEqual(hints.ledger.records["workspaces-moved"]?.retired, .gotIt, "for good")

      try await bring()
      let box = try await ctx.visibleControl("sidebar.allWorkspaces", in: w, "the box")
      await E2EInput.click(at: NSPoint(x: box.midX, y: box.midY), in: w)
      try await wait(ctx, hints, "the list opens and the card goes") { app.workspaceRow.isInteractive && hints.card == nil && cardPanel(w) == nil }
      ctx.expectEqual(hints.ledger.records["workspaces-moved"]?.retired, .mastered, "opening the list is learning it")
      app.workspaceRow.dismiss()

      // A strip across the window has no bottom bar: nothing to circle, so no card, and it's kept for when there is one.
      for placed in [SidebarPlacement.top, .bottom] {
        app.sidebarPlacement = placed
        try await self.windowAtRest(ctx, "\(placed.rawValue): layout settled", in: w)
        hints.startOverForTests(before: true)
        hints.advance(by: 6 * 60, using: true)
        hints.advance(by: 2)
        _ = await ctx.poll(timeout: 1.2) { hints.card?.hint == .workspacesMoved || cardPanel(w) != nil }
        ctx.expect(hints.card?.hint != .workspacesMoved && cardPanel(w) == nil, "\(placed.rawValue): no card with no bar to circle")
        ctx.expect(hints.ledger.records["workspaces-moved"]?.retired == nil, "\(placed.rawValue): it's still to come")
        ctx.capture(w, "moved-\(placed.rawValue)-no-card")
      }
      app.sidebarPlacement = .left
      try await self.windowAtRest(ctx, "left sidebar settled", in: w)

      try await workspaceTitleOpensRow(ctx, app)
      try await bring()
      ctx.expectEqual(hints.card?.body, HintCatalog.workspacesMovedBody(fromCorner: false), "no box: it names the workspace's name")
      keepWithCard(ctx, w, "moved-no-box")
    }

    s.test("tips: zz shots, the floating tip card and a notification toast in light and dark (the needs-you cards' references)",
           requires: [.shellDriver, .fixtures]) { ctx in
      // Ref 1, a real floating tip card as the hint presenter shows it; Ref 2, a real toast; both
      // from the build the needs-you captures come from (`ref-tip-<light|dark>`, `ref-toast-<light|dark>`).
      let (_, w) = try await ctx.shell()
      let (app, hints) = try tips(ctx, keepOverview: true)
      let saved = app.preferences.colorScheme
      ctx.onCleanup { app.colorScheme = saved }
      bringOverviewCard(hints)
      try await wait(ctx, hints, "the card on screen") { hints.isCardOnScreen && cardPanel(w) != nil }
      for scheme in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = scheme
        try await self.waitAppearance(ctx, in: w, dark: scheme == .dark)
        try await cardAtRest(ctx, w, "ref-tip \(scheme.rawValue)")
        let panel = try ctx.unwrap(cardPanel(w), "the card's panel")
        ctx.capture(panel, "ref-tip-\(scheme.rawValue)")
      }
      hints.startOverForTests()
      for scheme in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = scheme
        app.showToast(ToastRequest(title: "Link copied", subtitle: "Paste it anywhere to share this page.", icon: "link"))
        try await self.waitAppearance(ctx, in: w, dark: scheme == .dark)
        try await ctx.waitUntil("toast visible", timeout: 3) { !app.toasts.toasts.isEmpty }
        try await self.windowAtRest(ctx, "ref-toast \(scheme.rawValue)", in: w)
        ctx.capture(w, "ref-toast-\(scheme.rawValue)")
        for toast in app.toasts.toasts { app.toasts.dismiss(id: toast.id) }
        try await ctx.waitUntil("toasts dismissed", timeout: 3) { app.toasts.toasts.isEmpty }
        try await self.windowAtRest(ctx, "toasts dismissed", in: w)
      }
    }

    // Saving a page brings Shelves in the sidebar footer right then; coming back to Dew and opening a new page brings
    // "Search from anywhere" in the sidebar footer, and using it once retires it.
    s.test("tips: Shelves and Search from anywhere show in the sidebar footer right then, and doing them retires each",
           requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let (app, hints) = try tips(ctx)

      try await ctx.step("saving a page brings Shelves in the sidebar footer; opening Shelves retires it") {
        hints.send(.signal(.pageSavedToShelves))
        ctx.expect(hints.openChances.contains(.shelves), "a chance for Shelves", "\(hints.openChances)")
        hints.advance(by: 2)
        try await wait(ctx, hints, "Shelves footer tip is up (busy: \(HintText.names(of: hints.busyNow())))") {
          hints.visibleHint?.hint == .shelves && hints.footerCard != nil
        }
        ctx.capture(w, "tips shelves footer")
        hints.send(.signal(.shelvesOpened))
        try await wait(ctx, hints, "mastered") { hints.ledger.records["shelves"]?.retired == .mastered }
        try await wait(ctx, hints, "the footer strip goes", timeout: 6) { hints.footerCard == nil }
      }

      try await ctx.step("back from another app: Search from anywhere in the sidebar footer") {
        hints.advance(by: 11 * 60, using: true)
        if let window = app.window, window.firstResponder is NSTextView { window.makeFirstResponder(nil) }
        hints.send(.signal(.cameBackToDew))
        ctx.expect(!hints.openChances.contains(.lazyAnywhere), "back alone: nothing yet", "\(hints.openChances)")
        hints.send(.signal(.newPageOpened))
        ctx.expect(hints.openChances.contains(.lazyAnywhere), "a chance at a New Page right after coming back", "\(hints.openChances)")
        hints.advance(by: 2)
        let tip = try ctx.unwrap(hints.footerCard, "the footer tip (busy: \(HintText.names(of: hints.busyNow())))")
        ctx.expectEqual(tip.hint, .lazyAnywhere, "Lazy Search from anywhere")
        ctx.expectEqual(tip.title, "Search from anywhere", "its title")
        ctx.expectEqual(tip.keys, app.keycaps(.searchFromAnyApp), "the system-wide key as it is now")
        ctx.expect(!tip.keys.isEmpty, "and it has one", "\(tip.keys)")
        ctx.capture(w, "tips lazy anywhere footer")
      }

      try await ctx.step("Lazy Search opened from another app once: the footer tip retires") {
        hints.send(.signal(.searchedFromAnyApp))
        try await wait(ctx, hints, "mastered") { hints.ledger.records["lazy-anywhere"]?.retired == .mastered }
        try await wait(ctx, hints, "the footer tip goes", timeout: 6) { hints.footerCard == nil }
      }
    }

    // The bird's-eye view, at the third workspace, pointing at the workspace overview, not the workspace row: a third
    // workspace made brings its card at the All
    // workspaces button, with the sheet's keys; opening the sheet once sends it home.
    s.test("tips: a third workspace brings the Workspaces sheet's card at the All workspaces button, and opening the sheet retires it",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let (app, hints) = try tips(ctx)
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      // (`tips` starts with this hint learned, for the other tests: here it isn't.)
      hints.startOverForTests()
      hints.send(.signal(.agentsHubOpened))
      hints.advance(by: 31 * 60, using: true)
      _ = try await ctx.workspace(d, "Tips overview", tree: [("a", [])])
      if let window = app.window, window.firstResponder is NSTextView { window.makeFirstResponder(nil) }
      try await self.windowAtRest(ctx, "Tips overview workspace settled", in: w)
      if (hints.contextNow().stats[.workspaces] ?? 0) < 3 {
        hints.send(.signal(.workspaceCreated))
        ctx.expect(!hints.openChances.contains(.overview), "two workspaces: not yet", "\(hints.openChances)")
        _ = try await ctx.workspace(d, "Tips overview 2", tree: [("b", [])])
        if let window = app.window, window.firstResponder is NSTextView { window.makeFirstResponder(nil) }
        try await self.windowAtRest(ctx, "Tips overview 2 workspace settled", in: w)
      }
      hints.send(.signal(.workspaceCreated))
      ctx.expect(hints.openChances.contains(.overview), "a chance with the third workspace",
                 "\(hints.openChances), workspaces \(hints.contextNow().stats[.workspaces] ?? -1)")
      hints.advance(by: 2)
      let card = try ctx.unwrap(hints.card, "the card's model (busy: \(HintText.names(of: hints.busyNow())), anchors: \(hints.contextNow().visibleAnchors))")
      ctx.expectEqual(card.hint, .overview, "the Workspaces sheet's hint")
      ctx.expectEqual(card.title, "See every workspace", "its title")
      ctx.expectEqual(card.anchor, .allWorkspacesButton, "at the All workspaces button")
      ctx.expectEqual(card.keys, app.keycaps(.showAllWorkspaces), "the sheet's keys as they are now")
      try await wait(ctx, hints, "the card UI shows it") { hints.isCardOnScreen && onCard(w, "hint.card.gotIt") != nil }
      ctx.capture(w, "tips overview card")
      env.run(.showAllWorkspaces)
      try await wait(ctx, hints, "mastered") { hints.ledger.records["overview"]?.retired == .mastered }
      try await wait(ctx, hints, "the card goes", timeout: 6) { hints.card == nil }
      env.modals.dismiss()
      try await ctx.waitUntil("overview modal closed", timeout: 3) { env.modals.modal == nil }
      try await self.windowAtRest(ctx, "overview modal gone", in: w)
    }

    // Contextual Lazy Search side tips (Site Search & Hindsight) align their actual beak with the measured visible row
    // on wide windows (>= 1404 pt), switch to the above-bar fallback on narrow windows, and retire on clicking ✓. A New
    // Page's own search shows them too (`LazySearchSideTips`, the same code): over the field's card, or beside the rows'
    // card where the pane has room.
    s.test("tips: contextual Lazy Search side tips align with matching rows in bounds and retire on click", requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      // At 2x on the host's Retina screen when the run asks for it (`DEW_E2E_PIXEL_2X=1`, design rule P1): the captures.
      try await PixelScreen.moveToTwoX(w, ctx)
      let (app, hints) = try tips(ctx)
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let env = system.env
      let savedFrame = w.frame
      let screen = w.screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
      @MainActor func resizeWindow(width: CGFloat, height: CGFloat = 760) {
        let clampedW = min(width, screen.width)
        let clampedH = min(height, screen.height)
        w.setFrame(NSRect(x: max(screen.minX, min(savedFrame.minX, screen.maxX - clampedW)),
                          y: max(screen.minY, min(savedFrame.minY, screen.maxY - clampedH)),
                          width: clampedW, height: clampedH), display: true)
      }
      ctx.onCleanup { w.setFrame(savedFrame, display: true) }

      @MainActor func verifySideLayout(_ label: String, in window: NSWindow) throws {
        let cardFrame = try ctx.unwrap(E2EViewFrames.frame("lazySearch.card", in: window), "\(label) Lazy Search card frame")
        let rowFrame = try ctx.unwrap(E2EViewFrames.frame("lazySearch.tipTargetRow", in: window), "\(label) target row frame")
        let tipFrame = try ctx.unwrap(E2EViewFrames.frame("lazySearch.sideTip", in: window), "\(label) side tip frame")
        let beakFrame = try ctx.unwrap(E2EViewFrames.frame("lazySearch.sideTipBeak", in: window), "\(label) side tip beak frame")
        let gotItFrame = try ctx.unwrap(E2EViewFrames.frame("hint.card.gotIt", in: window), "\(label) ✓ button frame")
        let contentBounds = window.contentView?.bounds ?? NSRect(origin: .zero, size: window.frame.size)
        ctx.expect(contentBounds.insetBy(dx: -4, dy: -4).contains(tipFrame), "\(label) side tip fits inside window bounds",
                   "tip \(tipFrame), window \(contentBounds)")
        ctx.expect(contentBounds.contains(gotItFrame), "\(label) ✓ button is clickable inside window bounds",
                   "gotIt \(gotItFrame), window \(contentBounds)")
        ctx.expect(tipFrame.minX >= cardFrame.maxX - 1, "\(label) renders beside the right edge of Lazy Search",
                   "tip \(tipFrame), card \(cardFrame)")
        ctx.expect(abs(beakFrame.midY - rowFrame.midY) <= 6, "\(label) actual beak aligns with its measured target row",
                   "beak \(beakFrame.midY), row \(rowFrame.midY)")
      }

      /// The side tip's card on screen (its accessibility id).
      @MainActor func sideTipCard(in window: NSWindow) -> NSView? {
        func find(_ v: NSView) -> NSView? {
          if v.accessibilityIdentifier() == "lazySearch.sideTip" { return v }
          for sub in v.subviews { if let found = find(sub) { return found } }
          return nil
        }
        return window.contentView.flatMap { find($0.superview ?? $0) }
      }

      @MainActor func verifyFallbackLayout(_ label: String, in window: NSWindow) throws {
        let cardFrame = try ctx.unwrap(E2EViewFrames.frame("lazySearch.card", in: window), "\(label) Lazy Search card frame")
        let tipFrame = try ctx.unwrap(E2EViewFrames.frame("lazySearch.sideTip", in: window), "\(label) fallback tip frame")
        let gotItFrame = try ctx.unwrap(E2EViewFrames.frame("hint.card.gotIt", in: window), "\(label) ✓ button frame")
        let contentBounds = window.contentView?.bounds ?? NSRect(origin: .zero, size: window.frame.size)
        ctx.expect(contentBounds.insetBy(dx: -4, dy: -4).contains(tipFrame), "\(label) fallback tip fits inside window bounds",
                   "tip \(tipFrame), window \(contentBounds)")
        ctx.expect(contentBounds.contains(gotItFrame), "\(label) fallback ✓ button is clickable inside window bounds",
                   "gotIt \(gotItFrame), window \(contentBounds)")
        ctx.expect(tipFrame.minY >= cardFrame.maxY - 4, "\(label) narrow-window fallback sits above the bar",
                   "tip \(tipFrame), card \(cardFrame)")
        ctx.expect(E2EViewFrames.frame("lazySearch.sideTipBeak", in: window) == nil, "\(label) fallback hides side beak")
      }

      // 1. Site Search row tip: exercise both wide side-placement (>= 1404 pt) and narrow above-bar fallback explicitly.
      try await ctx.step("Site Search side tip exercises wide beak alignment, narrow above-bar fallback, and click-to-retire") {
        resizeWindow(width: 1440)
        env.run(.lazySearch)
        try await ctx.waitUntil("Lazy Search open", timeout: 3) { system.currentLazySearchModel != nil }
        let model = try ctx.unwrap(system.currentLazySearchModel, "Lazy Search model")
        model.searchText = "yt"
        if w.frame.width >= 1404 {
          try await ctx.waitUntil("Site Search side tip renders beside row", timeout: 3) {
            hints.lazySearchSideTip(for: model)?.hint == .siteSearch
              && E2EViewFrames.frame("lazySearch.tipTargetRow", in: w) != nil
              && E2EViewFrames.frame("lazySearch.sideTipBeak", in: w) != nil
              && E2EViewFrames.frame("hint.card.gotIt", in: w) != nil
          }
          try verifySideLayout("Site Search", in: w)
          ctx.capture(w, "side tip: floating bar beside its row")
        }
        // Narrow below the 1404 pt side threshold: must switch cleanly to above-bar fallback.
        resizeWindow(width: 1000)
        try await ctx.waitUntil("Site Search switches to above-bar fallback on narrow window", timeout: 3) {
          E2EViewFrames.frame("lazySearch.sideTip", in: w) != nil
            && E2EViewFrames.frame("lazySearch.sideTipBeak", in: w) == nil
        }
        try verifyFallbackLayout("Site Search narrow", in: w)

        let gotItFrame = try ctx.unwrap(E2EViewFrames.frame("hint.card.gotIt", in: w), "Site Search ✓ button frame")
        await E2EInput.click(at: NSPoint(x: gotItFrame.midX, y: gotItFrame.midY), in: w)
        try await ctx.waitUntil("clicking ✓ retires Site Search tip", timeout: 3) {
          hints.lazySearchSideTip(for: model)?.hint != .siteSearch && E2EViewFrames.frame("lazySearch.sideTip", in: w) == nil
        }
        ctx.expectEqual(hints.ledger.records["site-search"]?.retired, .gotIt, "Site Search retired in ledger")
        env.modals.dismiss()
        try await ctx.waitUntil("Lazy Search closed", timeout: 3) { env.modals.modal == nil }
      }

      // 2. Ask Hindsight rendered-row tip on wide window
      try await ctx.step("Ask Hindsight side tip aligns its beak with rendered Hindsight row and retires on click") {
        resizeWindow(width: 1440)
        let hindsight = try ctx.unwrap(app.services.hindsight, "Hindsight")
        let wasHindsightOn = hindsight.isOn
        hindsight.turnOn()
        ctx.onCleanup { if !wasHindsightOn { await hindsight.turnOff() } }
        let store = try ctx.unwrap(await hindsight.openedStore(), "Hindsight store")
        let url = URL(string: "https://notes.example/tips-hindsight-hydration")!
        try await app.history.recordVisit(.init(url: url, title: "Kitchen notes", visitTime: Date().addingTimeInterval(-86_400)))
        await app.historyIndex.reload(from: app.history)
        try await store.keep(HindsightPage(url: url, title: "Kitchen notes",
                                           text: "Sourdough hydration guide; quillfeather dough tips for Lazy Search.",
                                           capturedAt: Date().addingTimeInterval(-86_400)))
        env.run(.lazySearch)
        try await ctx.waitUntil("Lazy Search open for Hindsight", timeout: 3) { system.currentLazySearchModel != nil }
        let model = try ctx.unwrap(system.currentLazySearchModel, "Lazy Search model")
        model.searchText = "quillfeather"
        if w.frame.width >= 1404 {
          try await ctx.waitUntil("Ask Hindsight side tip renders beside Hindsight row", timeout: 5) {
            hints.lazySearchSideTip(for: model)?.hint == .hindsight
              && E2EViewFrames.frame("lazySearch.tipTargetRow", in: w) != nil
              && E2EViewFrames.frame("lazySearch.sideTipBeak", in: w) != nil
              && E2EViewFrames.frame("hint.card.gotIt", in: w) != nil
          }
          try verifySideLayout("Hindsight", in: w)
        } else {
          try await ctx.waitUntil("Ask Hindsight fallback tip renders on compact screen", timeout: 5) {
            hints.lazySearchSideTip(for: model)?.hint == .hindsight
              && E2EViewFrames.frame("lazySearch.sideTip", in: w) != nil
              && E2EViewFrames.frame("hint.card.gotIt", in: w) != nil
          }
          try verifyFallbackLayout("Hindsight", in: w)
        }
        // The tip can show while the list is still filling (Hindsight's row lower, the other results a few ms away): the
        // row then moves and the tip with it, and a click at once lands where it was. Click once it has held still.
        var heldFrame: NSRect?
        var heldSince = CACurrentMediaTime()
        try await ctx.waitUntil("Hindsight ✓ holds still", timeout: 3) {
          let now = E2EViewFrames.frame("hint.card.gotIt", in: w)
          if now != heldFrame { heldFrame = now; heldSince = CACurrentMediaTime() }
          return now != nil && CACurrentMediaTime() - heldSince >= 0.15
        }
        let gotItFrame = try ctx.unwrap(E2EViewFrames.frame("hint.card.gotIt", in: w), "Hindsight ✓ button frame")
        await E2EInput.click(at: NSPoint(x: gotItFrame.midX, y: gotItFrame.midY), in: w)
        try await ctx.waitUntil("clicking ✓ retires Ask Hindsight tip", timeout: 3) {
          hints.lazySearchSideTip(for: model)?.hint != .hindsight && E2EViewFrames.frame("lazySearch.sideTip", in: w) == nil
        }
        ctx.expectEqual(hints.ledger.records["hindsight"]?.retired, .gotIt, "Hindsight retired in ledger")
        env.modals.dismiss()
        try await ctx.waitUntil("Lazy Search closed after Hindsight", timeout: 3) { env.modals.modal == nil }
      }

      // 3. A New Page's own search (⌘T): the same tip, over the field's card in an ordinary window, beside the rows' card
      // where the pane has room; it follows what's typed, goes when the search is left, keeps the search on a click, and
      // its ✓ retires it.
      try await ctx.step("a New Page's own search shows the Site Search tip over its field, or beside its row in a wide pane") {
        hints.startOverForTests()
        resizeWindow(width: 1280, height: 820)
        env.run(.newPage, keyboardShortcut: true)
        try await ctx.waitUntil("the New Page's own search is up", timeout: 3) {
          env.isEmbeddedNewPageSearch(env.modals.modal) && system.currentLazySearchModel != nil
        }
        ctx.onCleanup {
          env.modals.dismiss()
          if !app.layout.showLeftPanel { app.layout.showLeftPanel = true }
          app.preferences.colorScheme = .magic
          app.updatePalette()
        }
        let model = try ctx.unwrap(system.currentLazySearchModel, "the New Page's search model")
        model.searchText = "yt"
        // Settled (the rows, their suggestions and the typing frost in) before the capture, which comes before the wait
        // so a build without the tip still has one.
        _ = await ctx.poll(timeout: 2) { E2EViewFrames.frame("lazySearch.sideTip", in: w) != nil }
        try await self.windowAtRest(ctx, "New Page search settled", in: w)
        ctx.capture(w, "side tip: New Page")
        try await ctx.waitUntil("the Site Search tip over the New Page's field", timeout: 3) {
          hints.lazySearchSideTip(for: model)?.hint == .siteSearch && E2EViewFrames.frame("lazySearch.sideTip", in: w) != nil
        }
        let bar = try ctx.unwrap(E2EViewFrames.frame("newPageSearch.bar", in: w), "the New Page's bar")
        let tip = try ctx.unwrap(E2EViewFrames.frame("lazySearch.sideTip", in: w), "the tip")
        let content = w.contentView?.bounds ?? .zero
        ctx.expect(tip.minY >= bar.maxY + 4, "over the field's card", "tip \(tip), bar \(bar)")
        ctx.expect(abs(tip.midX - bar.midX) <= 2, "centered on the field", "tip \(tip), bar \(bar)")
        ctx.expect(content.contains(tip), "inside the window", "tip \(tip), window \(content)")
        ctx.expect(E2EViewFrames.frame("lazySearch.sideTipBeak", in: w) == nil, "no beak over the field")
        app.preferences.colorScheme = .dark
        app.updatePalette()
        try await self.waitAppearance(ctx, in: w, dark: true)
        try await self.windowAtRest(ctx, "New Page search dark settled", in: w)
        ctx.capture(w, "side tip: New Page dark")
        app.preferences.colorScheme = .magic
        app.updatePalette()
        // A third letter takes it away (no site search on Tab), back to "yt" brings it back, in the card it had: a tip
        // comes and goes as the person types, and a card made again each time stalled the typing (its shadow's blur).
        let card = sideTipCard(in: w)
        ctx.expect(card != nil, "the tip's card")
        model.searchText = "ytz"
        try await ctx.waitUntil("a third letter takes the tip away", timeout: 3) { E2EViewFrames.frame("lazySearch.sideTip", in: w) == nil }
        model.searchText = "yt"
        try await ctx.waitUntil("\"yt\" brings it back", timeout: 3) { E2EViewFrames.frame("lazySearch.sideTip", in: w) != nil }
        ctx.expect(sideTipCard(in: w) === card, "it comes back in the same card, not one made again")
        // A click on the tip is a click on the search: it stays up, and so does the tip.
        let shown = try ctx.unwrap(E2EViewFrames.frame("lazySearch.sideTip", in: w), "the tip")
        await E2EInput.click(at: NSPoint(x: shown.minX + 40, y: shown.minY + 14), in: w)
        _ = await ctx.poll(timeout: 0.3) {
          !env.isEmbeddedNewPageSearch(env.modals.modal) || E2EViewFrames.frame("lazySearch.sideTip", in: w) == nil
        }
        ctx.expect(env.isEmbeddedNewPageSearch(env.modals.modal), "a click on the tip keeps the New Page's search")
        ctx.expect(E2EViewFrames.frame("lazySearch.sideTip", in: w) != nil, "and the tip")
        // Left (Modern's click out keeps what's typed): the tip goes with the session; brought back, it's back.
        if env.shortcuts.mappingMode == .modern {
          _ = env.leaveNewPagesOwnSearchOnClickOut()
          try await ctx.waitUntil("the search left: no tip", timeout: 3) {
            !env.isEmbeddedNewPageSearch(env.modals.modal) && E2EViewFrames.frame("lazySearch.sideTip", in: w) == nil
          }
          _ = env.openEmbeddedNewPageSearch(inSide: false)
          try await ctx.waitUntil("brought back with \"yt\": the tip again", timeout: 3) {
            env.isEmbeddedNewPageSearch(env.modals.modal) && E2EViewFrames.frame("lazySearch.sideTip", in: w) != nil
          }
        }
        // Wide: the pane has room right of the rows' card (sidebar hidden): beside the row, its beak at the row.
        app.layout.showLeftPanel = false
        resizeWindow(width: 1600, height: 820)
        try await self.windowAtRest(ctx, "wide New Page search settled", in: w)
        let wideModel = try ctx.unwrap(system.currentLazySearchModel, "the New Page's search model")
        if wideModel.searchText != "yt" { wideModel.searchText = "yt" }
        if let pane = E2EViewFrames.frame("newPageSearch.host", in: w), let wideBar = E2EViewFrames.frame("newPageSearch.bar", in: w),
           pane.maxX - (wideBar.maxX + 8) >= LazySearchSideTip.sideWidth + 18 {
          try await ctx.waitUntil("beside the row in a wide pane", timeout: 3) {
            E2EViewFrames.frame("lazySearch.sideTipBeak", in: w) != nil && E2EViewFrames.frame("lazySearch.tipTargetRow", in: w) != nil
          }
          let row = try ctx.unwrap(E2EViewFrames.frame("lazySearch.tipTargetRow", in: w), "the row")
          let beak = try ctx.unwrap(E2EViewFrames.frame("lazySearch.sideTipBeak", in: w), "the beak")
          let side = try ctx.unwrap(E2EViewFrames.frame("lazySearch.sideTip", in: w), "the tip")
          let barNow = try ctx.unwrap(E2EViewFrames.frame("newPageSearch.bar", in: w), "the bar")
          ctx.expect(side.minX >= barNow.maxX + 8, "right of the rows' card", "tip \(side), bar \(barNow)")
          ctx.expect(abs(beak.midY - row.midY) <= 6, "its beak at the row", "beak \(beak.midY), row \(row.midY)")
          ctx.expect(pane.contains(side), "inside the pane", "tip \(side), pane \(pane)")
          ctx.capture(w, "side tip: New Page wide beside its row")
        } else {
          ctx.log("the screen is too narrow for a pane with room beside the rows: wide check not run")
        }
        // Its ✓ retires it, as on the floating bar.
        let gotIt = try ctx.unwrap(E2EViewFrames.frame("hint.card.gotIt", in: w), "the tip's ✓")
        await E2EInput.click(at: NSPoint(x: gotIt.midX, y: gotIt.midY), in: w)
        try await ctx.waitUntil("✓ retires it", timeout: 3) {
          hints.lazySearchSideTip(for: wideModel)?.hint != .siteSearch && E2EViewFrames.frame("lazySearch.sideTip", in: w) == nil
        }
        ctx.expectEqual(hints.ledger.records["site-search"]?.retired, .gotIt, "Site Search retired in the ledger")
        ctx.expect(env.isEmbeddedNewPageSearch(env.modals.modal), "the New Page's search stays up")
      }
    }

    // A window that closes under a hint card: the system hears the card was withdrawn, its moment passing, which hides
    // it for two hours without retiring it (left unsaid, the system would believe it still up), and the window's panel
    // is freed with it.
    s.test("tips: a card whose window closes is hidden, not retired, and its panel goes with the window", timeout: 60,
           requires: [.shellDriver]) { ctx in
      _ = try await ctx.shell()
      let (first, hints) = try tips(ctx, keepOverview: true)
      let windows = try ctx.unwrap(first.services.windows, "windows")
      let before = panelsAlive()
      // Without its New Page's search: a search left up (or brought back after a dismiss that doesn't leave it) is a
      // modal, which holds the card back and takes it down.
      let second = try ctx.unwrap(windows.openNewWindow(presentsSearch: false), "the second window's state")
      try await ctx.waitUntil("a second window opens", timeout: 6) { windows.open.count == 2 && windows.active === second }
      let w2 = try ctx.unwrap(second.window, "the second window")
      ctx.onCleanup { if !second.isClosed { w2.close() } }
      if !second.layout.showLeftPanel { second.layout.showLeftPanel = true }
      try await ctx.waitUntil("its All workspaces button is in sight", timeout: 6) { HintAnchors.visibleFrame(.allWorkspacesButton, in: w2) != nil }
      try await wait(ctx, hints, "nothing holds a hint back in the new window") { hints.busyNow().isEmpty }

      bringOverviewCard(hints)
      try await wait(ctx, hints, "the card is on screen in the second window", timeout: 8) {
        hints.isCardOnScreen && hints.card?.windowNumber == w2.windowNumber && cardPanel(w2) != nil
      }
      ctx.expect(panelsAlive() > before, "the second window has a panel of its own")
      try await cardAtRest(ctx, w2, "card in second window settled")
      // Seen: up for more than 3 s on Tips' clock.
      hints.advance(by: 5)

      weak var closedPanel = cardPanel(w2)
      ctx.expect(closedPanel != nil, "the card's panel")
      w2.close()
      try await ctx.waitUntil("the window is closed", timeout: 4) { second.isClosed }
      ctx.expect(hints.card == nil, "the card went with its window")
      ctx.expectEqual(hints.lastCardEnding?.ending, .withdrawn, "told as withdrawn")
      let held = hints.ledger.records["overview"]?.notBefore.map { $0.timeIntervalSince(hints.now) } ?? 0
      ctx.expect(abs(held - 2 * 3600) < 60, "hidden: back no sooner than two hours", "\(Int(held)) s")
      hints.advance(by: 20)
      ctx.expect(hints.ledger.records["overview"]?.retired == nil && hints.visibleHint == nil, "not retired, and nothing is believed to be up")
      ctx.expectEqual(hints.ledger.stats.outcomes["overview"]?["withdrawn"], 1, "withdrawn once")
      // Its own panel, not a count of every panel: another window can show one meanwhile.
      // The app's current event holds the window it was sent to until the next event comes. The last event can be one
      // AppKit sent to the panel, and in a background run nothing else arrives, so one event is posted first.
      if let next = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                       windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
        NSApp.postEvent(next, atStart: false)
      }
      try await ctx.waitUntil("the closed window's panel is freed", timeout: 6) { closedPanel == nil }

      // Nothing a presenter holds holds it back (its panel's view once did): one that showed a card and was closed
      // goes when it's let go, with its panel. (The closed window itself is still held by this test, so a presenter
      // of the test's own stands in for the window's.)
      try await ctx.step("a presenter that showed a card is freed once closed") {
        let w = try ctx.unwrap(first.window, "the first window")
        try await ctx.waitUntil("the first window is the active one again", timeout: 4) { windows.active === first }
        hints.startOverForTests()
        hints.advance(by: 31 * 60, using: true)
        bringOverviewCard(hints)
        try await wait(ctx, hints, "the card is on screen in the first window") { hints.isCardOnScreen && cardPanel(w) != nil }
        let panels = panelsAlive()
        weak var freed: HintPresenter?
        do {
          let extra = HintPresenter()
          freed = extra
          extra.update(app: first, page: NSRect(x: 320, y: 60, width: 900, height: 700))
          ctx.expectEqual(panelsAlive(), panels + 1, "it shows the card in a panel of its own")
          extra.close()
        }
        ctx.expect(hints.card == nil && hints.lastCardEnding?.ending == .withdrawn, "closed under its card: withdrawn")
        _ = await ctx.poll(timeout: 2) { freed == nil }
        ctx.expect(freed == nil, "the closed presenter is freed")
        try await ctx.waitUntil("and its panel with it", timeout: 3) { panelsAlive() <= panels }
      }

      // A presenter hears the system's cards itself, not only when its overlay tells it: the overlay's onChange missed the
      // tour moving on to Ask Dew just after it told the presenter the Workspaces card had gone, and the Ask Dew
      // card stayed down with the tour waiting on it. Here the overlay says nothing at all after the first look.
      try await ctx.step("a presenter shows a card it wasn't told of") {
        hints.startOverForTests()
        hints.advance(by: 31 * 60, using: true)
        try await ctx.waitUntil("no card is up", timeout: 3) { hints.card == nil }
        let extra = HintPresenter()
        extra.update(app: first, page: NSRect(x: 320, y: 60, width: 900, height: 700))
        ctx.expect(extra.debugState.hasPrefix("content none"), "nothing to show yet", extra.debugState)
        bringOverviewCard(hints)
        try await ctx.waitUntil("it shows the card", timeout: 3) { extra.debugState.hasPrefix("content hint") }
        extra.close()
      }
    }

    // The card owns the pointer. The bug this guards: the page under it got the pointer's moves through the card,
    // its hover and its own pointer showing through the glass, and "Later" never lit up under the pointer. With the
    // real pointer (HID moves, which the window server routes as a person's): the page under the card hears nothing
    // while the pointer is on the card, what it lit at the card's edge goes out, the card's buttons light up with the
    // hand, and the page has the pointer back once it leaves the card.
    s.test("tips: the pointer on a card is the card's: the page under it gets no moves or hover, its buttons light up with the hand",
           timeout: 90, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let (_, hints) = try tips(ctx)
      let ids = try await ctx.workspace(d, "Under a card", tree: [("u", [])], urls: [try ctx.fixture("/cursor/under-card.html")])
      let tabID = try ctx.unwrap(ids["u"], "tab")
      try await ctx.clickRow(d, w, tabID)
      let browser = try await ctx.readyBrowser(d, w, tabID)
      try await ctx.env.ensureForeground(w)
      try await self.windowAtRest(ctx, "foreground window settled", in: w)

      let source = CGEventSource(stateID: .hidSystemState)
      /// The real pointer to `point` (the window's) in small steps, as a person's hand moves it.
      @MainActor func hid(to point: NSPoint) async {
        let target = w.convertPoint(toScreen: point), start = NSEvent.mouseLocation
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let n = max(1, Int((hypot(target.x - start.x, target.y - start.y) / 6).rounded(.up)))
        for i in 1...n {
          let t = CGFloat(i) / CGFloat(n)
          let p = CGPoint(x: start.x + (target.x - start.x) * t, y: top - (start.y + (target.y - start.y) * t))
          E2ERealInput.post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left))
          // 120 Hz HID pointer motion cadence.
          try? await Task.sleep(nanoseconds: 8_000_000)
        }
        // WindowServer + cross-process renderer hover/cursor delivery settle.
        await ctx.sleep(0.35)
      }
      /// What the page has had of the pointer: its moves, and the cell it lights ("": none; "?": the page didn't answer).
      @MainActor func page() async -> (moves: Int, hovered: String) {
        let r = try? await ctx.js(browser, "({moves: window.__moves, hovered: window.__hovered()})")
        return (r?["moves"].int ?? -1, r?["hovered"].string ?? "?")
      }
      @MainActor func pointerLook() -> String { UISuites.cursorName(NSCursor.currentSystem) }

      HintChecks.buttonHover = [:]
      // Trigger an anchored card near the top of the sidebar (beside Clear/Tidy), squarely over the page.
      hints.statOverrides = [.pageListOverflows: 1, .clearablePagesInWorkspace: 1]
      hints.send(.signal(.pageOpened))
      hints.advance(by: 2)
      hints.statOverrides = [:]
      try await wait(ctx, hints, "the card is on screen") { hints.isCardOnScreen && cardPanel(w) != nil }
      try await wait(ctx, hints, "and at rest") { HintPresenter.lastShown?.stage == .shown && cardPanel(w)?.alphaValue == 1 }
      try await cardAtRest(ctx, w, "card at rest before HID pointer test")
      let panel = try ctx.unwrap(cardPanel(w), "the card's panel")
      @MainActor func inWindow(_ r: NSRect) -> NSRect { w.convertFromScreen(panel.convertToScreen(r)) }
      let room = HintPresenter.shownRoom
      let whole = w.convertFromScreen(panel.frame)
      let card = NSRect(x: whole.minX + room.left, y: whole.minY + room.bottom, width: whole.width - room.left - room.right,
                        height: whole.height - room.top - room.bottom)
      let gotIt = inWindow(try ctx.unwrap(E2EViewFrames.frame("hint.card.gotIt", in: panel), "Got it! on the card"))
      let pageRect = browser.view.convert(browser.view.bounds, to: nil)
      // The page right under the card, clear of its tip and its clear room: the middle of a cell there, read from the page,
      // since a fixed distance under the card can land in the grid's 2 px gap between rows, where nothing lights.
      let under = NSPoint(x: card.midX, y: card.minY - 24)
      ctx.expect(pageRect.contains(under), "the page lies under the card", "page \(pageRect), card \(card)")
      let view = browser.view
      let inView = view.convert(under, from: nil)
      let viewport = try await ctx.js(browser, "[innerWidth, innerHeight]").array?.compactMap(\.double) ?? []
      let css = viewport.count == 2 && view.bounds.width > 0 ? CGFloat(viewport[0]) / view.bounds.width : 1
      let client = CGPoint(x: inView.x * css, y: (view.isFlipped ? inView.y : view.bounds.height - inView.y) * css)
      // The first cell in the column nearest the point (the point may fall in the 2 px gap between two columns) whose
      // middle is at or past it (further from the card).
      let middle = try await ctx.js(browser, """
        (() => { const x = \(client.x), y = \(client.y);
          const off = r => x < r.left ? r.left - x : x >= r.right ? x - r.right : 0;
          const r = [...document.querySelectorAll('.cell')].map(c => c.getBoundingClientRect())
            .filter(r => (r.top + r.bottom) / 2 >= y).sort((a, b) => off(a) - off(b) || a.top - b.top)[0];
          return r ? [(r.left + r.right) / 2, (r.top + r.bottom) / 2] : null; })()
        """).array?.compactMap(\.double) ?? []
      let cellMiddle = try ctx.unwrap(middle.count == 2 ? CGPoint(x: middle[0] / css, y: middle[1] / css) : nil, "a cell under the card")
      let below = view.convert(NSPoint(x: cellMiddle.x, y: view.isFlipped ? cellMiddle.y : view.bounds.height - cellMiddle.y), to: nil)
      ctx.expect(pageRect.contains(below) && below.y < card.minY, "the cell lies under the card", "cell \(below), card \(card)")
      ctx.log("card \(card), Got it! \(gotIt), page \(pageRect)")

      // On the page by the card: the page has the pointer (its moves, a lit cell, its crosshair).
      await hid(to: below)
      let onPage = await page()
      ctx.expect(!onPage.hovered.isEmpty, "the page lights the cell under the pointer", "hovered '\(onPage.hovered)'")
      ctx.log("on the page: \(onPage), pointer \(pointerLook())")

      // Onto the card, across its edge, then about on it: the page hears none of it.
      await hid(to: NSPoint(x: card.midX, y: card.minY + card.height * 0.6))
      let entered = await page()
      await hid(to: NSPoint(x: card.minX + card.width * 0.3, y: card.minY + card.height * 0.7))
      await hid(to: NSPoint(x: card.minX + card.width * 0.7, y: card.minY + card.height * 0.5))
      let onCard = await page()
      ctx.log("on the card: entered \(entered), after moving about \(onCard), pointer \(pointerLook())")
      ctx.expectEqual(onCard.moves, entered.moves, "the page gets no moves while the pointer is on the card")
      ctx.expectEqual(onCard.hovered, "", "nothing on the page stays lit under the card")
      ctx.expectEqual(pointerLook(), "arrow", "the card's own pointer, not the page's crosshair")
      _ = w.screen.map { ctx.captureScreen($0, "tips-card-pointer-on-card") }

      // The ✓ ("Got it!") button lights up under the pointer, with the hand.
      await hid(to: NSPoint(x: gotIt.midX, y: gotIt.midY))
      ctx.expectEqual(HintChecks.buttonHover["main"], true, "Got it! lights up under the pointer")
      ctx.expectEqual(pointerLook(), "hand", "with the hand over Got it!")
      let onGotIt = await page()
      ctx.expectEqual(onGotIt.moves, entered.moves, "and the page still hears nothing")
      _ = w.screen.map { ctx.captureScreen($0, "tips-card-gotit-hover") }
      await hid(to: NSPoint(x: card.minX + card.width * 0.3, y: card.minY + card.height * 0.5))
      ctx.expectEqual(HintChecks.buttonHover["main"], false, "Got it! goes out once the pointer leaves it")

      // Back on the page: it has the pointer again (staying in `below`'s cell, clear of the grid's gaps).
      await hid(to: below)
      await hid(to: NSPoint(x: below.x + 12, y: below.y))
      let back = await page()
      ctx.log("back on the page: \(back), pointer \(pointerLook())")
      ctx.expect(back.moves > onCard.moves, "the page gets the pointer's moves once it's off the card", "\(back.moves) after \(onCard.moves)")
      ctx.expect(!back.hovered.isEmpty, "and lights the cell under it again", "hovered '\(back.hovered)'")
      ctx.expect(hints.card != nil, "the card is still up (hover answers nothing)")
    }

    // A card never times out: left alone, or with the pointer on it and off it, it stays. Its
    // moment passing (here Lazy Search opening over the window) hides it without retiring it, for two hours. (Tips'
    // clock is moved: nothing waits.)
    s.test("tips: a card left alone stays, the pointer on it or not, and its moment passing hides it for two hours",
           requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let (_, hints) = try tips(ctx, keepOverview: true)
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      bringOverviewCard(hints)
      try await wait(ctx, hints, "the card is on screen") { hints.isCardOnScreen && cardPanel(w) != nil }
      try await cardAtRest(ctx, w, "overview card at rest")
      let panel = try ctx.unwrap(cardPanel(w), "the card's panel")

      if let presenter = HintPresenter.lastShown {
        ctx.expect(presenter.tickInterval != nil, "its control is being looked at")
        try await ctx.waitUntil("a still card is looked at three times a second, not thirty", timeout: 4) {
          presenter.tickInterval.map { abs($0 - 1.0 / 3) < 0.01 } ?? false
        }
      }

      hints.advance(by: 10 * 60)
      _ = await ctx.poll(timeout: 0.3) { hints.card == nil || cardPanel(w) == nil }
      ctx.expect(hints.card != nil && cardPanel(w) != nil, "ten minutes left alone: still up")

      pointer(at: NSPoint(x: panel.frame.width / 2, y: panel.frame.height / 2), in: panel)
      hints.advance(by: 60)
      _ = await ctx.poll(timeout: 0.3) { hints.card == nil || cardPanel(w) == nil }
      ctx.expect(hints.card != nil && cardPanel(w) != nil, "a minute with the pointer on it: still up")

      // Off the card, in the panel's clear room.
      pointer(at: NSPoint(x: panel.frame.width - 2, y: 2), in: panel)
      hints.advance(by: 10 * 60)
      _ = await ctx.poll(timeout: 0.3) { hints.card == nil || cardPanel(w) == nil }
      ctx.expect(hints.card != nil && cardPanel(w) != nil, "ten minutes after the pointer left: still up")
      ctx.expect(hints.lastCardEnding == nil, "and nothing ended it")

      // Its moment passes: Lazy Search opens over the window.
      env.presentLazySearch()
      ctx.onCleanup { env.modals.dismiss() }
      try await wait(ctx, hints, "Lazy Search hid the card", timeout: 3) { hints.card == nil }
      ctx.expect(hints.visibleHint == nil, "nothing is believed to be up")
      ctx.expect(hints.ledger.records["overview"]?.retired == nil, "hidden, not retired")
      let held = hints.ledger.records["overview"]?.notBefore.map { $0.timeIntervalSince(hints.now) } ?? 0
      ctx.expect(abs(held - 2 * 3600) < 60, "back no sooner than two hours", "\(Int(held)) s")
      try await ctx.waitUntil("the card's panel leaves", timeout: 3) { cardPanel(w) == nil }
      env.modals.dismiss()
    }

    // "Turn off tips" on the tip itself, by right-click only: a right-click on the strip
    // opens a menu whose one row turns Tips off as Settings › General's switch does; the tip goes at once and counts
    // for nothing; a toast says where they come back on, and its Undo turns them back on.
    s.test("tips: Turn off tips on a tip turns Tips off, says where to turn them back on, and Undo brings them back",
           requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let (app, hints) = try tips(ctx, keepOverview: true)
      try await wait(ctx, hints, "nothing holds a hint back") { hints.busyNow().isEmpty }
      bringDoneKeyHint(hints)
      try await ctx.waitUntil("the footer tip is on screen", timeout: 3) { E2EViewFrames.frame("sidebar.tipCard", in: w) != nil }
      let strip = try ctx.unwrap(E2EViewFrames.frame("sidebar.tipCard", in: w), "the footer tip")
      // A right-click on its words (not its ✓): the tip's menu, one row.
      let words = await rightClickMenu(ctx, at: NSPoint(x: strip.minX + 40, y: strip.minY + strip.height * 0.3), in: w)
      ctx.expectEqual(words?.items.map(\.title) ?? [], ["Turn off tips"], "a right-click on the tip's words opens its menu")
      // On its padding, at its left edge, once that menu has closed: the whole tip has the menu.
      try await self.windowAtRest(ctx, "after first tip menu closed", in: w)
      let menu = try ctx.unwrap(await rightClickMenu(ctx, at: NSPoint(x: strip.minX + 4, y: strip.midY), in: w),
                                "a right-click on the tip's padding opens its menu")
      ctx.expectEqual(menu.items.map(\.title), ["Turn off tips"], "its menu")
      ctx.expect(app.preferences.enableNudges, "Tips still on while the menu is open")
      menu.performActionForItem(at: 0)

      try await wait(ctx, hints, "Tips went off", timeout: 3) { !app.preferences.enableNudges }
      try await wait(ctx, hints, "the tip went with them", timeout: 3) { hints.footerCard == nil }
      let record = hints.ledger.records["done-key"]
      ctx.expect(record?.retired == nil && record?.notBefore == nil, "it counts for nothing: not retired, not held back")
      let toast = try ctx.unwrap(app.toasts.toasts.first { $0.id == HintSystem.tipsOffToastID }, "the toast")
      ctx.expectEqual(toast.title, "Tips are off", "its title")
      ctx.expectEqual(toast.text, "Turn them back on in Settings › General.", "where they come back on")
      ctx.expectEqual(toast.action?.title, "Undo", "with Undo")
      bringDoneKeyHint(hints)
      ctx.expect(hints.footerCard == nil, "no tip shows with Tips off")

      toast.action?.perform()
      ctx.expect(app.preferences.enableNudges, "Undo turned Tips back on")
      ctx.expect(!app.toasts.toasts.contains { $0.id == HintSystem.tipsOffToastID }, "and the toast went")

      // A card in its panel (a window that never takes the keyboard): a right-click on its title opens the same menu.
      try await ctx.step("a card's right-click") {
        hints.startOverForTests()
        hints.advance(by: 31 * 60, using: true)
        try await wait(ctx, hints, "nothing holds a hint back") { hints.busyNow().isEmpty }
        bringOverviewCard(hints)
        try await wait(ctx, hints, "the card is on screen") {
          onCard(w, "hint.card.gotIt") != nil && cardPanel(w)?.alphaValue == 1 && HintPresenter.lastShown?.stage == .shown
        }
        try await cardAtRest(ctx, w, "card ready for right-click")
        let panel = try ctx.unwrap(cardPanel(w), "the card's panel")
        let check = try ctx.unwrap(E2EViewFrames.frame("hint.card.gotIt", in: panel), "the card's ✓")
        let cardMenu = try ctx.unwrap(await rightClickMenu(ctx, at: NSPoint(x: check.minX - 100, y: check.midY), in: panel),
                                      "a right-click on the card opens its menu")
        ctx.expectEqual(cardMenu.items.map(\.title), ["Turn off tips"], "the card's menu")
        cardMenu.performActionForItem(at: 0)
        try await wait(ctx, hints, "Tips went off from the card", timeout: 3) { !app.preferences.enableNudges }
        try await wait(ctx, hints, "the card went with them", timeout: 3) { hints.card == nil }
        app.toasts.toasts.first { $0.id == HintSystem.tipsOffToastID }?.action?.perform()
        ctx.expect(app.preferences.enableNudges, "Undo turned Tips back on")
      }
    }

    // One teaching surface at a time, whatever the pacing: with every gap between hints taken away, a footer hint whose
    // chance opens while a card is up waits for the card to go, its ✓ is still "Got it!", and a tour that starts takes
    // a hint down and shows its own card, which "Skip tour" on the card ends.
    s.test("tips: one at a time: a footer hint waits for a card to go, its ✓ is Got it, and the tour takes a hint down",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let (app, hints) = try tips(ctx, keepOverview: true)
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      _ = try await ctx.workspace(d, "Tips one at a time", tree: [("mine", [])])
      let home = try ctx.unwrap(app.currentWorkspace, "home")
      var pacing = hints.pacing
      pacing.gaps = pacing.gaps.map { _ in 0 }
      pacing.perDay = 20
      hints.pacing = pacing

      bringOverviewCard(hints)
      try await wait(ctx, hints, "the card is on screen") { hints.isCardOnScreen && cardPanel(w) != nil }
      bringDoneKeyHint(hints)
      ctx.expect(hints.openChances.contains(.doneKey), "the Done key's chance is open", "\(hints.openChances)")
      hints.advance(by: 6)
      hints.send(.contextChanged)
      _ = await ctx.poll(timeout: 0.3) { hints.footerCard != nil || hints.card == nil || cardPanel(w) == nil }
      ctx.expect(hints.footerCard == nil, "no footer hint while the card is up")
      ctx.expect(hints.card != nil && cardPanel(w) != nil, "the card stays")

      try await clickOnCard(ctx, hints, w, "hint.card.gotIt")
      try await wait(ctx, hints, "the card is answered") { hints.card == nil }
      for _ in 0..<4 where hints.footerCard == nil {
        hints.advance(by: 6)
        hints.send(.contextChanged)
      }
      let footer = try ctx.unwrap(hints.footerCard, "the Done key's hint, now the card has gone (open: \(hints.openChances))")
      ctx.expect(hints.card == nil, "and no card beside it")
      try await ctx.waitUntil("the card's panel has left", timeout: 3) { cardPanel(w) == nil }
      hints.footerCardDismissed(footer.token)
      ctx.expect(hints.footerCard == nil, "the footer strip's ✓ takes it down")
      ctx.expectEqual(hints.ledger.records["done-key"]?.retired, .gotIt, "as Got it!")

      // A hint is up when the tour starts: it goes, and the tour's card is the one thing showing.
      hints.startOverForTests()
      hints.advance(by: 31 * 60, using: true)
      bringDoneKeyHint(hints)
      ctx.expect(hints.footerCard != nil, "a footer hint is up")
      env.run(.restartWalkthrough)
      ctx.expect(hints.footerCard == nil, "the tour takes it down")
      try await wait(ctx, hints, "the tour's first card is on screen", timeout: 8) {
        hints.tourCard?.step == TourStep.first && hints.tourCard?.hidden == false && onCard(w, "tour.card.skip") != nil
      }
      bringOverviewCard(hints)
      hints.advance(by: 10)
      ctx.expect(hints.card == nil && hints.footerCard == nil, "no hint shows while the tour runs")
      try await clickOnCard(ctx, hints, w, "tour.card.skip")
      try await wait(ctx, hints, "Skip tour on the card ends the tour") { !hints.isTourRunning && hints.tourCard == nil }
      ctx.expect(app.actions.playground == nil && app.currentWorkspace === home, "the Playground is put away, the window back home")
      try await ctx.waitUntil("the tour card's panel leaves", timeout: 3) { cardPanel(w) == nil }
    }

    // `dew hints`: the state as JSON, events fired as if the person had done them, the clock moved
    // on. What a `dew` command itself does in the app is never counted as the person's.
    s.test("tips: dew hints reads the state, fires events and moves the clock, and a dew command is never the person's doing",
           timeout: 60, requires: [.shellDriver]) { [self] ctx in
      _ = try await ctx.shell()
      let (app, hints) = try tips(ctx)
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let (dewArgs, _) = try await dewTool(ctx, delegate)
      @MainActor func dew(_ args: String...) async -> [String: Any] {
        let result = await dewArgs(args)
        ctx.expectEqual(result.status, 0, "dew \(args.joined(separator: " "))\(result.stderr.isEmpty ? "" : ": " + result.stderr)")
        return result.json as? [String: Any] ?? [:]
      }

      let state = await dew("hints")
      ctx.expectEqual(state["enabled"] as? Bool, true, "Tips run (this launch has --hints)")
      ctx.expectEqual(state["openChances"] as? [String], [], "no chance open")
      ctx.expect(state["visible"] == nil && state["busy"] != nil && state["ledger"] != nil, "nothing showing; the quiet reasons and the ledger are there")

      let fired = await dew("hints", "fire", "doneByPointer", "times=3")
      ctx.expectEqual(fired["openChances"] as? [String], ["done-key"], "three pointer Dones fired: the Done key's chance")
      ctx.expectEqual(hints.ledger.totals["doneByPointer"], 3, "counted by the app's engine")
      let shown = await dew("hints", "advance", "2")
      let visible = shown["visible"] as? [String: Any]
      ctx.expectEqual(visible?["hint"] as? String, "done-key", "after its wait the hint shows")
      ctx.expectEqual(visible?["style"] as? String, "compact", "as a sidebar footer strip")
      ctx.expect(hints.footerCard != nil, "and it is on screen in the app")
      let gone = await dew("hints", "fire", "got-it")
      ctx.expect(gone["visible"] == nil && hints.footerCard == nil, "got-it takes it down")
      ctx.expectEqual(hints.ledger.records["done-key"]?.retired, .gotIt, "retired")

      // A workspace made by `dew`: the same code as the person's New Workspace, counted for nobody.
      let before = hints.ledger.totals
      let made = await dew("workspaces", "new", "Tips from dew", "--background")
      let id = try ctx.unwrap((made["id"] as? String).flatMap(UUID.init(uuidString:)), "the workspace dew made")
      ctx.onCleanup {
        if let workspace = app.library.workspace(withID: id) { app.actions.hints.automated { app.actions.deleteWorkspace(workspace, undoable: false) } }
      }
      ctx.expect(app.library.workspace(withID: id) != nil, "dew made the workspace")
      ctx.expectEqual(hints.ledger.totals, before, "and Tips counted nothing of it")

      let bad = await dewArgs(["hints", "fire", "nonsense"])
      ctx.expectEqual(bad.status, 2, "an unknown event is bad usage")
      _ = await dew("hints", "reset")
      ctx.expect(app.toasts.toasts.contains { $0.title == "Tips will show again" }, "dew hints reset is Reset tips")
      ctx.expect(hints.ledger.records.isEmpty, "what was learned is forgotten")
    }

    // The tour, from Help's "Restart walkthrough", through its four playable steps directly inside the person's real
    // workspace (no Playground created): Lazy Search finds "Page two" (advances directly, no Next gate), Done marks the
    // practice page done (shortcut only advertised when clearable practice page is in front), Workspaces is done by a hop to
    // another workspace and back, Ask Dew opens Dew Agent and says so until Next, then a New Page with its switch to Ask
    // and its cards, gone again after it (Return in Dew Agent's field does not dismiss Finale), and "Start browsing" leaves zero practice pages, zero Playground, and nothing in History/sync/Undo.
    s.test("tips: the tour runs its four playable steps in the person's workspace from Help and cleans up without a trace",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let (app, hints) = try tips(ctx, used: 0)
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let env = system.env
      // Another workspace, right before the tour's, to hop to.
      let other = try await ctx.workspace(d, "Tips tour elsewhere", tree: [("other", [])])
      let elsewhere = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == other.ws }, "the other workspace")
      let t = try await ctx.workspace(d, "Tips tour home", tree: [("mine", [])])
      let home = try ctx.unwrap(app.currentWorkspace, "the workspace the tour starts from")
      let homePages = home.tabs.count
      let workspacesBefore = app.library.workspaces.count
      // The person had the sidebar hidden: the tour slides it out docked for its steps, and it stays out at the end.
      app.layout.showLeftPanel = false
      ctx.onCleanup { app.layout.showLeftPanel = true }
      let mine = try ctx.unwrap(home.tabs.first { $0.id.uuidString == t["mine"] }, "the person's own page")
      app.actions.hints.automated { app.actions.goToTab(mine, userInitiated: false) }
      app.refreshDisplayedTabs(immediately: true)

      try await ctx.step("Help › Restart walkthrough") {
        env.run(.showHelp)
        try await ctx.waitUntil("Help is open", timeout: 3) { env.modals.modal != nil }
        try await ctx.waitUntil("Help's field has the keyboard", timeout: 3) { w.firstResponder is NSTextView }
        // "5" is Restart walkthrough's key in Help's list; Return picks it.
        await E2EInput.press("5", in: w)
        try await self.windowAtRest(ctx, "Help key 5 settled", in: w)
        await E2EInput.press(.returnKey, in: w)
        if !(await ctx.poll(timeout: 3) { hints.isTourRunning }) {
          ctx.log("Help's row didn't take the keys: running its command with Help still open")
          env.run(.restartWalkthrough)
          ctx.expect(hints.tourCard?.hidden != false, "the tour waits for Help to close")
          env.modals.dismiss()
        }
        try await ctx.waitUntil("the tour started", timeout: 5) { hints.isTourRunning }
        try await wait(ctx, hints, "its first card (Sidebar) is up directly in the person's workspace", timeout: 8) {
          hints.tourCard?.step == .sidebar && hints.tourCard?.hidden == false && app.currentWorkspace === home
        }
      }
      // Capture totals once the tour is live (opening Help before the tour intentionally emits `.helpOpened`).
      let learnedBefore = hints.ledger.totals
      let sidebarParts = TourStep.sidebarParts(pinned: PinnedSection.isEnabled)
      let totalDots = 5 + sidebarParts
      ctx.expect(app.actions.playground == nil, "no Playground workspace is created")
      ctx.expectEqual(app.library.workspaces.count, workspacesBefore, "workspace count unchanged")
      ctx.expect(home.liveState.showsSections, "Sidebar step shows the section drop zones non-destructively")
      try await ctx.step("step 0: Sidebar walks through Locked, Pages, and Side in the person's workspace") {
        let firstSidebar = try ctx.unwrap(hints.tourCard, "the first sidebar card")
        ctx.expectEqual([firstSidebar.stepIndex, firstSidebar.stepCount], [1, totalDots], "step 1 of \(totalDots)")
        ctx.expect(!HintText.spoken(firstSidebar.bodyParts).contains("Playground"), "no Playground mention in real workspace")
        ctx.expect(app.layout.showLeftPanel && !app.layout.leftPanelFloatingEnabled, "the tour slides the hidden sidebar out, docked")
        try await self.sidebarAtRest(ctx, "tour sidebar out", in: w)
        try await cardAtRest(ctx, w, "tour sidebar step settled")
        ctx.capture(w, "tour-sidebar-step")
        try await pastSidebar(ctx, hints, w)
        ctx.expect(!home.liveState.showsSections, "section drop zones cleared when leaving Sidebar")
      }
      let staged = home.tabs.filter(\.isPlaygroundPractice)
      ctx.expectEqual(staged.map { $0.title ?? "" }, ["Page two"], "only Page two staged alongside the person's real page")
      ctx.expect(staged.allSatisfy { $0.url?.scheme == "data" }, "kept in the app: needs no network")
      ctx.expect(home.primaryTab === mine, "the person's own page stays in front")
      let pageTwo = try ctx.unwrap(staged.first, "Page two")
      ctx.expect(!LiveSyncRecords.all(LiveSyncSources(library: app.library)).keys.contains { $0.id == pageTwo.id.uuidString },
                 "practice pages are never included in live sync")
      let first = try ctx.unwrap(hints.tourCard, "the Lazy Search card")
      ctx.expectEqual(first.step, .lazySearch, "moves to Lazy Search after Sidebar")
      ctx.expectEqual(first.title, "New Page", "taught from New Page")
      ctx.expectEqual(first.anchor, .newPageButton, "points at the sidebar's New Page row")
      // The ring goes round the New Page row people see: what's on top at its center is that row (it rang a swipe
      // preview's copy laid out behind the list, round the Clear line above it).
      try await ctx.waitUntil("the New Page ring has a frame", timeout: 3) { HintAnchors.visibleFrame(.newPageButton, in: w) != nil }
      let ring = try ctx.unwrap(HintAnchors.visibleFrame(.newPageButton, in: w), "the New Page ring's frame")
      let content = try ctx.unwrap(w.contentView, "the window's content")
      let hit = content.hitTest(content.superview?.convert(NSPoint(x: ring.midX, y: ring.midY), from: nil) ?? .zero)
      let chain = sequence(first: hit, next: { $0?.superview }).prefix(8).compactMap { $0.map { String(describing: type(of: $0)) } }
      ctx.log("New Page ring \(ring), on top at its center: \(chain.joined(separator: " < "))")
      // Help's guides point at the same row.
      ctx.expectEqual(UIAnchors.visibleFrame("sidebar.newPage", in: w), ring, "Help's New Page anchor is that row too")
      ctx.expect(sequence(first: hit, next: { $0?.superview }).contains { $0 is CreatePageRow },
                 "the ring's center is on the New Page row", chain.joined(separator: " < "))
      ctx.expectEqual([first.stepIndex, first.stepCount], [sidebarParts + 1, totalDots], "step \(sidebarParts + 1) of \(totalDots)")
      ctx.expect(HintText.spoken(first.bodyParts).contains("Confused? Ask Dew."), "Lazy Search card names Ask Dew")
      // Verify live Modern ↔ Classic shortcut updates on the visible tour card: New Page's ⌘T, then Lazy Search's own
      // key over any page where it has one (Modern's Space; Classic's ⌘J only where the page doesn't keep it).
      let wasMappingMode = env.shortcuts.mappingMode
      ctx.onCleanup { env.setMappingMode(wasMappingMode) }
      env.setMappingMode(.classic)
      try await wait(ctx, hints, "Classic mode updates the card's keys to ⌘T, then Lazy Search's own if any") {
        let own = env.shortcuts.keycaps(for: .lazySearch)
        return hints.tourCard?.keys == ["command", "t"] + (own == ["command", "t"] ? [] : own)
      }
      env.setMappingMode(.modern)
      try await wait(ctx, hints, "Modern mode updates the card's keys to ⌘T, then Space") {
        hints.tourCard?.keys == ["command", "t", "space"]
      }
      env.setMappingMode(wasMappingMode)
      try await wait(ctx, hints, "the card is on screen, in its panel") { onCard(w, "tour.card.skip") != nil }
      let tourPanel = try ctx.unwrap(cardPanel(w), "the tour card's panel")
      ctx.expect(tourPanel.parent === w && !tourPanel.canBecomeKey && !tourPanel.isKeyWindow, "a child panel that can't take the keyboard")
      ctx.expect(onCard(w, "tour.card.showMe") != nil, "with Show me on it from the start")
      ctx.expect(NSApp.keyWindow === w || !NSApp.isActive, "the card took no key window")
      ctx.capture(w, "tips tour step 1 window")

      try await ctx.step("step 1: Lazy Search, from a New Page, finds Page two and advances straight to Done") {
        let button = try ctx.unwrap(E2EViewFrames.visibleFrame("sidebar.newPage", in: w), "the New Page row")
        await E2EInput.click(at: NSPoint(x: button.midX, y: button.midY), in: w)
        try await ctx.waitUntil("Lazy Search open", timeout: 3) { system.currentLazySearchModel != nil }
        // The New Page's own search, as any New Page's: never the floating bar over a New Page.
        ctx.expect(env.isEmbeddedNewPageSearch(env.modals.modal) && !env.floatingLazySearchShown,
                   "the New Page's own search, no floating bar over it", "\(String(describing: env.modals.modal))")
        try await ctx.waitUntil("the card steps aside and Lazy Search says the step", timeout: 3) {
          hints.tourCard?.hidden == true && hints.lazySearchLine == "Type “page two” and pick it"
        }
        try await ctx.waitUntil("the line is up", timeout: 3) { E2EViewFrames.visibleFrame("lazySearch.tourLine", in: w) != nil }
        try await self.windowAtRest(ctx, "Lazy Search tour line settled", in: w)
        let line = try ctx.unwrap(E2EViewFrames.visibleFrame("lazySearch.tourLine", in: w), "the line")
        let bar = try ctx.unwrap(E2EViewFrames.visibleFrame("newPageSearch.bar", in: w), "the New Page's own field")
        ctx.expect(line.minY >= bar.maxY - 1, "the line sits over the New Page's field, not on it", "line \(line), bar \(bar)")
        ctx.capture(w, "tips tour step 1 Lazy Search's line")
        let appearance = NSApp.appearance, wasDark = Self.hasAppearance(w, dark: true)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        try await self.waitAppearance(ctx, in: w, dark: true)
        try await self.windowAtRest(ctx, "Lazy Search tour line dark settled", in: w)
        ctx.capture(w, "tips tour step 1 Lazy Search's line dark")
        NSApp.appearance = appearance
        try await self.waitAppearance(ctx, in: w, dark: wasDark)
        try await ctx.waitUntil("its panel leaves the screen", timeout: 3) { cardPanel(w) == nil }
        let wanted = try await pickPageTwo(ctx, system, w, playground: home)
        // Self-performed step advances straight to `.done` without a ✓ + Next gate.
        try await wait(ctx, hints, "advances straight to Done with no Next gate") {
          hints.tourCard?.step == .done && hints.tourCard?.result == nil && hints.tourCard?.hidden == false
        }
        ctx.expectEqual(d.e2eActiveTabID(), wanted.id.uuidString, "Page two is in front")
        ctx.expect(hints.lazySearchLine == nil, "Lazy Search's line is gone with the step")
        ctx.expect(hints.ledger.tour.practiced.contains(.lazySearch), "Lazy Search recorded as practiced")
      }

      try await ctx.step("step 2: Done safeguards genuine pages and advances straight to Workspaces") {
        ctx.expectEqual(hints.tourCard?.anchor, .practiceDoneButton, "points at the ✓ on Page two's row")
        ctx.expectEqual(hints.tourCard?.keys, app.keycaps(.doneMainPage), "with the Done key while clearable Page two is in front")
        try await wait(ctx, hints, "the Done card is on screen") { onCard(w, "tour.card.skip") != nil }
        try await practiceWordsAreClear(ctx, app, w)
        ctx.expectEqual(hints.tourDoneRow, pageTwo.id, "Page two's ✓ is held visible")
        await E2EInput.hover(to: NSPoint(x: w.frame.width * 0.7, y: w.frame.height * 0.5), in: w)
        try await ctx.waitUntil("its ✓ shows with the pointer elsewhere", timeout: 3) {
          E2EViewFrames.frame("tabRow.done.\(pageTwo.id.uuidString)", in: w) != nil
        }

        // Switching to the person's own genuine page suppresses the Done shortcut on the card (click-only).
        app.actions.hints.automated { app.actions.goToTab(mine, userInitiated: false) }
        app.refreshDisplayedTabs(immediately: true)
        try await wait(ctx, hints, "genuine page in front hides Done shortcut") { hints.tourCard?.keys.isEmpty == true }
        // Switching back to Page two restores the Done shortcut.
        app.actions.hints.automated { app.actions.goToTab(pageTwo, userInitiated: false) }
        app.refreshDisplayedTabs(immediately: true)
        try await wait(ctx, hints, "practice page in front restores Done shortcut") { hints.tourCard?.keys == app.keycaps(.doneMainPage) }

        // A New Page on a later step: its own search is up and the card steps aside, as for any search. A dialog over it
        // closing leaves its field at rest: during the tour it doesn't come back by itself, and the card is back.
        let blank = try ctx.unwrap(app.actions.hints.automated { app.actions.newPage(inSide: false, in: home) }, "a New Page")
        try await ctx.waitUntil("the New Page's own search", timeout: 3) {
          env.isEmbeddedNewPageSearch(env.modals.modal) && !env.floatingLazySearchShown
        }
        try await wait(ctx, hints, "the card steps aside for it") { hints.tourCard?.hidden == true }
        env.hints.automated { env.run(.showHelp) }  // (not counted as learned)
        try await ctx.waitUntil("Help is open over it", timeout: 3) { !env.isNewPageSearchSession(env.modals.modal) && env.modals.modal != nil }
        env.modals.dismiss()
        try await wait(ctx, hints, "the Done card is back over the New Page") {
          hints.tourCard?.step == .done && hints.tourCard?.hidden == false && env.modals.modal == nil
        }
        _ = await ctx.poll(timeout: 0.4) { env.modals.modal != nil || hints.tourCard?.hidden != false }
        ctx.expect(env.modals.modal == nil && hints.tourCard?.hidden == false, "nothing came back by itself over the card",
                   "\(String(describing: env.modals.modal))")
        ctx.capture(w, "tips tour step 2 New Page left at rest")
        app.actions.hints.automated {
          app.actions.discardNewPage(blank)
          app.actions.goToTab(pageTwo, userInitiated: false)
        }
        app.refreshDisplayedTabs(immediately: true)
        try await wait(ctx, hints, "Page two in front again, with the Done shortcut") { hints.tourCard?.keys == app.keycaps(.doneMainPage) }

        // A practice page cannot leave its workspace.
        ctx.expect(!app.actions.canMove(pageTwo, to: elsewhere), "no workspace takes a practice page")
        app.actions.moveTab(pageTwo, to: elsewhere)
        ctx.expect(pageTwo.workspace === home, "a move is refused")

        // Pressing Done advances straight to Workspaces without a Next gate.
        env.run(.doneMainPage, keyboardShortcut: true)
        try await wait(ctx, hints, "advances straight to Workspaces") {
          hints.tourCard?.step == .workspaces && hints.tourCard?.result == nil && hints.tourCard?.hidden == false
        }
        ctx.expect(!home.tabs.contains(pageTwo), "Page two marked done")
        ctx.expect(hints.tourDoneRow == nil, "no ✓ held up after the step")
        ctx.expect(hints.ledger.tour.practiced.contains(.done), "Done recorded as practiced")
      }

      try await ctx.step("step 3: Workspaces points at where your workspaces open, and a hop to another and back goes straight on to Ask Dew") {
        ctx.expectEqual(hints.tourCard?.stepIndex, sidebarParts + 3, "step \(sidebarParts + 3) of \(totalDots)")
        ctx.expectEqual(hints.tourCard?.stepCount, totalDots, "of \(totalDots)")
        ctx.expectEqual(hints.tourCard?.anchor, .workspaceRow, "rings what opens your workspaces")
        let spoken = hints.tourCard.map { HintText.spoken($0.bodyParts) } ?? ""
        let expectsDropDown = app.workspaceRow.isOn
        try await wait(ctx, hints, "Workspaces card on screen") { onCard(w, "tour.card.skip") != nil }
        if expectsDropDown {
          // Beat 1: the picker starts closed, and the card rings the box at the bottom left that opens it.
          ctx.expect(spoken.contains("Click the Workspaces icon to see them all"), "Beat 1 asks to click the box", spoken)
          ctx.expect(!app.workspaceRow.isVisible, "Beat 1 starts with the picker closed")
          let box = try await ctx.visibleControl("sidebar.allWorkspaces", in: w, "the box")
          let ringed = try ctx.unwrap(HintAnchors.visibleFrame(.workspaceRow, in: w), "the card's control")
          ctx.expect(ringed.intersects(box) && ringed.height < box.height * 2, "the box is what it rings", "\(ringed) box \(box)")
          ctx.expect(E2EViewFrames.frame("workspaceRow.chevron", in: w) == nil, "no chevron on the workspace's name: it opens nothing")
          // A click on the box opens the picker, and the card goes on to Beat 2, ringing the picker.
          await E2EInput.click(at: NSPoint(x: box.midX, y: box.midY), in: w)
          try await wait(ctx, hints, "Beat 2: the picker is open and the card's words follow", timeout: 4) {
            app.workspaceRow.isInteractive
              && hints.tourCard?.hidden == false
              && hints.tourCard?.rowOpen == true
              && (hints.tourCard.map { HintText.spoken($0.bodyParts) } ?? "").contains(hopRowWords())
          }
          let beat2 = hints.tourCard.map { HintText.spoken($0.bodyParts) } ?? ""
          ctx.expect(beat2.contains("click Next") || beat2.contains("Click Next"), "Beat 2 says how to go on", beat2)
          ctx.expect(hints.tourCard?.usesNextButton == true, "its button says Next")
          // Round trip: closing the picker during Beat 2 cleanly restores Beat 1 on the box, and reopening restores Beat 2.
          app.workspaceRow.dismiss()
          try await wait(ctx, hints, "closing the picker restores Beat 1", timeout: 4) {
            !app.workspaceRow.isVisible && hints.tourCard?.hidden == false && hints.tourCard?.rowOpen == false
          }
          app.workspaceRow.iconClicked()
          try await wait(ctx, hints, "reopening it restores Beat 2", timeout: 4) {
            app.workspaceRow.isInteractive && hints.tourCard?.hidden == false && hints.tourCard?.rowOpen == true
          }
        } else {
          ctx.expect(spoken.contains("Your workspaces live here"), "column mode names the workspaces", spoken)
        }

        // An automated switch does not count as hopping.
        app.actions.hints.automated { app.actions.goToWorkspace(elsewhere, userInitiated: false) }
        app.refreshDisplayedTabs(immediately: true)
        try await wait(ctx, hints, "its card hides while away", timeout: 3) { hints.tourCard?.hidden == true }
        _ = await ctx.poll(timeout: 0.4) { hints.tourCard?.step != .workspaces || hints.tourCard?.hidden != true }
        ctx.expectEqual(hints.tourCard?.step, .workspaces, "automated switch doesn't finish the step")
        ctx.expect(hints.tourCard?.hidden == true, "its card waits while away")
        app.actions.hints.automated { app.actions.goToWorkspace(home, userInitiated: false) }
        app.refreshDisplayedTabs(immediately: true)
        try await wait(ctx, hints, "the card is back in home") { hints.tourCard?.hidden == false && onCard(w, "tour.card.skip") != nil }

        // The person goes to another workspace: the card says so and how to come back.
        app.actions.goToWorkspace(elsewhere)
        try await wait(ctx, hints, "in another workspace, the card asks back", timeout: 4) {
          app.currentWorkspace === elsewhere && hints.tourCard?.away == true && hints.tourCard?.hidden == false
            && onCard(w, "tour.card.hopBack") != nil
        }
        // Back by their own key (it's the one before the tour's): the step is practiced, straight on to Ask Dew.
        env.run(.nextWorkspace, keyboardShortcut: true)
        try await wait(ctx, hints, "back home, straight on to Ask Dew", timeout: 6) {
          app.currentWorkspace === home && hints.tourCard?.step == .askDew && hints.tourCard?.hidden == false
        }
        ctx.expect(hints.ledger.tour.practiced.contains(.workspaces), "Workspaces recorded as practiced")
      }

      try await ctx.step("step 4: Ask Dew opens Dew Agent, there to see for a moment, and the tour goes on by itself") {
        ctx.expect(app.currentWorkspace === home, "still in the person's own workspace")
        ctx.expectEqual(hints.tourCard?.anchor, .dewAgentButton, "points at Dew Agent's button")
        ctx.expectEqual(hints.tourCard?.title, "Ask Dew", "its title")
        ctx.expectEqual([hints.tourCard?.stepIndex ?? 0, hints.tourCard?.stepCount ?? 0], [totalDots - 1, totalDots], "step \(totalDots - 1) of \(totalDots)")
        try await wait(ctx, hints, "Ask Dew card on screen") { onCard(w, "tour.card.skip") != nil }
        ctx.expect(!app.rightPanel.showing || app.rightPanel.sideViewType != .assistant, "Dew Agent isn't open yet")
        env.run(.toggleAssistant, keyboardShortcut: true)
        try await wait(ctx, hints, "Dew Agent opened, no card over it") {
          hints.tourCard?.step == .askDew && hints.tourCard?.hidden == true
        }
        // (The panel opens in two steps: `showing` follows its width, set once the frame with its content is committed,
        // and the tour moves on as Dew Agent is asked to open.)
        try await ctx.waitUntil("Dew Agent is open", timeout: 3) { app.rightPanel.showing && app.rightPanel.sideViewType == .assistant }
        ctx.expectEqual(hints.ledger.totals["dewAgentAsked"], nil, "nothing was asked for them")
        await ctx.sleep(0.7)  // (the panel slides in)
        ctx.capture(w, "tour-ask-dew-open")
        try await wait(ctx, hints, "on by itself", timeout: 6) { hints.tourStep == .newPageAsk }
      }

      try await ctx.step("step 5: Ask Dew on New Page: a click on its switch does it, the tour goes on by itself, and the New Page goes again") {
        try await wait(ctx, hints, "the card at New Page's Ask", timeout: 8) {
          hints.tourCard?.step == .newPageAsk && hints.tourCard?.hidden == false && hints.tourCard?.anchor == .newPageAskMode
            && onCard(w, "tour.card.showMe") != nil
        }
        ctx.expect(hints.ledger.tour.practiced.contains(.askDew), "Ask Dew recorded as practiced")
        let page = try ctx.unwrap(home.primaryTab, "the tour's New Page")
        ctx.expect(page.isFreshNewPage && app.currentWorkspace === home, "a New Page in the person's own workspace")
        ctx.expect(!app.rightPanel.showing || app.rightPanel.sideViewType != .assistant, "the panel the last step opened is closed")
        ctx.expectEqual([hints.tourCard?.stepIndex ?? 0, hints.tourCard?.stepCount ?? 0], [totalDots, totalDots], "step \(totalDots) of \(totalDots)")
        ctx.expect(hints.tourCard?.usesNextButton != true, "Show me, not Next")
        try await cardAtRest(ctx, w, "the New Page card settled")
        keepWithCard(ctx, w, "tour-new-page-ask")
        let ask = try await ctx.visibleControl("newPageSearch.mode.ask", in: w, "New Page's Ask", timeout: 3)
        await E2EInput.click(at: NSPoint(x: ask.midX, y: ask.midY), in: w)
        try await wait(ctx, hints, "in Ask, the card is gone") { hints.tourCard?.step == .newPageAsk && hints.tourCard?.hidden == true }
        ctx.expect(home.primaryTab === page && env.currentLazySearchModel()?.newPageMode == .ask, "what the click opened is there to see")
        try await wait(ctx, hints, "on to the last card") { hints.tourCard?.step == .finale && hints.tourCard?.hidden == false }
        try await ctx.waitUntil("the tour's New Page is gone, and the page before it back", timeout: 3) {
          !home.tabs.contains { $0 === page } && home.primaryTab === mine && env.modals.modal == nil
        }
        ctx.expect(app.chatInMain == nil, "no chat was started for them")
      }

      try await ctx.step("the last card") {
        // Their own Dew Agent, opened over the last card.
        env.run(.toggleAssistant, keyboardShortcut: true)
        try await ctx.waitUntil("Dew Agent is open again", timeout: 3) { app.rightPanel.showing && app.rightPanel.sideViewType == .assistant }
        ctx.expect(hints.tourCard?.anchor == nil, "the finale points at nothing")
        ctx.expectEqual(hints.tourCard?.title, "You're all set!", "the finale")
        try await wait(ctx, hints, "the last card is on screen with Start browsing") { onCard(w, "tour.card.finish") != nil }
        try await ctx.waitUntil("and nothing to skip on it", timeout: 3) { onCard(w, "tour.card.skip") == nil }
        // Return while Dew Agent's input field has focus must NOT dismiss the finale.
        _ = await ctx.poll(timeout: 0.5) { w.firstResponder is NSTextView }
        if w.firstResponder is NSTextView {
          E2EInput.pressNow(.returnKey, in: w)
          _ = await ctx.poll(timeout: 0.4) { hints.tourStep != .finale || !hints.isTourRunning }
          ctx.expect(hints.tourStep == .finale && hints.isTourRunning, "Return in Dew Agent's input does not dismiss Finale")
        }
        try await wait(ctx, hints, "the last card has landed") { HintPresenter.lastShown?.gliding == false && HintPresenter.lastShown?.holding == false }
        if let presenter = HintPresenter.lastShown { ctx.expect(presenter.tickInterval == nil, "no control to watch: no looks at all") }
      }

      try await ctx.step("Start browsing completes cleanly and leaves zero trace") {
        ctx.expectEqual(hints.ledger.totals, learnedBefore, "practice in the tour is never counted as learned")
        let responder = w.firstResponder
        try await clickOnCard(ctx, hints, w, "tour.card.finish")
        try await wait(ctx, hints, "the tour is over") { hints.tourCard == nil && !hints.isTourRunning }
        ctx.expect(w.firstResponder === responder, "the click on the card moved no keyboard focus")
        try await ctx.waitUntil("the card's panel leaves", timeout: 3) { cardPanel(w) == nil }
        ctx.expectEqual(hints.ledger.tour.status, .completed, "completed")
        ctx.expect(app.actions.playground == nil && !app.actions.hasAnyPracticePages, "no Playground or practice pages left")
        ctx.expect(!app.actions.recentlyClosed.contains(where: \.isPlaygroundPractice), "nothing of it in Recent Pages")
        ctx.expect(!app.historyIndex.entries.contains { $0.url.scheme == "data" }, "nothing of it in History")
        // ⌘Z: the swept practice page does not come back.
        app.undo()
        _ = await ctx.poll(timeout: 0.3) { app.actions.hasAnyPracticePages || app.actions.playground != nil }
        ctx.expect(!app.actions.hasAnyPracticePages && app.actions.playground == nil, "Undo doesn't resurrect practice pages")
        ctx.expectEqual(home.tabs.count, homePages, "home has only its real pages")
        ctx.expect(app.currentWorkspace === home, "and the window is where the person was")
        ctx.expect(app.rightPanel.showing && app.rightPanel.sideViewType == .assistant, "Dew Agent is still open: it's theirs")
        try await self.windowAtRest(ctx, "tour end settled", in: w)
        ctx.capture(w, "tour-end-sidebar")
        ctx.expect(app.layout.showLeftPanel && !app.layout.leftPanelFloatingEnabled, "the sidebar the tour slid out stays as it was, docked")
        app.rightPanel.showing = false
        app.refreshDisplayedTabs(immediately: true)
      }
    }

    // The first run's Workspaces step: the whole bottom bar circled, its workspaces in sight and the picker closed over
    // them, with the sidebar on either side. Opening the picker leaves the card be; picking a workspace is doing it.
    s.test("tips: a new person's Workspaces step circles the bottom bar with the picker closed, and picking a workspace there goes on",
           timeout: 300, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let (app, hints) = try tips(ctx, used: 0)
      try workspaceRowOn(ctx, app)
      let side = app.sidebarPlacement, saved = app.preferences.colorScheme, appearance = NSApp.appearance
      let floating = app.layout.leftPanelFloatingEnabled
      ctx.onCleanup {
        app.sidebarPlacement = side
        app.layout.leftPanelFloatingEnabled = floating
        app.preferences.colorScheme = saved
        NSApp.appearance = appearance
        app.updatePalette()
        if app.workspaceRow.isPinned { app.workspaceRow.dismiss() }
      }
      for name in ["Trip", "Studio", "Reading"] {
        _ = try await ctx.workspace(d, name, tree: [("page \(name)", [])], urls: [try ctx.fixture("/tab", ["n": name])])
      }
      let home = try ctx.unwrap(app.currentWorkspace, "the workspace")
      // (A strip across the window has no bottom bar and no sidebar parts: the walkthrough starts on this step there, with the
      // workspace's name and the picker open from it circled together; with the picker closed, the name alone. The first one
      // is moved there from the left on the first card, so its picker comes in closed.)
      for (placed, scheme) in [(SidebarPlacement.top, ColorSchemeSetting.light), (.bottom, .light), (.right, .dark), (.left, .light)] {
        let name = "\(placed.rawValue), \(scheme.rawValue)", strip = placed.isHorizontal
        NSApp.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        app.preferences.colorScheme = scheme
        app.updatePalette()
        app.sidebarPlacement = placed == .top ? .left : placed
        try await self.waitAppearance(ctx, in: w, dark: scheme == .dark)
        try await self.windowAtRest(ctx, "\(name): layout settled", in: w)
        ctx.expect(hints.setupFinished(cohort: .fresh, tour: true), "\(name): the walkthrough starts")
        if placed == .top {
          try await wait(ctx, hints, "\(name): the sidebar's card on the left") { hints.tourCard?.step == .sidebar && hints.tourCard?.hidden == false }
          app.sidebarPlacement = placed
        }
        for _ in 0..<8 where !strip && hints.tourStep != .workspaces {
          let (step, card) = (hints.tourStep, hints.tourCard)
          try await wait(ctx, hints, "\(name): the card before it") { hints.tourCard?.hidden == false }
          hints.tourShowMe()
          _ = await ctx.poll(timeout: 4) { hints.tourStep != step || hints.tourCard != card }
        }
        try await wait(ctx, hints, "\(name): the Workspaces card", timeout: 8) {
          hints.tourCard?.step == .workspaces && hints.tourCard?.hidden == false && onCard(w, "tour.card.skip") != nil
        }
        try await cardAtRest(ctx, w, "\(name): Workspaces card settled", withConnector: true)
        let card = try ctx.unwrap(hints.tourCard, "\(name): the card")
        let open = placed == .bottom
        ctx.expectEqual(app.workspaceRow.isVisible, open, "\(name): the picker is \(open ? "open" : "closed")")
        ctx.expectEqual(card.anchor, !strip ? .workspaceBar : open ? .workspaceRow : .workspaceName, "\(name): what it points at")
        ctx.expect(card.bodyParts.contains(.icon("box")) == !strip, "\(name): its words show the box's icon only with a box", cardWords(card.bodyParts))
        if !strip {
          let bar = try ctx.unwrap(HintAnchors.visibleFrame(.workspaceBar, in: w), "\(name): the bottom bar")
          let ring = try ctx.unwrap(HintPresenter.lastShown?.placement?.target, "\(name): its circle")
          ctx.expect(abs(ring.width - bar.width) <= 8 && abs(ring.midX - bar.midX) <= 1, "\(name): the circle is round the whole bar",
                     "circle \(ring), bar \(bar)")
        } else {
          let content = try ctx.unwrap(w.contentView, "the window's content").bounds
          let chip = try ctx.unwrap(E2EViewFrames.frame("strip.workspace", in: w), "\(name): the workspace's name")
          let ring = try ctx.unwrap(HintPresenter.lastShown?.placement?.target, "\(name): its circle")
          // (The circle is from the window's top left.)
          let held = CGRect(x: chip.minX, y: content.height - chip.maxY, width: chip.width, height: chip.height)
          ctx.expect(ring.contains(held), "\(name): the circle holds the workspace's name with its list", "circle \(ring), name \(held)")
          // As it's drawn: past the pen's start, a little inside, no part of it runs over the name or its icon.
          let line = HandCircle(around: ring, within: content, hug: true).samples().filter { $0.along > 0.2 }.map(\.point)
          let over = line.filter { held.insetBy(dx: 8, dy: 5).contains($0) }
          ctx.expect(over.isEmpty, "\(name): the drawn circle runs over none of the name", "\(over.prefix(3)) in \(held)")
        }
        keepWithCard(ctx, w, "first-run-\(placed.rawValue)-\(scheme.rawValue)")
        if placed == .bottom {
          // Closed by the person, or by going to another app: the card stays, on the name that opens it again.
          app.workspaceRow.dismiss()
          try await wait(ctx, hints, "\(name): the picker closed, the card is on the workspace's name", timeout: 6) {
            !app.workspaceRow.isVisible && hints.tourCard?.anchor == .workspaceName && hints.tourCard?.hidden == false
          }
          ctx.expect(cardWords(hints.tourCard?.bodyParts ?? []).contains("Click your workspace name"), "\(name): and says so",
                     cardWords(hints.tourCard?.bodyParts ?? []))
          try await cardAtRest(ctx, w, "\(name): closed picker card settled", withConnector: true)
          keepWithCard(ctx, w, "first-run-\(placed.rawValue)-closed")
          // With the Classic sidebar a docked strip shows no name: the workspaces are in the column beside it.
          await ctx.classicSidebarSwitchShown()
          // (Where it points at once, before the sidebar has changed: what's still in sight doesn't decide it.)
          let pointsAt = { hints.tourModel(.workspaces, cohort: .fresh, resumed: false, hidden: false, window: w.windowNumber).anchor }
          app.setBoolPreference(.classicSidebar, true)
          ctx.expectEqual(pointsAt(), .workspaceRow, "\(name): with the Classic sidebar on, it points at the column at once")
          try await wait(ctx, hints, "\(name): with the Classic sidebar, the card is on the column and its words fit it", timeout: 6) {
            hints.tourCard?.anchor == .workspaceRow && hints.tourCard?.hidden == false
              && cardWords(hints.tourCard?.bodyParts ?? []).contains("Pick a workspace here")
          }
          try await cardAtRest(ctx, w, "\(name): classic sidebar card settled", withConnector: true)
          keepWithCard(ctx, w, "first-run-\(placed.rawValue)-classic")
          app.setBoolPreference(.classicSidebar, false)
          ctx.expectEqual(pointsAt(), .workspaceName, "\(name): with it off, it points at the name at once")
          try await wait(ctx, hints, "\(name): and back on the name", timeout: 6) {
            hints.tourCard?.anchor == .workspaceName && hints.tourCard?.hidden == false
          }
          app.workspaceRow.pinOpen()
          try await wait(ctx, hints, "\(name): opened again, it's on the list", timeout: 6) {
            hints.tourCard?.anchor == .workspaceRow && hints.tourCard?.hidden == false
          }
          // A floating strip shows the name with the Classic sidebar too: opened there, the card goes to the list.
          app.workspaceRow.dismiss()
          app.layout.leftPanelFloatingEnabled = true
          app.setBoolPreference(.classicSidebar, true)
          try await wait(ctx, hints, "\(name): floating with the Classic sidebar, the card is on the name", timeout: 6) {
            !app.workspaceRow.isVisible && hints.tourCard?.anchor == .workspaceName && hints.tourCard?.hidden == false
          }
          try await ctx.waitUntil("\(name): floating workspace name visible", timeout: 3) {
            E2EViewFrames.frame("strip.workspace", in: w) != nil
          }
          try await self.windowAtRest(ctx, "\(name): floating strip settled", in: w)
          let named = try ctx.unwrap(E2EViewFrames.frame("strip.workspace", in: w), "\(name): the floating workspace's name")
          await E2EInput.click(at: NSPoint(x: named.midX, y: named.midY), in: w)
          try await wait(ctx, hints, "\(name): opened there, it's on the list", timeout: 6) {
            app.workspaceRow.isInteractive && hints.tourCard?.anchor == .workspaceRow && hints.tourCard?.hidden == false
          }
          app.workspaceRow.dismiss()
          app.setBoolPreference(.classicSidebar, false)
          app.layout.leftPanelFloatingEnabled = floating
          try await wait(ctx, hints, "\(name): docked again, it's back on the name", timeout: 6) {
            !app.workspaceRow.isVisible && hints.tourCard?.anchor == .workspaceName && hints.tourCard?.hidden == false
          }
          // The whole walkthrough, from Help: its Workspaces step asks for the picker at the name, and Show me opens it.
          hints.send(.tourSkip)
          try await wait(ctx, hints, "\(name): that one is over") { !hints.isTourRunning }
          TipsE2E.leaveLanding(app)
          hints.restartTour()
          try await wait(ctx, hints, "\(name): from Help, it starts past the sidebar's cards", timeout: 8) {
            hints.isTourRunning && hints.tourStep != .sidebar && hints.tourCard != nil
          }
          for _ in 0..<4 where hints.tourStep != .workspaces {
            let step = try ctx.unwrap(hints.tourStep, "\(name): its step")
            hints.send(.tourStepDone(step, performed: false))
            _ = await ctx.poll(timeout: 4) { hints.tourStep != step }
          }
          try await wait(ctx, hints, "\(name): from Help, the card is on the name", timeout: 8) {
            hints.tourStep == .workspaces && hints.tourCard?.anchor == .workspaceName && hints.tourCard?.hidden == false
          }
          hints.tourShowMe()
          try await wait(ctx, hints, "\(name): Show me opens the list and the card goes to it", timeout: 6) {
            app.workspaceRow.isInteractive && hints.tourCard?.anchor == .workspaceRow && hints.tourCard?.hidden == false
          }
        }
        if placed == .top {
          app.sidebarPlacement = .left
          try await wait(ctx, hints, "\(name): moved back to the left, the card is on the bottom bar", timeout: 8) {
            hints.tourCard?.anchor == .workspaceBar && hints.tourCard?.hidden == false && !app.workspaceRow.isVisible
          }
        }
        if placed != .left {
          hints.send(.tourSkip)
          try await wait(ctx, hints, "\(name): that walkthrough is over") { !hints.isTourRunning && cardPanel(w) == nil }
          TipsE2E.leaveLanding(app)
          if app.currentWorkspace !== home { app.actions.goToWorkspace(home) }
        }
      }
      let box = try await ctx.visibleControl("sidebar.allWorkspaces", in: w, "the box")
      await E2EInput.click(at: NSPoint(x: box.midX, y: box.midY), in: w)
      try await wait(ctx, hints, "the picker opens and the card stays on the bar", timeout: 4) {
        app.workspaceRow.isInteractive && hints.tourCard?.hidden == false && hints.tourCard?.anchor == .workspaceBar
      }
      try await self.sidebarAtRest(ctx, "picker open settled", in: w)
      try await cardAtRest(ctx, w, "first-run opened settled", withConnector: true)
      keepWithCard(ctx, w, "first-run-opened")
      let start = try ctx.unwrap(app.currentWorkspace, "where it starts")
      let other = try ctx.unwrap(WorkspaceRing.around(start, in: app.library)[1], "the workspace after it")
      let icon = try await ctx.visibleControl("sidebar.bottomWorkspace.\(other.id.uuidString)", in: w, "its icon in the bar")
      await E2EInput.click(at: NSPoint(x: icon.midX, y: icon.midY), in: w)
      try await wait(ctx, hints, "the switch is the step done", timeout: 6) { app.currentWorkspace === other && hints.tourStep != .workspaces }
      ctx.expect(hints.ledger.tour.practiced.contains(.workspaces), "and counts as theirs")
      try await ctx.waitUntil("the picker closes as the step ends", timeout: 3) { !app.workspaceRow.isVisible }
      hints.send(.tourSkip)
      try await wait(ctx, hints, "over") { !hints.isTourRunning }
      TipsE2E.leaveLanding(app)
    }

    s.test("tips: ending a walkthrough in a page-less workspace leaves a New Page with its search open",
           requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let (app, hints) = try tips(ctx, used: 0)
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      let empty = app.actions.createWorkspace(title: "Tips empty home", icon: "🧹")
      ctx.onCleanup {
        if app.library.workspaces.contains(empty) {
          app.actions.deleteWorkspace(empty, undoable: false, userInitiated: false)
        }
      }
      ctx.expect(empty.tabs.isEmpty && app.currentWorkspace === empty, "the walkthrough starts on a page-less workspace")

      ctx.expect(hints.setupFinished(cohort: .fresh, tour: true), "the walkthrough starts")
      try await wait(ctx, hints, "the first walkthrough card") { hints.isTourRunning && hints.tourCard != nil }
      hints.send(.tourSkip)

      try await ctx.waitUntil("a fresh New Page and its search remain after the walkthrough", timeout: 5) {
        guard !hints.isTourRunning, app.currentWorkspace === empty, empty.tabs.count == 1,
              empty.tabs.first?.isFreshNewPage == true else { return false }
        return env.isEmbeddedNewPageSearch(env.modals.modal)
      }
      let page = try ctx.unwrap(empty.tabs.first, "the landing New Page")
      ctx.expect(page.isPrimary && env.isEmbeddedNewPageSearch(env.modals.modal), "the landing search is the New Page's own field")
      _ = ctx.capture(w, "tips-empty-home-after-walkthrough")
    }

    s.test("tips: the walkthrough after Set Up ends on a New Page with pages in the workspace too, finished or skipped; Help's replay leaves the page shown",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let (app, hints) = try tips(ctx, used: 0)
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      _ = try await ctx.workspace(d, "Tips imported home", tree: [("One", []), ("Two", [])])
      let home = try ctx.unwrap(app.currentWorkspace, "the workspace")
      let pages = home.tabs.map(\.id)
      ctx.expectEqual(pages.count, 2, "it has pages")
      for ending in [HintEvent.tourFinish, .tourSkip] {
        ctx.expect(hints.setupFinished(cohort: .imported, tour: true), "the walkthrough starts")
        try await wait(ctx, hints, "the first card") { hints.isTourRunning && hints.tourCard != nil }
        hints.send(ending)
        try await ctx.waitUntil("a New Page with its search open (\(ending))", timeout: 5) {
          !hints.isTourRunning && home.primaryTab?.isFreshNewPage == true && env.isEmbeddedNewPageSearch(env.modals.modal)
        }
        ctx.expect(app.currentWorkspace === home && pages.allSatisfy { id in home.tabs.contains { $0.id == id } }, "its pages stay")
        ctx.expectEqual(home.tabs.count, pages.count + 1, "one New Page")
        if let screen = w.screen {
          try await self.windowAtRest(ctx, "imported home landing settled", in: w)
          _ = ctx.captureScreen(screen, "tips-imported-home-after-walkthrough")
        }
        env.modals.dismiss()
        if let page = home.primaryTab, page.isFreshNewPage { app.actions.discardNewPage(page) }
        try await ctx.waitUntil("the New Page given up", timeout: 3) { home.tabs.count == pages.count }
      }
      // Help's Restart walkthrough picked right there, the New Page's search open: its card comes, the search gone.
      env.newPageCommand(inSide: false)
      try await ctx.waitUntil("a New Page's search open", timeout: 3) { env.isEmbeddedNewPageSearch(env.modals.modal) }
      let landing = try ctx.unwrap(home.primaryTab, "the New Page")
      env.run(.restartWalkthrough)
      try await wait(ctx, hints, "the replay's first card over the New Page", timeout: 8) {
        hints.tourCard?.step == TourStep.first && hints.tourCard?.hidden == false
      }
      _ = await ctx.poll(timeout: 0.5) { env.modals.modal != nil || hints.tourCard?.hidden != false }
      ctx.expect(env.modals.modal == nil && hints.tourCard?.hidden == false, "the search doesn't come back over the card")
      ctx.expect(home.primaryTab === landing, "the New Page stays")
      hints.send(.tourSkip)
      try await wait(ctx, hints, "that replay is over") { !hints.isTourRunning }
      TipsE2E.leaveLanding(app)
      await d.e2eSelectTab(id: pages[0].uuidString)
      try await ctx.waitUntil("a page shown", timeout: 3) { home.primaryTab?.id == pages[0] }
      env.run(.restartWalkthrough)
      try await wait(ctx, hints, "the replay's first card", timeout: 8) { hints.isTourRunning && hints.tourCard != nil }
      hints.send(.tourSkip)
      try await wait(ctx, hints, "the replay is over") { !hints.isTourRunning }
      _ = await ctx.poll(timeout: 0.5) { home.primaryTab?.id != pages[0] || home.tabs.count != pages.count }
      ctx.expect(home.primaryTab?.id == pages[0] && home.tabs.count == pages.count, "Help's replay leaves the page shown")
    }

    // "Show me" keeps ✓ + Next without granting mastery credit and detaches genuine subpages; "Skip tour" ends the tour
    // at once, sweeps practice pages, leaves the sidebar out (docked), and opens the Ask Dew skip receipt in the footer.
    // In a small window the tour opens the hidden sidebar over the page, and it closes again at the end.
    s.test("tips: Show me keeps Next and detaches subpages, Skip tour sweeps practice pages and queues the Ask Dew receipt",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let (app, hints) = try tips(ctx, used: 0)
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      _ = try await ctx.workspace(d, "Tips skip home", tree: [("mine", [])])
      let home = try ctx.unwrap(app.currentWorkspace, "home")
      let learnedBefore = hints.ledger.records
      // The person had the sidebar hidden: the tour shows it docked for its steps, and it stays out after.
      app.layout.showLeftPanel = false
      ctx.onCleanup { app.layout.showLeftPanel = true }

      env.run(.restartWalkthrough)
      try await pastSidebar(ctx, hints, w)
      ctx.expect(app.layout.showLeftPanel && !app.layout.leftPanelFloatingEnabled, "the sidebar is shown docked for the steps that point into it")

      try await ctx.step("a sheet on the window is a modal: the card steps aside, and is said to VoiceOver once") {
        try await wait(ctx, hints, "the first card is on screen") { onCard(w, "tour.card.skip") != nil }
        if HintChecks.enabled {
          _ = await ctx.poll(timeout: 2) { HintPresenter.announced.last?.hasPrefix("New Page.") == true }
        }
        let said = HintPresenter.announced.count
        if HintChecks.enabled {
          ctx.expect(HintPresenter.announced.last?.hasPrefix("New Page.") == true, "VoiceOver was told the step",
                     HintPresenter.announced.last ?? "nothing")
        }
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        w.beginSheet(sheet, completionHandler: nil)
        ctx.onCleanup { if w.attachedSheet === sheet { w.endSheet(sheet) } }
        try await wait(ctx, hints, "the card steps aside for the sheet") { hints.tourCard?.hidden == true && cardPanel(w) == nil }
        ctx.expect(hints.busyNow().contains(.modal), "a sheet is a quiet moment for hints too", HintText.names(of: hints.busyNow()).joined(separator: ","))
        w.endSheet(sheet)
        try await wait(ctx, hints, "the card is back once the sheet is gone") { hints.tourCard?.hidden == false && onCard(w, "tour.card.showMe") != nil }
        ctx.expect(!hints.busyNow().contains(.modal), "and the moment isn't quiet any more", HintText.names(of: hints.busyNow()).joined(separator: ","))
        ctx.expectEqual(HintPresenter.announced.count, said, "the same step back on screen isn't said again")
        try await cardAtRest(ctx, w, "card back after sheet settled")
      }

      try await clickOnCard(ctx, hints, w, "tour.card.showMe")
      // Show me opens a New Page, as its button does, and types into the New Page's own field: no floating bar over it.
      try await ctx.waitUntil("Show me typed into the New Page's own search", timeout: 4) {
        env.isEmbeddedNewPageSearch(env.modals.modal) && E2ECommandDriver.system?.currentLazySearchModel?.searchText.isEmpty == false
      }
      ctx.expect(!env.floatingLazySearchShown, "no floating bar over the New Page")
      try await ctx.waitUntil("the step's line over its field", timeout: 2) { E2EViewFrames.visibleFrame("lazySearch.tourLine", in: w) != nil }
      try await pastResult(ctx, hints, w, .lazySearch, said: "Found it")
      try await wait(ctx, hints, "Show me, clicked on the card, did the first step") { hints.tourCard?.step == .done }
      ctx.expectEqual(home.primaryTab?.title, "Page two", "it went to Page two")
      ctx.expect(!hints.ledger.tour.practiced.contains(.lazySearch), "Show me grants no practice credit")
      try await wait(ctx, hints, "the Done card is on screen") { hints.tourCard?.hidden == false && onCard(w, "tour.card.showMe") != nil }

      // Attach a genuine subpage under Page two: Show me on Done must detach and preserve it.
      let practice = try ctx.unwrap(home.tabs.first(where: \.isPlaygroundPractice), "Page two")
      let subpage = try ctx.unwrap(app.actions.createTab(in: home, url: try ctx.fixture("/tab", ["n": "kept-sub"]), switchToTab: false, parent: practice),
                                   "genuine subpage under practice parent")
      ctx.onCleanup {
        if !subpage.liveState.pendingDeletion { _ = app.actions.hints.automated { app.actions.removeTab(subpage, userInitiated: false, canUndo: false) } }
      }
      try await clickOnCard(ctx, hints, w, "tour.card.showMe")
      try await pastResult(ctx, hints, w, .done, said: "Marked as done")
      try await wait(ctx, hints, "Show me did the Done step") { hints.tourCard?.step == .workspaces }
      ctx.expect(!home.tabs.contains(where: \.isPlaygroundPractice), "Show me removed the practice page")
      ctx.expect(!subpage.liveState.pendingDeletion && subpage.workspace === home && subpage.parent == nil,
                 "genuine subpage detached and kept alive")
      ctx.expect(!hints.ledger.tour.practiced.contains(.done), "Show me on Done grants no practice credit")
      ctx.expectEqual(hints.tourCard?.stepCount, 4 + TourStep.sidebarParts(pinned: PinnedSection.isEnabled), "sidebar parts + 4 playable steps in the tour")
      let skippedAt: TourStep = .workspaces

      try await wait(ctx, hints, "the next step's card is on screen") { hints.tourCard?.step == skippedAt && onCard(w, "tour.card.skip") != nil }
      try await clickOnCard(ctx, hints, w, "tour.card.skip")
      try await wait(ctx, hints, "Skip tour, clicked on the card, ends it") { hints.tourCard == nil && !hints.isTourRunning }
      ctx.expectEqual(hints.ledger.tour.status, .skipped, "as skipped")
      ctx.expectEqual(hints.ledger.stats.toursSkippedAt[skippedAt.rawValue], 1, "at the step it was on")
      ctx.expect(app.actions.playground == nil && !app.actions.hasAnyPracticePages, "no practice pages left")
      ctx.expect(app.currentWorkspace === home, "still in home")
      ctx.expect(app.layout.showLeftPanel && !app.layout.leftPanelFloatingEnabled, "the sidebar stays out, docked")
      ctx.expectEqual(hints.ledger.records, learnedBefore, "a skipped step isn't learned: its hints stay live")
      ctx.expect(hints.openChances.contains(.tourSkipped), "Skip tour queues the parting Ask Dew footer receipt")
      hints.send(.contextChanged)
      hints.advance(by: 2)
      try await wait(ctx, hints, "the skip receipt shows in the sidebar footer") { hints.footerCard?.hint == .tourSkipped }
      ctx.expectEqual(hints.ledger.records["ask-dew"]?.shows, 1, "skip receipt marks ask-dew shown once")

      try await ctx.step("a small window: the tour opens the hidden sidebar over the page, and the end closes it again") {
        let frame = w.frame
        ctx.onCleanup { w.setFrame(frame, display: true) }
        w.setFrame(NSRect(x: frame.minX, y: frame.minY, width: LayoutState.smallWindowWidthThreshold - 120, height: frame.height),
                   display: true)
        try await ctx.waitUntil("the window is small", timeout: 3) { app.layout.isSmallWindow }
        app.layout.showLeftPanel = false
        env.run(.restartWalkthrough)
        try await wait(ctx, hints, "the first card is up", timeout: 8) {
          hints.tourCard?.step == TourStep.first && hints.tourCard?.hidden == false
        }
        ctx.expect(app.layout.showLeftPanel && app.layout.leftPanelFloatingEnabled, "out, over the page")
        try await self.sidebarAtRest(ctx, "small window sidebar out", in: w)
        try await cardAtRest(ctx, w, "small window tour card settled")
        ctx.capture(w, "tour-small-window-step")
        hints.tourSkip()
        try await wait(ctx, hints, "Skip tour ends it") { hints.tourCard == nil && !hints.isTourRunning }
        try await self.sidebarAtRest(ctx, "small window sidebar closed", in: w)
        ctx.capture(w, "tour-small-window-end")
        ctx.expect(!app.layout.showLeftPanel, "the sidebar the tour opened over the page is closed again")
      }
    }

    // "Show me" on every card to the end: each step is done for the person in their real workspace, keeping ✓ + Next,
    // without granting mastery credit so tips still back up watched skills, and Start browsing ends it.
    s.test("tips: Show me on every card runs the tour to its last card, doing each step, and Done ends it",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let (app, hints) = try tips(ctx, used: 0)
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      _ = try await ctx.workspace(d, "Tips show me home", tree: [("mine", [])])
      let home = try ctx.unwrap(app.currentWorkspace, "home")
      let learnedBefore = hints.ledger.totals

      env.run(.restartWalkthrough)
      try await wait(ctx, hints, "the first card is up", timeout: 8) { hints.tourCard?.step == TourStep.first && hints.tourCard?.hidden == false }
      ctx.expect(app.actions.playground == nil, "no Playground workspace")
      ctx.onCleanup { app.rightPanel.showing = false }
      var seen: [TourStep] = []
      while let step = hints.tourCard?.step, step != .finale, seen.count < 12 {
        if seen.last != step { seen.append(step) }
        try await wait(ctx, hints, "the \(step.rawValue) card is on screen with Show me/Next") {
          hints.tourCard?.step == step && hints.tourCard?.hidden == false && onCard(w, "tour.card.showMe") != nil
        }
        let beforeTitle = hints.tourCard?.title
        let rowClosed = step == .workspaces && hints.tourCard?.rowOpen == false
        try await clickOnCard(ctx, hints, w, "tour.card.showMe")
        if rowClosed {
          // The workspace row on and closed: Show me opens it (the step's first beat), and the card's button then says
          // Next, which goes on: switching is theirs to try.
          try await wait(ctx, hints, "Show me opened the workspace row", timeout: 6) {
            hints.tourCard?.step == .workspaces && hints.tourCard?.rowOpen == true && hints.tourCard?.hidden == false
          }
          ctx.expect(hints.tourCard?.usesNextButton == true, "with the row open its button says Next")
          try await clickOnCard(ctx, hints, w, "tour.card.showMe")
        }
        if step == .askDew {
          try await wait(ctx, hints, "it opened Dew Agent, no card over it") {
            app.rightPanel.showing && app.rightPanel.sideViewType == .assistant && hints.tourCard?.hidden == true
          }
          // Closed before the moment is over: the tour goes on at once.
          env.run(.toggleAssistant, keyboardShortcut: true)
        }
        if step == .sidebar {
          try await wait(ctx, hints, "Next moved sidebar forward") {
            hints.tourCard?.step != .sidebar || hints.tourCard?.title != beforeTitle
          }
          continue
        }
        try await onFromShowMe(ctx, hints, w, step)
        try await wait(ctx, hints, "Show me did the \(step.rawValue) step") { hints.tourCard.map { $0.step != step } == true }
        switch step {
        case .lazySearch: ctx.expectEqual(home.primaryTab?.title, "Page two", "it went to Page two")
        case .done: ctx.expect(!home.tabs.contains(where: \.isPlaygroundPractice), "it marked the practice page done")
        case .workspaces: ctx.expect(app.currentWorkspace === home, "Next left them in their workspace", app.currentWorkspace?.displayTitle ?? "none")
        case .askDew: ctx.expect(app.currentWorkspace === home, "in the person's own workspace")
        case .newPageAsk:
          ctx.expect(app.chatInMain == nil, "it started no chat")
          ctx.expect(home.primaryTab?.isFreshNewPage != true, "its New Page is gone again")
        case .sidebar, .workspaceRow, .split, .dewAgentSetup, .finale: break
        }
      }
      ctx.expectEqual(seen, [.sidebar, .lazySearch, .done, .workspaces, .askDew, .newPageAsk], "Sidebar plus all five playable steps ran")
      ctx.expectEqual(hints.ledger.tour.practiced.filter { $0 != .sidebar }, [], "Show me on every playable step grants no mastery credit")
      ctx.expectEqual(hints.tourCard?.step, .finale, "the last card")
      try await wait(ctx, hints, "the last card is on screen with Start browsing") { hints.tourCard?.hidden == false && onCard(w, "tour.card.finish") != nil }
      try await ctx.waitUntil("with no Show me and nothing to skip", timeout: 3) { onCard(w, "tour.card.showMe") == nil && onCard(w, "tour.card.skip") == nil }
      // Its payoff (`TourFinale.swift`), in the middle of the page: the card comes in and stays still, with no press or
      // halo; gone with Start browsing, the intro's band of light, neutral white, crosses the
      // window. Frames through both (the window and the card laid as the window server lays them).
      try await wait(ctx, hints, "the last card has landed") { HintPresenter.lastShown?.gliding == false && HintPresenter.lastShown?.holding == false }
      let panel = try ctx.unwrap(cardPanel(w), "the last card's panel")
      let card = panel.frame
      ctx.expect(abs(card.midY - w.frame.midY) < w.frame.height * 0.2, "the last card sits around the middle, not low", "\(card) in \(w.frame)")
      @MainActor func keep(_ name: String) { keepWithCard(ctx, w, name) }
      let presenter = try ctx.unwrap(HintPresenter.lastShown, "the last card's presenter")
      let moves = app.preferences.enableAnimations && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      let start = Date()
      for (i, at) in [0.2, 0.42, 0.55, 0.8, 1.2, 2.0].enumerated() {
        // keyframe capture schedule of the finale card entrance.
        await ctx.sleep(max(0, at - Date().timeIntervalSince(start)))
        keep("tour-finale-\(i)")
      }
      if !moves { ctx.log("animations off or Reduce Motion: the card as it is") }
      ctx.expect(panel.alphaValue == 1, "the card at rest")
      let sweeps = presenter.finaleSweep
      try await clickOnCard(ctx, hints, w, "tour.card.finish")
      if moves {
        try await ctx.waitUntil("the light crosses the window as the card goes", timeout: 2) { presenter.finaleSweep == sweeps + 1 }
        let swept = Date()
        for (i, at) in [0.15, 0.35, 0.55, 0.9].enumerated() {
          // keyframe capture schedule of the finale light-band sweep.
          await ctx.sleep(max(0, at - Date().timeIntervalSince(swept)))
          ctx.capture(w, "tour-finale-sweep-\(i)")
        }
      }
      try await wait(ctx, hints, "Done ends the tour") { hints.tourCard == nil && !hints.isTourRunning }
      ctx.expectEqual(hints.ledger.tour.status, .completed, "as completed")
      ctx.expect(app.actions.playground == nil && !app.actions.hasAnyPracticePages && app.currentWorkspace === home, "no practice pages left, window is home")
      ctx.expectEqual(hints.ledger.totals, learnedBefore, "what Show me did isn't counted as learned")
    }

    // Set Up with Dew's step in the tour (Dew Agent's own tests).
    s.addTests(at: "tips.dewAgentSetup")

    // Tips switched off in the middle of the tour: its card and Lazy Search's line go, opening Dew again doesn't count
    // against it, and it is back at its step when Tips come back on. Asked for from Help, it runs with Tips off too.
    s.test("tips: turning Tips off silences the tour and keeps its step, and Help's restart runs it with Tips off",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, _) = try await ctx.shell()
      let (app, hints) = try tips(ctx, used: 0)
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      _ = try await ctx.workspace(d, "Tips silent home", tree: [("mine", [])])

      env.run(.restartWalkthrough)
      try await wait(ctx, hints, "the first card is up", timeout: 8) { hints.tourCard?.step == TourStep.first && hints.tourCard?.hidden == false }
      app.setBoolPreference(.enableNudges, false)
      ctx.expect(hints.tourCard == nil, "no card with Tips off")
      ctx.expect(hints.isTourRunning && hints.tourStep == TourStep.first, "the tour keeps its step")
      env.presentLazySearch()
      try await ctx.waitUntil("Lazy Search open", timeout: 3) { env.modals.modal != nil }
      _ = await ctx.poll(timeout: 0.5) { hints.lazySearchLine != nil || hints.tourCard != nil }
      ctx.expect(hints.lazySearchLine == nil && hints.tourCard == nil, "and Lazy Search says nothing of it")
      env.modals.dismiss()
      try await ctx.waitUntil("Lazy Search closed", timeout: 3) { env.modals.modal == nil }
      // Opened again, and again, with Tips still off: nothing shows and none of it counts against the tour.
      for _ in 0..<3 { hints.launched(ordinary: true) }
      _ = await ctx.poll(timeout: 0.5) { hints.tourCard != nil }
      ctx.expect(hints.tourCard == nil, "no resume at launch")
      ctx.expect(hints.isTourRunning && hints.tourStep == TourStep.first, "still at its step")
      ctx.expectEqual(hints.ledger.tour.launchesWithoutProgress, 0, "launches with Tips off aren't counted")
      ctx.expect(!app.actions.hasAnyPracticePages && app.actions.playground == nil, "practice pages are swept while Tips are off")

      app.setBoolPreference(.enableNudges, true)
      try await wait(ctx, hints, "the card is back with Tips on") { hints.tourCard?.step == TourStep.first && hints.tourCard?.hidden == false }

      app.setBoolPreference(.enableNudges, false)
      ctx.expect(hints.tourCard == nil, "off again: silent again")
      env.run(.restartWalkthrough)
      try await wait(ctx, hints, "asked for from Help, it runs with Tips off", timeout: 8) {
        hints.tourCard?.step == TourStep.first && hints.tourCard?.hidden == false
      }
      env.run(.endWalkthrough)
      ctx.expect(!hints.isTourRunning && !app.actions.hasAnyPracticePages && app.actions.playground == nil, "and ends cleanly")
    }

    // The next launch: a Playground a tour left behind is put away (what the person opened there goes home), a tour
    // under way comes back once and gives up at the second launch of the person's own, never for an updater's restart
    // or a crash. With Tips not running this launch (a ledger that can't be read), the Playground is put away all the
    // same, and Reset tips replaces that ledger; a newer Dew's is left alone.
    s.test("tips: a Playground left by a quit is put away at the next launch, also with Tips not running, and Reset tips replaces an unreadable ledger",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, _) = try await ctx.shell()
      let (app, hints) = try tips(ctx, used: 0)
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      _ = try await ctx.workspace(d, "Tips launch home", tree: [("mine", [])])
      let home = try ctx.unwrap(app.currentWorkspace, "home")

      try await ctx.step("left over, the tour over") {
        let playground = app.actions.makePlayground(after: home)
        let mine = try ctx.unwrap(app.actions.createTab(in: playground, url: try ctx.fixture("/tab", ["n": "left"])), "a page in it")
        hints.launched(ordinary: true)
        ctx.expect(app.actions.playground == nil, "put away at launch")
        // (No tour took them there, so there's no workspace they came from: the first of their own takes the page.)
        ctx.expect(mine.workspace.map { !$0.isBuiltIn && app.library.workspaces.contains($0) } == true && !mine.liveState.pendingDeletion,
                   "the person's page is in a workspace of theirs", "\(String(describing: mine.workspace))")
        app.actions.hints.automated { app.actions.removeTab(mine, userInitiated: false, canUndo: false) }
      }

      try await ctx.step("a tour under way") {
        env.run(.restartWalkthrough)
        try await wait(ctx, hints, "the first card is up", timeout: 8) { hints.tourCard?.step == TourStep.first && hints.tourCard?.hidden == false }
        hints.launched(ordinary: false)   // the updater's restart, or a launch after a crash
        try await wait(ctx, hints, "it picks up where it was") { hints.tourCard?.resumed == true && hints.tourCard?.hidden == false }
        ctx.expectEqual(hints.ledger.tour.launchesWithoutProgress, 0, "not counted against it")
        hints.launched(ordinary: true)
        ctx.expect(hints.isTourRunning && app.actions.playground == nil, "the person's first launch back: once more, no Playground")
        hints.launched(ordinary: true)
        ctx.expect(!hints.isTourRunning, "the second without a step done: it gives up")
        ctx.expectEqual(hints.ledger.tour.status, .skipped, "as skipped")
        ctx.expect(!app.actions.hasAnyPracticePages && app.actions.playground == nil && hints.tourCard == nil, "and practice pages are swept")
      }

      try await ctx.step("Tips not running this launch") {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tips-broken-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = HintStore(userDataDirectory: folder)
        try Data("{ cut short".utf8).write(to: store.url)
        let broken = HintSystem(services: app.services, store: store)
        ctx.onCleanup {
          // The app's own Tips listen again (the other one took the reporter when it came to life).
          broken.stop(quitting: false)
          hints.wire()
          try? FileManager.default.removeItem(at: folder)
        }
        ctx.expect(!broken.isEnabled, "a ledger that can't be read keeps Tips off", broken.offReason ?? "")
        let playground = app.actions.makePlayground(after: home)
        let mine = try ctx.unwrap(app.actions.createTab(in: playground, url: try ctx.fixture("/tab", ["n": "left again"])), "a page in it")
        broken.start(setupDone: true, personOpenedDew: true)
        ctx.expect(app.actions.playground == nil, "the Playground is put away though Tips aren't running")
        ctx.expect(mine.workspace.map { !$0.isBuiltIn && app.library.workspaces.contains($0) } == true && !mine.liveState.pendingDeletion,
                   "and the person's page is in a workspace of theirs")
        app.actions.hints.automated { app.actions.removeTab(mine, userInitiated: false, canUndo: false) }
        ctx.expectEqual(try Data(contentsOf: store.url), Data("{ cut short".utf8), "the ledger is left as it is")

        for toast in app.toasts.toasts { app.toasts.dismiss(id: toast.id) }
        broken.reset()
        ctx.expect(broken.isEnabled, "Reset tips brings Tips back")
        ctx.expect(store.load() != nil, "with a ledger that reads")
        ctx.expect(broken.ledger.setupFinished, "past setup: hints may show, no tour")

        let newerFolder = folder.appendingPathComponent("newer")
        try FileManager.default.createDirectory(at: newerFolder, withIntermediateDirectories: true)
        let newerStore = HintStore(userDataDirectory: newerFolder)
        let newerLedger = Data(#"{"schema": 99}"#.utf8)
        try newerLedger.write(to: newerStore.url)
        let newer = HintSystem(services: app.services, store: newerStore)
        newer.reset()
        ctx.expect(!newer.isEnabled, "a newer Dew's ledger keeps Tips off, Reset tips or not")
        ctx.expectEqual(try Data(contentsOf: newerStore.url), newerLedger, "and is left alone")
      }

      // The updater's Restart: only a launch that follows it within the hour is its; one asked for long before a quit
      // (the restart never came) isn't.
      let now = Date().timeIntervalSince1970
      ctx.expect(HintSystem.restartedByUpdater(stamp: now - 20, now: now), "a launch right after the updater's Restart is the updater's")
      ctx.expect(!HintSystem.restartedByUpdater(stamp: 0, now: now) && !HintSystem.restartedByUpdater(stamp: now - 7200, now: now),
                 "none asked for, or hours ago: the person's")
      ctx.expect(!HintSystem.updaterRestartIsStale(stamp: now - 5, now: now), "a quit seconds after Restart is the updater's")
      ctx.expect(HintSystem.updaterRestartIsStale(stamp: now - 300, now: now), "a quit minutes after a Restart that never came isn't")
      // A Restart whose quit never came: its mark goes after a short while, so a quit by hand right after is the
      // person's own. A quit under way keeps it, and so does a newer Restart's mark.
      let suite = "tips-updater-\(UUID().uuidString)"
      let scratch = try ctx.unwrap(UserDefaults(suiteName: suite), "scratch defaults")
      ctx.onCleanup { scratch.removePersistentDomain(forName: suite) }
      scratch.set(now, forKey: HintSystem.restartedByUpdaterKey)
      HintSystem.forgetUpdaterRestartThatNeverCame(stamp: now, quitUnderWay: true, in: scratch)
      ctx.expectEqual(scratch.double(forKey: HintSystem.restartedByUpdaterKey), now, "Dew is quitting: the mark stays, the quit is the updater's")
      HintSystem.forgetUpdaterRestartThatNeverCame(stamp: now - 40, quitUnderWay: false, in: scratch)
      ctx.expectEqual(scratch.double(forKey: HintSystem.restartedByUpdaterKey), now, "an older Restart's check leaves a newer Restart's mark")
      HintSystem.forgetUpdaterRestartThatNeverCame(stamp: now, quitUnderWay: false, in: scratch)
      ctx.expect(scratch.object(forKey: HintSystem.restartedByUpdaterKey) == nil, "no quit came: the mark goes")
      ctx.expect(!HintSystem.restartedByUpdater(stamp: scratch.double(forKey: HintSystem.restartedByUpdaterKey), now: now + 30),
                 "so the launch after a quit by hand is the person's")
    }

    // A key that runs a Dew command isn't typing: pressing the very key a hint teaches lets the hint stay, and go home
    // once it's learned. A key that runs nothing went to a page or a field: that is typing. And input Dew posts for an
    // agent (`dew press`, `dew ui`) is never the person using Dew.
    s.test("tips: a key that runs a command isn't typing, and input posted for an agent isn't the person using Dew",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let (app, hints) = try tips(ctx)
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      let t = try await ctx.workspace(d, "Tips keys", tree: [("a", []), ("b", []), ("c", []), ("d", [])])
      try await ctx.clickRow(d, w, t["a"])
      try await ctx.waitUntil("page a in front", timeout: 3) { d.e2eActiveTabID() == t["a"] }
      /// A key going down as `DewApplication` sees it, before it is dispatched.
      @MainActor func keyDown() throws {
        let event = try ctx.unwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: w.windowNumber, context: nil, characters: "d", charactersIgnoringModifiers: "d",
                                                    isARepeat: false, keyCode: 2), "a key event")
        hints.keyDown(event)
      }

      try await ctx.step("the key the hint teaches") {
        bringDoneKeyHint(hints)
        let token = try ctx.unwrap(hints.footerCard?.token, "the Done key's hint is up")
        // The key, then the command it runs (as the key pipeline does).
        try keyDown()
        env.run(.doneMainPage, keyboardShortcut: true)
        _ = await ctx.poll(timeout: 0.5) { hints.footerCard?.token != token || hints.busyNow().contains(.typing) }
        ctx.expect(hints.footerCard?.token == token, "the hint stays when its own key is pressed")
        ctx.expect(!hints.busyNow().contains(.typing), "a command's key isn't typing", HintText.names(of: hints.busyNow()).joined(separator: ","))
        ctx.expectEqual(hints.ledger.totals["doneByKey"], 1, "and the Done by key is counted")
        try keyDown()
        env.run(.doneMainPage, keyboardShortcut: true)
        ctx.expect(hints.footerCard == nil, "done twice: the hint goes home")
        ctx.expectEqual(hints.ledger.records["done-key"]?.retired, .mastered, "retired as learned")
        ctx.expect(hints.ledger.stats.outcomes["done-key"]?["withdrawn"] == nil, "never taken down as typing")
      }

      // (A card gives way to typing; the sidebar's footer strip covers nothing and stays.)
      try await ctx.step("a key that runs nothing is typing") {
        hints.startOverForTests()
        hints.advance(by: 31 * 60, using: true)
        bringOverviewCard(hints)
        try await wait(ctx, hints, "the card is on screen") { hints.isCardOnScreen && cardPanel(w) != nil }
        try keyDown()
        try await ctx.waitUntil("the card gives way to typing", timeout: 3) { hints.card == nil }
        ctx.expect(hints.busyNow().contains(.typing), "typing, for a few seconds")
        ctx.expect(hints.ledger.records["overview"]?.retired == nil, "hidden, not retired")
      }

      try await ctx.step("posted input isn't use") {
        hints.startOverForTests()
        hints.advance(by: 120)
        let before = hints.ledger.lastEventAt
        // As `dew press` and `dew ui` post keys and clicks.
        WindowInput.asDew { E2EInput.pressNow(.escape, in: w) }
        app.actions.hints.automated { E2EInput.pressNow(.escape, in: w) }
        _ = await ctx.poll(timeout: 0.5) { hints.ledger.lastEventAt != before || hints.busyNow().contains(.typing) }
        ctx.expect(hints.ledger.lastEventAt == before, "keys Dew posted for an agent aren't the person using Dew")
        ctx.expect(!hints.busyNow().contains(.typing), "nor typing")
        E2EInput.pressNow(.escape, in: w)
        try await ctx.waitUntil("the person's own key is use", timeout: 3) { hints.ledger.lastEventAt != before }
      }
    }

    // MARK: The walkthrough's variants, filmed for review

    // Every way through the tour, filmed, to review each branch, Show me and the moves between steps: each card once
    // its words are in, and frames 0.15, 0.5 and 1 s after each press, with a manifest of
    // what each card said and offered. Review captures, not checks: a step that doesn't move on is logged and done by
    // Show me instead, so one odd step doesn't hide the rest.

    @MainActor func cardButtons(_ w: NSWindow) -> [String] {
      ["tour.card.skip", "tour.card.showMe", "tour.card.finish", "tour.card.goAhead", "tour.card.notNow", "tour.card.next", "tour.card.hopBack"]
        .filter { onCard(w, $0) != nil }
    }

    @MainActor func cardWords(_ parts: [HintTextPart]) -> String { TipsE2E.cardWords(parts) }

    /// The card as it is now, as a manifest line.
    @MainActor func noteCard(_ ctx: E2EContext, _ film: TourFilm, _ app: AppState, _ hints: HintSystem, _ w: NSWindow,
                             capture: String, moment: String, next: String) {
      var line: [String: Any] = ["variant": film.variant, "capture": capture, "moment": moment, "next": next,
                                 "buttons": cardButtons(w), "panelOnScreen": cardPanel(w) != nil,
                                 "workspace": app.currentWorkspace?.isPlayground == true ? "Playground" : (app.currentWorkspace?.displayTitle ?? "none"),
                                 "dewAgentOpen": app.rightPanel.showing && app.rightPanel.sideViewType == .assistant,
                                 "lazySearchLine": hints.lazySearchLine ?? "", "tourRunning": hints.isTourRunning]
      if let c = hints.tourCard {
        line["step"] = c.step.rawValue
        line["title"] = c.title
        line["subtitle"] = c.subtitle
        line["body"] = cardWords(c.bodyParts)
        line["keys"] = c.keys
        line["dots"] = "\(c.stepIndex)/\(c.stepCount)"
        line["hidden"] = c.hidden
        line["needsAI"] = c.needsAI
        line["away"] = c.away
        line["resumed"] = c.resumed
        line["anchor"] = c.anchor?.rawValue ?? ""
      } else {
        line["step"] = hints.tourStep?.rawValue ?? "none"
        line["card"] = "none"
      }
      if let panel = cardPanel(w) {
        let f = w.convertFromScreen(panel.frame)
        line["panelInWindow"] = "\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))"
      }
      film.lines.append(line)
      if let data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]), let text = String(data: data, encoding: .utf8) {
        ctx.log("MANIFEST " + text)
      }
    }

    /// Our own windows (front to back) composed by WindowServer within `w`'s frame
    /// (`CGWindowListCreateImageFromArray`), opt-in via `DEW_E2E_HINT_COMPOSITE=1` only (never in background mode,
    /// and never touching `E2ECapture.screenCaptureAllowed` or other apps' windows).
    @MainActor func compositeOwnWindows(_ w: NSWindow, panel: NSWindow?) -> CGImage? {
      guard !E2EBackground.enabled,
            ProcessInfo.processInfo.environment["DEW_E2E_HINT_COMPOSITE"] == "1",
            let primary = NSScreen.screens.first,
            let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray") else { return nil }
      typealias Fn = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
      let fn = unsafeBitCast(sym, to: Fn.self)
      var windows: [NSWindow] = []
      if let panel, panel.isVisible { windows.append(panel) }
      windows.append(w)
      var values = windows.map { UnsafeRawPointer(bitPattern: UInt($0.windowNumber)) }
      guard let array = CFArrayCreate(nil, &values, values.count, nil) else { return nil }
      let rect = CGRect(x: w.frame.minX, y: primary.frame.maxY - w.frame.maxY, width: w.frame.width, height: w.frame.height)
      let bestResolution: UInt32 = 1 << 3
      return fn(rect, array, bestResolution)?.takeRetainedValue()
    }

    /// Captures the window with any floating card panel over it. When `DEW_E2E_HINT_COMPOSITE=1` is set in a foreground
    /// run, uses WindowServer's own-window composite so live GPU-composited `MaxGlass` blur shows honestly; otherwise
    /// falls back to in-process `drawnWindowImage` (`cacheDisplay`) and labels the output `-flat` so flat layout
    /// captures are never mistaken for live glass.
    @MainActor func filmCapture(_ ctx: E2EContext, _ w: NSWindow, _ name: String) {
      let panel = cardPanel(w)
      if let composed = compositeOwnWindows(w, panel: panel), let png = E2ECapture.pngData(composed) {
        _ = ctx.attach(png, name: E2EContext.slug(name) + ".png")
        return
      }
      guard let base = E2ECapture.windowImage(w) else { return ctx.log("FILM capture \(name): no image") }
      var image = base
      var usedFlatCard = false
      if let panel, let card = E2ECapture.drawnWindowImage(panel),
         let space = CGColorSpace(name: CGColorSpace.sRGB),
         let draw = CGContext(data: nil, width: base.width, height: base.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
        let scale = CGFloat(base.width) / max(w.frame.width, 1)
        draw.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
        let f = w.convertFromScreen(panel.frame)
        draw.draw(card, in: CGRect(x: f.minX * scale, y: f.minY * scale, width: f.width * scale, height: f.height * scale))
        image = draw.makeImage() ?? base
        usedFlatCard = true
      }
      let slug = E2EContext.slug(name) + (usedFlatCard ? "-flat" : "") + ".png"
      if let png = E2ECapture.pngData(image) { _ = ctx.attach(png, name: slug) }
    }

    /// The card that's up, once its words are in (the glass is there from its first frame, the words come over it),
    /// captured with its manifest line.
    @MainActor func filmCard(_ ctx: E2EContext, _ film: TourFilm, _ app: AppState, _ hints: HintSystem, _ w: NSWindow, next: String) async {
      let up = await ctx.poll(timeout: 6) {
        hints.tourCard.map { !$0.hidden } == true && cardPanel(w) != nil && !cardButtons(w).isEmpty
      }
      if !up { ctx.log("FILM \(film.variant): no card with buttons on screen after 6 s (step \(hints.tourStep?.rawValue ?? "none"), hidden \(hints.tourCard?.hidden.description ?? "no card"))") }
      if film.video != nil {
        film.video?.mark("test: card with buttons up (\(hints.tourCard?.step.rawValue ?? "none")); reading it 1.8 s")
        // video-review reading hold when recording a walkthrough film.
        await ctx.sleep(1.8)
      } else {
        // Its line, ring and arrowhead drawn too: they start a moment after the card is in.
        try? await cardAtRest(ctx, w, "card settled", withConnector: true)
      }
      film.n += 1
      let step = hints.tourCard?.step.rawValue ?? hints.tourStep?.rawValue ?? "none"
      let name = String(format: "%@-%02d-%@-settled", film.variant, film.n, step)
      filmCapture(ctx, w, name)
      noteCard(ctx, film, app, hints, w, capture: name, moment: "settled", next: next)
    }

    /// A press, and the frames after it.
    @MainActor func filmPress(_ ctx: E2EContext, _ film: TourFilm, _ app: AppState, _ hints: HintSystem, _ w: NSWindow, _ label: String,
                              moments: [TimeInterval] = [0.15, 0.5, 1.0], _ press: () async throws -> Void) async throws {
      let from = hints.tourCard?.step.rawValue ?? hints.tourStep?.rawValue ?? "none"
      film.video?.mark("test: press \(label) on \(from)")
      try await press()
      var at: TimeInterval = 0
      for moment in moments {
        // timed post-press review snapshot schedule (+0.15s, +0.5s, +1.0s, ...).
        await ctx.sleep(moment - at)
        at = moment
        film.n += 1
        let name = String(format: "%@-%02d-%@-after-%@-%04.2fs", film.variant, film.n, from, label, moment)
        filmCapture(ctx, w, name)
        noteCard(ctx, film, app, hints, w, capture: name, moment: "after \(label) +\(moment)s", next: "")
      }
    }

    /// A command's own key, pressed with the keyboard on the window.
    @MainActor func pressKey(_ ctx: E2EContext, _ env: CommandEnvironment, _ w: NSWindow, _ id: CommandID, film: E2EWindowFilm? = nil) async throws {
      let key = try ctx.unwrap(env.shortcuts.shortcuts(for: id).first, "\(id)'s key")
      film?.key(keyLabel(env.shortcuts.keycaps(for: id)))
      w.makeFirstResponder(nil)
      await LagInput.press(key, in: w)
    }

    /// A key's caps as a person reads them, for a film's key cap: "⌘↑", "Space".
    func keyLabel(_ caps: [String]) -> String {
      let names = ["command": "⌘", "shift": "⇧", "option": "⌥", "control": "⌃", "arrow.up": "↑", "arrow.down": "↓",
                   "arrow.left": "←", "arrow.right": "→", "space": "Space", "return": "Return", "escape": "Esc", "delete.left": "⌫"]
      return caps.map { names[$0] ?? $0.uppercased() }.joined()
    }

    /// Everything a variant changes, put back after it: AI, Classic sidebar, the window's size.
    @MainActor func tourVariant(_ ctx: E2EContext, _ name: String, rowAndPinned: Bool, aiOn: Bool, width: CGFloat? = nil) async throws
      -> (NSWindow, AppState, HintSystem, CommandEnvironment, TourFilm) {
      let (d, w) = try await ctx.shell()
      let (app, hints) = try tips(ctx, used: 0)
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      let ai = try ctx.unwrap(app.backend?.ai, "AI controls")
      // The variants without the row and the Pinned section are Classic sidebar's: its switch shown, or the write below
      // does nothing.
      await ctx.classicSidebarSwitchShown()
      let wasOn = ai.enabled, chatWasOn = ai.isSwitchedOn(.chat), wasClassic = app.preferences.classicSidebar
      let frame = w.frame
      let film = TourFilm(name)
      ctx.onCleanup {
        ctx.attachJSON(film.lines, name: "\(name)-manifest.json")
        if let video = film.video {
          film.video = nil
          let frames = (try? await video.finish()) ?? 0
          ctx.log("FILM \(name): video \(frames) frames")
        }
        if hints.isTourRunning { hints.send(.tourSkip) }
        ai.enabled = wasOn
        ai.set(.chat, on: chatWasOn)
        app.rightPanel.showing = false
        app.setBoolPreference(.classicSidebar, wasClassic)
        w.setFrame(frame, display: true)
        _ = await ctx.poll(timeout: 3) { w.contentView.map { Self.layersAtRest(in: $0) } ?? true }
      }
      app.setBoolPreference(.classicSidebar, !rowAndPinned)
      if aiOn {
        ai.enabled = true
        ai.set(.chat, on: true)
      } else {
        ai.enabled = false
      }
      let screen = w.screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
      let wide = width ?? max(frame.width, min(1240, screen.width - 20))
      if wide != frame.width {
        w.setFrame(NSRect(x: max(screen.minX, min(frame.minX, screen.maxX - wide)), y: frame.minY, width: wide, height: frame.height), display: true)
      }
      try await self.windowAtRest(ctx, "variant window sized", in: w)
      _ = try await ctx.workspace(d, "Tour \(name) home", tree: [("mine", []), ("ours", [])])
      if E2EVideoRecorder.isRequested {
        film.video = E2EWindowFilm(window: w, directory: ctx.artifactDirectory.appendingPathComponent("\(name)-video"))
        if film.video == nil { ctx.log("FILM \(name): no video: window capture unavailable") }
        // What the card says and when, every change, for the timeline.
        Task { @MainActor [weak film] in
          var last = ""
          while let film, let video = film.video {
            let c = hints.tourCard
            let now = c.map { "card \($0.step.rawValue) dots \($0.stepIndex)/\($0.stepCount) hidden \($0.hidden) away \($0.away) result \($0.result ?? "-") | \($0.title): \(cardWords($0.bodyParts))" } ?? "card none (step \(hints.tourStep?.rawValue ?? "none"))"
              + " | panel \(cardPanel(w) != nil) | lazySearchLine \(hints.lazySearchLine ?? "-") | modal \(env.modals.modal != nil) | ws \(app.currentWorkspace?.isPlayground == true ? "Playground" : app.currentWorkspace?.displayTitle ?? "-")"
            if now != last { video.mark(now); last = now }
            // 30 ms video-timeline annotation cadence (only active when video recording is requested).
            try? await Task.sleep(for: .milliseconds(30))
          }
        }
      }
      ctx.log("FILM \(name): window \(Int(w.frame.width))x\(Int(w.frame.height)), row \(app.workspaceRow?.isOn == true), locked \(PinnedSection.isEnabled), AI \(ai.isOn(.chat))")
      return (w, app, hints, env, film)
    }

    /// Lazy Search is open on the tour's step: "page two" goes into its field (through the field editor), the engine
    /// completes it to another search ("page two publishing", as Google did on 0.0.154), and Return goes straight away,
    /// as the step's words say: Page two comes in front. With Dew in front, by the real key. In a background run keys
    /// don't reach a field (Dew has no key window), so by the highlighted row's own pick, as Return does.
    @MainActor @discardableResult
    func pickPageTwo(_ ctx: E2EContext, _ system: CommandSystem, _ w: NSWindow, playground: Workspace,
                     film: E2EWindowFilm? = nil) async throws -> BrowserTab {
      try await ctx.waitUntil("Lazy Search open", timeout: 3) { system.currentLazySearchModel != nil }
      let model = try ctx.unwrap(system.currentLazySearchModel, "Lazy Search")
      try await ctx.waitUntil("the bar's field focused", timeout: 3) { w.firstResponder is NSTextView }
      let editor = try ctx.unwrap(w.firstResponder as? NSTextView, "the field editor")
      film?.key("page two")
      editor.insertText("page two", replacementRange: editor.selectedRange())
      let wanted = try ctx.unwrap(playground.tabs.first { $0.title == "Page two" }, "Page two")
      // An open page a search finds is a Top Hit: a history row that knows its open page.
      @MainActor func isWanted(_ option: LazySearchOption?) -> Bool {
        switch option?.action {
        case .tab(let id, _): return id == wanted.id
        case .historyItem(_, let open, _): return open == wanted.id
        default: return false
        }
      }
      do {
        try await ctx.waitUntil("Page two is among the results", timeout: 5) { model.flatOptions.contains(where: isWanted) }
      } catch {
        ctx.log("searched \"\(model.searchText)\": \(model.flatOptions.prefix(8).map { "\($0.title) [\($0.action)]".prefix(90) })")
        throw error
      }
      // The engine's completion of what's typed, on the Search row: it never takes Return from the open page.
      model.setAutocompleteSuggestion("page two publishing")
      let target = try ctx.unwrap(model.flatOptions.firstIndex(where: isWanted), "Page two's row")
      ctx.log("rows for \"page two\": \(model.flatOptions.count), Page two at \(target), highlighted \(model.highlightedIndex)")
      if ctx.canUseRealInput(w) {
        film?.key("Return")
        await E2EInput.press(.returnKey, in: w)
      } else {
        ctx.log("no real keys in this run: picking the highlighted row through Lazy Search's model, as Return")
        model.choose(at: model.highlightedIndex)
      }
      try await ctx.waitUntil("Return brought Page two in front", timeout: 3) { playground.primaryTab?.id == wanted.id }
      return wanted
    }

    /// The tour from the card that's up to its end (or `skipAt`), the person's `way`.
    @MainActor func driveTour(_ ctx: E2EContext, _ film: TourFilm, _ app: AppState, _ hints: HintSystem, _ w: NSWindow,
                              _ env: CommandEnvironment, way: TourWay, skipAt: TourStep? = nil,
                              stopAt: TourStep? = nil, notNowWithAIOff: Bool = false) async throws {
      let ai = try ctx.unwrap(app.backend?.ai, "AI controls")
      var rounds = 0
      @MainActor func showMe(_ label: String = "showMe", moments: [TimeInterval] = [0.15, 0.5, 1.0]) async throws {
        try await filmPress(ctx, film, app, hints, w, label, moments: moments) {
          try await clickOnCard(ctx, hints, w, "tour.card.showMe", film: film.video)
        }
      }
      while hints.isTourRunning, let step = hints.tourStep, rounds < 40 {
        rounds += 1
        if step == stopAt { return }
        let before = hints.tourCard
        if step == skipAt {
          await filmCard(ctx, film, app, hints, w, next: "Skip tour")
          try await filmPress(ctx, film, app, hints, w, "skipTour", moments: [0.15, 0.5, 1.0, 2.0]) {
            try await clickOnCard(ctx, hints, w, "tour.card.skip", film: film.video)
          }
          // Set Up with Dew's tick kept: Skip tour brings its one card first, then ends.
          if hints.isTourRunning, hints.tourStep == .dewAgentSetup {
            try await wait(ctx, hints, "Skip tour brought Set Up with Dew's card", timeout: 8) {
              hints.tourCard?.step == .dewAgentSetup && hints.tourCard?.hidden == false && onCard(w, "tour.card.notNow") != nil
            }
            await filmCard(ctx, film, app, hints, w, next: "Not now")
            try await filmPress(ctx, film, app, hints, w, "notNow") { try await clickOnCard(ctx, hints, w, "tour.card.notNow", film: film.video) }
          }
          try await wait(ctx, hints, "Skip tour ended it", timeout: 5) { !hints.isTourRunning }
          return
        }
        switch step {
        case .finale:
          await filmCard(ctx, film, app, hints, w, next: way == .own ? "Return" : "Start browsing")
          if hints.tourCard == nil || onCard(w, "tour.card.finish") == nil {
            // Held back (a sign-in card over the window, say): said, and filmed a while longer.
            let up = await ctx.poll(timeout: 20) { onCard(w, "tour.card.finish") != nil }
            var state = hints.state()
            state["ledger"] = nil
            ctx.log("FILM \(film.variant): the last card \(up ? "came after a wait" : "never came in 26 s"); requiresSignIn \(app.services.requiresSignIn); Tips \(DewCommands.json(state).replacingOccurrences(of: "\n", with: " "))")
            await filmCard(ctx, film, app, hints, w, next: "Start browsing")
            if !up {
              hints.tourFinish()
              return
            }
          }
          try await filmPress(ctx, film, app, hints, w, way == .own ? "return" : "startBrowsing", moments: [0.15, 0.5, 1.0, 2.0]) {
            if way == .own {
              film.video?.key("Return")
              E2EInput.pressNow(.returnKey, in: w)
            } else { try await clickOnCard(ctx, hints, w, "tour.card.finish", film: film.video) }
          }
          try await wait(ctx, hints, "the tour ended", timeout: 5) { !hints.isTourRunning }
          return
        case .sidebar:
          await filmCard(ctx, film, app, hints, w, next: "Next")
          try await showMe("next")
        case .dewAgentSetup:
          if hints.tourCard?.needsAI == true {
            await filmCard(ctx, film, app, hints, w, next: "Turn on AI")
            try await filmPress(ctx, film, app, hints, w, "turnOnAI", moments: [0.15, 0.5, 1.0, 2.0]) {
              try await clickOnCard(ctx, hints, w, "tour.card.goAhead", film: film.video)
            }
            try await TipsE2E.turnOnAIInSettings(ctx, app, hints, ai)
          } else if way == .own {
            await filmCard(ctx, film, app, hints, w, next: "Not now")
            try await filmPress(ctx, film, app, hints, w, "notNow") { try await clickOnCard(ctx, hints, w, "tour.card.notNow", film: film.video) }
          } else {
            await filmCard(ctx, film, app, hints, w, next: "Set up my browser (in Dew Agent's list)")
            // ("Set up my browser" in Dew Agent's list.)
            let prompt = "dewAgent.chat.example.setup"
            _ = await ctx.poll(timeout: 6) { E2EViewFrames.frame(prompt, in: w) != nil }
            try await filmPress(ctx, film, app, hints, w, "pickSetupPrompt", moments: [0.15, 0.5, 1.0, 2.0, 3.0]) {
              if let f = E2EViewFrames.frame(prompt, in: w) {
                film.video?.click(at: NSPoint(x: f.midX, y: f.midY))
                await E2EInput.click(at: NSPoint(x: f.midX, y: f.midY), in: w)
              } else {
                ctx.log("FILM \(film.variant): no \"Set up my browser\" in Dew Agent's list; picked through the tour instead")
                _ = hints.tourDewAgentSetupPicked(in: app)
              }
            }
            // The mock's setup asks its questions and waits for answers (the setup-dew-agent specs cover it): its end comes
            // as Apply or Not now would.
            if hints.tourStep == .dewAgentSetup {
              ctx.log("FILM \(film.variant): the setup is running (card hidden \(hints.tourCard?.hidden.description ?? "no card")); its end stood in")
              hints.send(.tourStepDone(.dewAgentSetup, performed: true))
            }
          }
        case .askDew:
          if hints.tourCard?.needsAI == true {
            if notNowWithAIOff {
              // Not now: AI stays off, and the tour goes to its last card, past Set Up with Dew.
              await filmCard(ctx, film, app, hints, w, next: "Not now")
              try await filmPress(ctx, film, app, hints, w, "notNow", moments: [0.15, 0.5, 1.0, 2.0]) {
                try await clickOnCard(ctx, hints, w, "tour.card.notNow", film: film.video)
              }
              try await wait(ctx, hints, "on to the last card, AI still off", timeout: 8) { hints.tourStep == .finale && !ai.isOn(.chat) }
            } else {
              await filmCard(ctx, film, app, hints, w, next: "Turn on AI")
              try await showMe("turnOnAI", moments: [0.15, 0.5, 1.0, 2.0])
              try await TipsE2E.turnOnAIInSettings(ctx, app, hints, ai)
            }
          } else if way == .own {
            await filmCard(ctx, film, app, hints, w, next: "Dew Agent's key")
            try await filmPress(ctx, film, app, hints, w, "key-toggleAssistant", moments: [0.15, 0.5, 1.0, 2.0]) {
              try await pressKey(ctx, env, w, .toggleAssistant, film: film.video)
            }
          } else {
            await filmCard(ctx, film, app, hints, w, next: "Show me")
            try await showMe(moments: [0.15, 0.5, 1.0, 2.0])
          }
        case .newPageAsk:
          _ = await ctx.poll(timeout: 6) { hints.tourCard?.hidden == false }
          if way == .own, let f = E2EViewFrames.frame("newPageSearch.mode.ask", in: w) {
            await filmCard(ctx, film, app, hints, w, next: "a click on New Page's Ask")
            try await filmPress(ctx, film, app, hints, w, "click-ask", moments: [0.15, 0.5, 1.0, 2.0]) {
              film.video?.click(at: NSPoint(x: f.midX, y: f.midY))
              await E2EInput.click(at: NSPoint(x: f.midX, y: f.midY), in: w)
            }
          } else {
            await filmCard(ctx, film, app, hints, w, next: "Show me")
            try await showMe("showMe-ask", moments: [0.15, 0.5, 1.0, 2.0])
          }
          _ = await ctx.poll(timeout: 6) { hints.tourStep != .newPageAsk || !hints.isTourRunning }
        case .lazySearch where way == .own:
          await filmCard(ctx, film, app, hints, w, next: "Lazy Search's key, type “page two”, Return")
          try await filmPress(ctx, film, app, hints, w, "key-lazySearch", moments: [0.15, 0.5]) { try await pressKey(ctx, env, w, .lazySearch, film: film.video) }
          let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
          let stage = try ctx.unwrap(app.currentWorkspace, "the stage workspace")
          try await filmPress(ctx, film, app, hints, w, "type-page-two-pick", moments: [0.4, 1.0]) {
            _ = try await pickPageTwo(ctx, system, w, playground: stage, film: film.video)
          }
        case .done where way == .own:
          await filmCard(ctx, film, app, hints, w, next: "Done's key")
          try await filmPress(ctx, film, app, hints, w, "key-done") { try await pressKey(ctx, env, w, .doneMainPage, film: film.video) }
        case .split where way == .own:
          await filmCard(ctx, film, app, hints, w, next: "Send to side's key")
          try await filmPress(ctx, film, app, hints, w, "key-sendToSide") { try await pressKey(ctx, env, w, .sendToSideView, film: film.video) }
        case .workspaceRow where way == .own:
          await filmCard(ctx, film, app, hints, w, next: "a click on what opens the workspaces")
          try await filmPress(ctx, film, app, hints, w, "click-openWorkspaces") {
            if let f = HintAnchors.visibleFrame(.workspaceRow, in: w) {
              film.video?.click(at: NSPoint(x: f.midX, y: f.midY))
              await E2EInput.click(at: NSPoint(x: f.midX, y: f.midY), in: w)
            } else {
              ctx.log("FILM \(film.variant): what opens the workspaces isn't on screen to click")
            }
          }
        case .workspaces where way == .own:
          if hints.tourCard?.away != true {
            if app.workspaceRow.isOn && !app.workspaceRow.isVisible
                && (hints.tourCard.map { HintText.spoken($0.bodyParts) } ?? "").contains("see them all") {
              await filmCard(ctx, film, app, hints, w, next: "click the box to open the workspaces")
              try await filmPress(ctx, film, app, hints, w, "click-openWorkspaces", moments: [0.15, 0.5, 1.0]) {
                if let f = HintAnchors.visibleFrame(.workspaceRow, in: w) {
                  film.video?.click(at: NSPoint(x: f.midX, y: f.midY))
                  await E2EInput.click(at: NSPoint(x: f.midX, y: f.midY), in: w)
                } else {
                  app.workspaceRow.iconClicked()
                }
              }
              _ = await ctx.poll(timeout: 4) { app.workspaceRow.isInteractive && hints.tourCard?.hidden == false }
            }
            await filmCard(ctx, film, app, hints, w, next: "⌘↓ (Next workspace)")
            try await filmPress(ctx, film, app, hints, w, "key-nextWorkspace", moments: [0.15, 0.5, 1.0]) {
              try await pressKey(ctx, env, w, .nextWorkspace, film: film.video)
            }
          } else {
            let shown = hints.tourCard?.keys ?? []
            let next = env.shortcuts.keycaps(for: .nextWorkspace), previous = env.shortcuts.keycaps(for: .previousWorkspace)
            let back: CommandID = shown.suffix(1) == next.suffix(1) ? .nextWorkspace : shown.suffix(1) == previous.suffix(1) ? .previousWorkspace : .previousWorkspace
            await filmCard(ctx, film, app, hints, w, next: "back to workspace (\(back))")
            try await filmPress(ctx, film, app, hints, w, "key-back-\(back)", moments: [0.15, 0.5, 1.0, 2.0]) { try await pressKey(ctx, env, w, back, film: film.video) }
          }
        case .workspaces where hints.tourCard?.away == true:
          // They went to another workspace themselves: Hop back comes back and goes on.
          await filmCard(ctx, film, app, hints, w, next: "Hop back")
          try await filmPress(ctx, film, app, hints, w, "hopBack", moments: [0.15, 0.5, 1.0, 1.6]) {
            try await clickOnCard(ctx, hints, w, "tour.card.hopBack", film: film.video)
          }
        case .workspaces:
          if app.workspaceRow.isOn && !app.workspaceRow.isVisible && hints.tourCard?.usesNextButton != true
              && (hints.tourCard.map { HintText.spoken($0.bodyParts) } ?? "").contains("see them all") {
            await filmCard(ctx, film, app, hints, w, next: "Show me (open workspace row)")
            try await showMe("showMe-openRow", moments: [0.15, 0.5, 1.0, 1.6])
            _ = await ctx.poll(timeout: 4) { app.workspaceRow.isInteractive && hints.tourCard?.hidden == false }
          }
          await filmCard(ctx, film, app, hints, w, next: "Next")
          try await showMe("next", moments: [0.15, 0.5, 1.0, 1.6])
          _ = await ctx.poll(timeout: 6) { hints.tourStep != .workspaces || !hints.isTourRunning }
        default:
          await filmCard(ctx, film, app, hints, w, next: "Show me")
          try await showMe()
        }
        // A step done says so on its card, with Next: read, then Next (no timer moves it on).
        let settled = await ctx.poll(timeout: 8) {
          !hints.isTourRunning || hints.tourStep != step || hints.tourCard?.result != nil || (hints.tourCard != before && hints.tourCard?.hidden == false)
        }
        if settled, hints.tourStep == step, hints.tourCard?.result != nil {
          // The person's own way: Return, unless a field has the keyboard (Dew Agent's input), where it's the field's.
          let byKey = way == .own && !(w.firstResponder is NSTextView)
          await filmCard(ctx, film, app, hints, w, next: byKey ? "Return" : "Next")
          try await filmPress(ctx, film, app, hints, w, byKey ? "return-next" : "next", moments: [0.15, 0.5, 1.0, 1.6]) {
            if byKey {
              film.video?.key("Return")
              E2EInput.pressNow(.returnKey, in: w)
            } else {
              try await clickOnCard(ctx, hints, w, "tour.card.next", film: film.video)
            }
          }
        }
        // The press moved the card on (another step, the sidebar's next part, Turn on AI's card asking again).
        let moved = await ctx.poll(timeout: 8) {
          // (A card saying its step's result is the same step, held for a beat: not yet moved on.)
          !hints.isTourRunning || hints.tourStep != step
            || (hints.tourCard != before && hints.tourCard?.hidden == false && hints.tourCard?.result == nil)
        }
        if !moved {
          ctx.log("FILM \(film.variant): \(step.rawValue) didn't move on after the person's press; Show me instead")
          if onCard(w, "tour.card.showMe") != nil {
            try await showMe("showMe-fallback")
            _ = await ctx.poll(timeout: 8) { !hints.isTourRunning || hints.tourStep != step }
          } else {
            hints.send(.tourStepDone(step, performed: false))
          }
        }
      }
    }

    /// Straight to `target`: the steps before it said done, as the person's own doing would.
    @MainActor func jumpTo(_ ctx: E2EContext, _ hints: HintSystem, _ target: TourStep) async {
      while hints.isTourRunning, let step = hints.tourStep, step != target, step != .finale {
        hints.send(.tourStepDone(step, performed: true))
        _ = await ctx.poll(timeout: 2) { !hints.isTourRunning || hints.tourStep != step }
      }
    }

    s.test("tips-variants: v1 fresh, row and Locked, AI on, Set Up with Dew kept: Show me and Next on every card, the setup's prompt picked",
           timeout: 360, requires: [.shellDriver, .fixtures]) { ctx in
      let (w, app, hints, env, film) = try await tourVariant(ctx, "v1", rowAndPinned: true, aiOn: true)
      ctx.expect(hints.setupFinished(cohort: .fresh, tour: true, dewAgentSetup: true), "the tour runs")
      try await wait(ctx, hints, "the first card", timeout: 8) { hints.tourCard?.step == TourStep.first && hints.tourCard?.hidden == false }
      try await driveTour(ctx, film, app, hints, w, env, way: .showMe)
      ctx.expect(!hints.isTourRunning, "it ran to its end")
    }

    s.test("tips-variants: v2 imported, row and Locked, AI off, Set Up with Dew kept: the person's own keys and clicks, Turn on AI, Not now, Return",
           timeout: 360, requires: [.shellDriver, .fixtures]) { ctx in
      let (w, app, hints, env, film) = try await tourVariant(ctx, "v2", rowAndPinned: true, aiOn: false)
      ctx.expect(hints.setupFinished(cohort: .imported, tour: true, dewAgentSetup: true), "the tour runs")
      try await wait(ctx, hints, "the first card", timeout: 8) { hints.tourCard?.step == TourStep.first && hints.tourCard?.hidden == false }
      try await driveTour(ctx, film, app, hints, w, env, way: .own)
      ctx.expect(!hints.isTourRunning, "it ran to its end")
    }

    s.test("tips-variants: v3 fresh, Classic sidebar (no row, no Locked), AI on, no Set Up with Dew: Show me throughout",
           timeout: 360, requires: [.shellDriver, .fixtures]) { ctx in
      let (w, app, hints, env, film) = try await tourVariant(ctx, "v3", rowAndPinned: false, aiOn: true)
      ctx.expect(hints.setupFinished(cohort: .fresh, tour: true, dewAgentSetup: false), "the tour runs")
      try await wait(ctx, hints, "the first card", timeout: 8) { hints.tourCard?.step == TourStep.first && hints.tourCard?.hidden == false }
      try await driveTour(ctx, film, app, hints, w, env, way: .showMe)
      ctx.expect(!hints.isTourRunning, "it ran to its end")
    }

    s.test("tips-variants: v7 AI off, Set Up with Dew kept: Not now on Ask Dew goes to the last card, AI still off",
           timeout: 360, requires: [.shellDriver, .fixtures]) { ctx in
      let (w, app, hints, env, film) = try await tourVariant(ctx, "v7", rowAndPinned: true, aiOn: false)
      ctx.expect(hints.setupFinished(cohort: .fresh, tour: true, dewAgentSetup: true), "the tour runs")
      try await wait(ctx, hints, "the first card", timeout: 8) { hints.tourCard?.step == TourStep.first && hints.tourCard?.hidden == false }
      await jumpTo(ctx, hints, .askDew)
      try await driveTour(ctx, film, app, hints, w, env, way: .showMe, notNowWithAIOff: true)
      ctx.expect(!hints.isTourRunning, "it ran to its end")
    }

    s.test("tips-variants: v4 a narrow window (no two-at-once step), Skip tour at Hop between them",
           timeout: 300, requires: [.shellDriver, .fixtures]) { ctx in
      let (w, app, hints, env, film) = try await tourVariant(ctx, "v4", rowAndPinned: true, aiOn: true, width: 900)
      ctx.expect(hints.setupFinished(cohort: .fresh, tour: true, dewAgentSetup: true), "the tour runs")
      try await wait(ctx, hints, "the first card", timeout: 8) { hints.tourCard?.step == TourStep.first && hints.tourCard?.hidden == false }
      try await driveTour(ctx, film, app, hints, w, env, way: .showMe, skipAt: .workspaces)
      // +3s timed post-skip review snapshot (follows +2s snapshot inside driveTour).
      await ctx.sleep(1)
      film.n += 1
      filmCapture(ctx, w, String(format: "v4-%02d-after-skip-3s", film.n))
      noteCard(ctx, film, app, hints, w, capture: "after skip", moment: "+3s", next: "")
    }

    s.test("tips-variants: v5 Hop between them, in the tour from Help: ⌘↓ first, then Hop back; and ⌘↓ first, then the key the card names",
           timeout: 300, requires: [.shellDriver, .fixtures]) { ctx in
      let (w, app, hints, env, film) = try await tourVariant(ctx, "v5", rowAndPinned: true, aiOn: true)
      // A workspace after the tour's, for ⌘↓ to reach.
      let d = try await ctx.shell().0
      let start = try ctx.unwrap(app.currentWorkspace, "the workspace the tour runs in")
      _ = try await ctx.workspace(d, "Tour v5 later", tree: [("later", [])])
      app.actions.goToWorkspace(start, userInitiated: false)
      for (round, way) in [TourWay.showMe, .own].enumerated() {
        env.run(.restartWalkthrough)
        try await wait(ctx, hints, "round \(round + 1): the first card", timeout: 8) { hints.tourCard?.step == TourStep.first && hints.tourCard?.hidden == false }
        await jumpTo(ctx, hints, .workspaces)
        try await wait(ctx, hints, "round \(round + 1): Hop's card", timeout: 8) { hints.tourCard?.step == .workspaces && hints.tourCard?.hidden == false }
        await filmCard(ctx, film, app, hints, w, next: "⌘↓ (Next workspace)")
        try await filmPress(ctx, film, app, hints, w, "key-nextWorkspace-first", moments: [0.15, 0.5, 1.0, 2.0]) {
          try await pressKey(ctx, env, w, .nextWorkspace)
        }
        ctx.log("FILM v5: ⌘↓ first went to \(app.currentWorkspace?.displayTitle ?? "?"); the card names \(hints.tourCard?.keys.joined() ?? "-")")
        try await driveTour(ctx, film, app, hints, w, env, way: way, stopAt: .askDew)
        hints.send(.tourSkip)
        try await wait(ctx, hints, "round \(round + 1): tour skipped") { !hints.isTourRunning && cardPanel(w) == nil }
      }
    }

    s.test("tips-variants: v6 a tour picked up again after a launch, mid-way",
           timeout: 300, requires: [.shellDriver, .fixtures]) { ctx in
      let (w, app, hints, env, film) = try await tourVariant(ctx, "v6", rowAndPinned: true, aiOn: true)
      ctx.expect(hints.setupFinished(cohort: .fresh, tour: true, dewAgentSetup: true), "the tour runs")
      try await wait(ctx, hints, "the first card", timeout: 8) { hints.tourCard?.step == TourStep.first && hints.tourCard?.hidden == false }
      try await driveTour(ctx, film, app, hints, w, env, way: .showMe, stopAt: .workspaces)
      hints.launched(ordinary: true)
      try await wait(ctx, hints, "the card says it picked up where it was", timeout: 8) { hints.tourCard?.resumed == true && hints.tourCard?.hidden == false }
      try await driveTour(ctx, film, app, hints, w, env, way: .showMe, skipAt: .workspaces)
    }

    s.test("tips-variants: v8 Ask Dew and Ask Dew on New Page, light with the person's own keys and clicks, dark with Show me",
           timeout: 300, requires: [.shellDriver, .fixtures]) { ctx in
      let (w, app, hints, env, film) = try await tourVariant(ctx, "v8", rowAndPinned: true, aiOn: true)
      let look = app.colorScheme
      ctx.onCleanup { app.colorScheme = look }
      for (scheme, way) in [(ColorSchemeSetting.light, TourWay.own), (.dark, .showMe)] {
        app.colorScheme = scheme
        env.run(.restartWalkthrough)
        try await wait(ctx, hints, "\(scheme.rawValue): the first card", timeout: 8) { hints.tourCard?.step == TourStep.first && hints.tourCard?.hidden == false }
        try await cardAtRest(ctx, w, "\(scheme.rawValue): the first card settled")
        await jumpTo(ctx, hints, .askDew)
        try await wait(ctx, hints, "\(scheme.rawValue): Ask Dew's card", timeout: 8) { hints.tourCard?.step == .askDew && hints.tourCard?.hidden == false }
        // (Drawn there too, its circle round the button: the card before it can still be up.)
        try await ctx.waitUntil("\(scheme.rawValue): it's at Ask Dew's button", timeout: 5) {
          guard let ring = HintPresenter.lastShown?.placement?.target, let button = HintAnchors.visibleFrame(.dewAgentButton, in: w),
                let height = w.contentView?.bounds.height else { return false }
          return ring.contains(CGPoint(x: button.midX, y: height - button.midY)) && HintPresenter.lastShown?.gliding == false
        }
        try await driveTour(ctx, film, app, hints, w, env, way: way)
        ctx.expect(!hints.isTourRunning, "\(scheme.rawValue): it ran to its end")
        app.rightPanel.showing = false
      }
    }

    // With Dew's animations off (and so with Reduce Motion), a step change is a fade: out where the card is, in at the
    // next step's place, with no jump after it's in (it came back at its old place, then jumped).
    s.test("tips: with animations off the card fades from one step to the next and doesn't jump once it's back",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let (app, hints) = try tips(ctx, used: 0)
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      _ = try await ctx.workspace(d, "Tips no motion home", tree: [("mine", [])])
      let animations = app.preferences.enableAnimations
      app.setBoolPreference(.enableAnimations, false)
      ctx.onCleanup {
        if hints.isTourRunning { hints.send(.tourSkip) }
        app.setBoolPreference(.enableAnimations, animations)
      }
      env.run(.restartWalkthrough)
      try await wait(ctx, hints, "the first card is up", timeout: 8) { hints.tourCard?.step == TourStep.first && hints.tourCard?.hidden == false }
      await jumpTo(ctx, hints, .done)
      try await wait(ctx, hints, "the Done card is on screen") {
        hints.tourCard?.step == .done && hints.tourCard?.hidden == false && onCard(w, "tour.card.showMe") != nil
      }
      try await clickOnCard(ctx, hints, w, "tour.card.showMe")
      try await wait(ctx, hints, "its result card, with Next") { hints.tourCard?.result != nil && onCard(w, "tour.card.next") != nil }
      try await nextGlides(ctx, app, hints, w)
    }

    s.test("tips: the sidebar closed during a step in it: the card asks for it back at its button, Open sidebar or its key brings the step back, and a peek counts as closed",
           timeout: 150, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let (app, hints) = try tips(ctx, used: 0)
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      let (wasFloating, wasShown) = (app.layout.leftPanelFloatingEnabled, app.layout.showLeftPanel)
      let wasClassic = app.preferences.classicSidebar
      ctx.onCleanup {
        if hints.isTourRunning { hints.send(.tourSkip) }
        app.layout.leftPanelFloatingEnabled = wasFloating
        app.layout.showLeftPanel = wasShown
        app.setBoolPreference(.classicSidebar, wasClassic)
      }
      // The workspaces as a row (Classic sidebar off): Hop's two beats, its header and then the open row.
      app.setBoolPreference(.classicSidebar, false)
      let t = try await ctx.workspace(d, "Tips sidebar closed home", tree: [("mine", []), ("ours", [])])
      // The person's own sidebar, docked: ⌘S hides it.
      app.layout.leftPanelFloatingEnabled = false
      app.layout.showLeftPanel = true
      // On video when asked for (`DEW_E2E_RECORD_VIDEO=1`): the card's words show only there.
      let film = E2EVideoRecorder.isRequested
        ? E2EWindowFilm(window: w, directory: ctx.artifactDirectory.appendingPathComponent("sidebar-closed-video")) : nil
      @MainActor func ringsAround(_ id: HintAnchorID) -> Bool {
        guard let ring = HintPresenter.lastShown?.placement?.target, let control = HintAnchors.visibleFrame(id, in: w),
              let height = w.contentView?.bounds.height else { return false }
        return ring.contains(CGPoint(x: control.midX, y: height - control.midY))
      }
      // The card at rest (holding and gliding done) at `id`, ringing it.
      @MainActor func atRest(_ id: HintAnchorID?) -> Bool {
        guard let id else { return false }
        return hints.tourCard?.anchor == id && hints.tourCard?.hidden == false && HintPresenter.lastShown?.holding == false
          && HintPresenter.lastShown?.gliding == false && ringsAround(id)
      }
      @MainActor func words() -> String { hints.tourCard.map { cardWords($0.bodyParts) } ?? "no card" }
      let ask = "Open the sidebar to go on."
      @MainActor func asksForSidebar(_ what: String, _ step: TourStep, title: String?) async throws {
        try await wait(ctx, hints, "\(what): the card rings the sidebar's button", timeout: 5) { atRest(.sidebarToggle) }
        ctx.expect(words().contains(ask), "\(what): it asks for the sidebar", words())
        ctx.expect(words().contains("Press") && hints.tourCard?.keys == app.keycaps(.toggleLeftPanel),
                   "\(what): it names the sidebar's own key", words())
        ctx.expect(HintPresenter.announced.last?.contains(ask) == true, "\(what): VoiceOver is told", HintPresenter.announced.last ?? "nothing")
        ctx.expectEqual(hints.tourCard?.title, title, "\(what): the step's title stays")
        ctx.expectEqual(hints.tourStep, step, "\(what): still the step")
        ctx.expect(onCard(w, "tour.card.openSidebar") != nil && onCard(w, "tour.card.skip") != nil
                     && onCard(w, "tour.card.showMe") == nil, "\(what): Open sidebar and Skip tour")
        // Nothing ringed where the hidden sidebar's control was left, by the window's left edge.
        let ring = HintPresenter.lastShown?.placement?.target
        ctx.expect(ring.map { $0.minX >= 0 } == true, "\(what): no ring off the window's edge", ring.map { "\($0)" } ?? "none")
        // Film reading hold (only when recording).
        if film != nil { await ctx.sleep(1.5) }
      }
      // The step back: the card goes to the step's control again as one card, with no Next.
      @MainActor func backToStep(_ what: String, _ step: TourStep, _ anchor: HintAnchorID?) async throws {
        try await wait(ctx, hints, "\(what): the card goes back to the step's control", timeout: 5) { atRest(anchor) }
        ctx.expect(!words().contains(ask), "\(what): the step's own words", words())
        ctx.expect(onCard(w, "tour.card.next") == nil && onCard(w, "tour.card.openSidebar") == nil, "\(what): no Next")
        ctx.expectEqual(hints.tourStep, step, "\(what): still the step")
        if film != nil { await ctx.sleep(1.5) }
      }
      // The person's own key for the sidebar (⌘← or ⌘S, by their layout): what the card names.
      let glyphs = ["command": "⌘", "shift": "⇧", "option": "⌥", "control": "⌃", "arrow.left": "←", "arrow.right": "→",
                    "arrow.up": "↑", "arrow.down": "↓"]
      let sidebarKey = app.keycaps(.toggleLeftPanel).map { glyphs[$0] ?? $0.uppercased() }.joined()
      @MainActor func closeWithKey(_ what: String) async throws {
        film?.mark(what)
        film?.key(sidebarKey)
        env.run(.toggleLeftPanel, keyboardShortcut: true)
        try await ctx.waitUntil("\(what): the sidebar is closed", timeout: 3) { !app.layout.showLeftPanel }
      }

      env.run(.restartWalkthrough)
      try await wait(ctx, hints, "the first card is up", timeout: 8) { hints.tourCard?.step == TourStep.first && hints.tourCard?.hidden == false }
      await jumpTo(ctx, hints, .done)
      try await wait(ctx, hints, "Done's card at its ✓", timeout: 8) {
        hints.tourCard?.step == .done && hints.tourCard?.result == nil && atRest(hints.tourCard?.anchor)
      }
      let done = (title: hints.tourCard?.title, anchor: hints.tourCard?.anchor)
      if film != nil { await ctx.sleep(1.5) }
      // The person's own page in front: Done's key isn't named (it would close their page), but the sidebar's is.
      let home = try ctx.unwrap(app.currentWorkspace, "the workspace the tour runs in")
      let mine = try ctx.unwrap(home.tabs.first { $0.id.uuidString == t["mine"] }, "the person's own page")
      app.actions.hints.automated { app.actions.goToTab(mine, userInitiated: false) }
      app.refreshDisplayedTabs(immediately: true)
      try await wait(ctx, hints, "their own page in front: Done's key isn't named") { hints.tourCard?.keys.isEmpty == true }

      // Done, the sidebar closed with its key: the card asks for it back at the top bar's button; the ✓ in the hidden
      // sidebar isn't in sight.
      try await closeWithKey("Done: the sidebar closed with its key")
      try await asksForSidebar("closed at Done", .done, title: done.title)
      ctx.expect(HintAnchors.visibleFrame(.practiceDoneButton, in: w) == nil, "the hidden sidebar's ✓ isn't in sight")
      ctx.capture(w, "tour-sidebar-closed-done")

      // A peek (the pointer at the window's left edge) is closed too: the card stays on the button, not on a sidebar
      // that goes again as the pointer heads for the card.
      film?.mark("Done: the pointer at the window's left edge (a peek)")
      let bounds = try ctx.unwrap(w.contentView, "content").bounds
      let mid = bounds.midY
      await E2EInput.hover(to: NSPoint(x: 1, y: mid), in: w)
      try await ctx.waitUntil("the sidebar peeks out", timeout: 3) { app.layout.showLeftPanel }
      await E2EInput.hover(to: NSPoint(x: 120, y: mid), in: w)
      _ = await ctx.poll(timeout: 0.6) {
        !app.layout.showLeftPanel || !atRest(.sidebarToggle) || onCard(w, "tour.card.openSidebar") == nil
      }
      ctx.expect(app.layout.showLeftPanel, "still peeking, the pointer on it")
      ctx.expect(atRest(.sidebarToggle) && onCard(w, "tour.card.openSidebar") != nil, "a peek: the card still asks for the sidebar")

      // Open sidebar: the sidebar is out for good (the pointer leaving it doesn't hide it), and the card goes back to
      // the ✓.
      film?.mark("Done: Open sidebar pressed")
      try await clickOnCard(ctx, hints, w, "tour.card.openSidebar", film: film)
      try await backToStep("Open sidebar at Done", .done, done.anchor)
      await E2EInput.hover(to: NSPoint(x: bounds.midX, y: mid), in: w)
      _ = await ctx.poll(timeout: 0.6) { !app.layout.showLeftPanel || !atRest(done.anchor) }
      ctx.expect(app.layout.showLeftPanel, "Open sidebar keeps it out: the pointer leaving it doesn't hide it")
      ctx.expect(atRest(done.anchor), "the card stays at the ✓")

      // Hop between them, closed with its key and opened with it again.
      await jumpTo(ctx, hints, .workspaces)
      try await wait(ctx, hints, "Hop's card at its control", timeout: 8) {
        hints.tourCard?.step == .workspaces && hints.tourCard?.result == nil && atRest(hints.tourCard?.anchor)
      }
      let hop = (title: hints.tourCard?.title, anchor: hints.tourCard?.anchor)
      try await closeWithKey("Hop: the sidebar closed with its key")
      try await asksForSidebar("closed at Hop", .workspaces, title: hop.title)
      film?.mark("Hop: opened again with its key")
      film?.key(sidebarKey)
      env.run(.toggleLeftPanel, keyboardShortcut: true)
      try await backToStep("opened again with its key at Hop", .workspaces, hop.anchor)

      // Hop's Beat 2 (Show me opens the row), closed and opened again: VoiceOver hears the ask once. The row closed with
      // the sidebar, so the card comes back at Beat 1 on the box, asking them to open it (the tour doesn't open it for
      // them), heard once, and Beat 2 isn't said again.
      try await clickOnCard(ctx, hints, w, "tour.card.showMe", film: film)
      try await wait(ctx, hints, "Hop's Beat 2: the card at rest on the open row", timeout: 6) {
        hints.tourCard?.rowOpen == true && atRest(.workspaceRow)
      }
      let beat1 = "icon to see them all", beat2 = hopRowWords()
      ctx.expect(words().contains(beat2), "Hop's Beat 2: its words", words())
      let heardBefore = HintPresenter.announced.count
      try await closeWithKey("Hop's Beat 2: the sidebar closed with its key")
      try await asksForSidebar("closed at Hop's Beat 2", .workspaces, title: hop.title)
      _ = await ctx.poll(timeout: 0.6) {
        HintPresenter.announced.dropFirst(heardBefore).filter { $0.contains(ask) }.count > 1
      }
      let asks = HintPresenter.announced.dropFirst(heardBefore).filter { $0.contains(ask) }
      ctx.expect(asks.count == 1, "closed at Hop's Beat 2: VoiceOver hears the ask once", asks.joined(separator: " | "))
      let heardAsk = HintPresenter.announced.count
      film?.mark("Hop's Beat 2: opened again with its key")
      film?.key(sidebarKey)
      env.run(.toggleLeftPanel, keyboardShortcut: true)
      try await wait(ctx, hints, "opened again at Hop's Beat 2: the card back at Beat 1 on the box", timeout: 6) {
        hints.tourCard?.rowOpen == false && atRest(.workspaceRow) && words().contains(beat1)
      }
      ctx.expect(!app.workspaceRow.isVisible, "opened again at Hop's Beat 2: the row stays closed for them to open")
      _ = await ctx.poll(timeout: 0.6) {
        let heardNow = Array(HintPresenter.announced.dropFirst(heardAsk))
        return heardNow.filter { $0.contains(beat1) }.count > 1 || heardNow.contains { $0.contains(beat2) }
      }
      let heard = Array(HintPresenter.announced.dropFirst(heardAsk))
      ctx.expect(heard.filter { $0.contains(beat1) }.count == 1 && !heard.contains { $0.contains(beat2) },
                 "opened again at Hop's Beat 2: VoiceOver hears Beat 1 once, and not Beat 2 again", heard.joined(separator: " | "))
      if film != nil { await ctx.sleep(1.5) }
      if let film { ctx.log("FILM sidebar-closed: \(try await film.finish()) frames") }
      hints.send(.tourSkip)
    }

    // Gone to another workspace themselves during the Workspaces step: the card waits there, ringing the starting workspace
    // in the bottom bar, and its one button, Hop back, comes back and goes on, with no practice credit.
    s.test("tips: in another workspace the Workspaces card rings the way back in the bottom bar, and Hop back returns and goes on",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let (app, hints) = try tips(ctx, used: 0)
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      try workspaceRowOn(ctx, app)
      _ = try await ctx.workspace(d, "Tips hop past", tree: [("past", [])])
      let other = try await ctx.workspace(d, "Tips hop elsewhere", tree: [("other", [])])
      _ = try await ctx.workspace(d, "Tips hop home", tree: [("mine", [])])
      let home = try ctx.unwrap(app.currentWorkspace, "home")
      let elsewhere = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == other.ws }, "the other workspace")
      ctx.onCleanup {
        if hints.isTourRunning { hints.send(.tourSkip) }
        app.rightPanel.showing = false
      }
      env.run(.restartWalkthrough)
      try await wait(ctx, hints, "the first card is up", timeout: 8) { hints.tourCard?.step == TourStep.first && hints.tourCard?.hidden == false }
      await jumpTo(ctx, hints, .workspaces)
      try await wait(ctx, hints, "the Workspaces card is up") { hints.tourCard?.step == .workspaces && hints.tourCard?.hidden == false }
      app.actions.goToWorkspace(elsewhere)
      try await wait(ctx, hints, "the card there has Hop back, and no Show me", timeout: 6) {
        app.currentWorkspace === elsewhere && hints.tourCard?.away == true && hints.tourCard?.hidden == false
          && onCard(w, "tour.card.hopBack") != nil && onCard(w, "tour.card.showMe") == nil
      }
      ctx.expectEqual(hints.tourCard?.anchor, .homeWorkspaceTile, "it rings the way back")
      ctx.expect(E2EViewFrames.frame("sidebar.bottomWorkspace.\(home.id.uuidString)", in: w) != nil, "the starting workspace is in the bottom bar")
      let said = hints.tourCard.map { HintText.spoken($0.bodyParts) } ?? ""
      ctx.expect(said.contains("Your last one waits in the bar below"), "and says where it is", said)
      ctx.capture(w, "tips hopped to another workspace")
      // One step past it in a narrow sidebar, the bar has room for the current one and the next: it isn't there to click.
      let width = app.layout.leftPanelWidth
      ctx.onCleanup { app.layout.leftPanelWidth = width }
      let past = try ctx.unwrap(WorkspaceRing.around(home, in: app.library)[1], "the workspace after it")
      app.layout.leftPanelWidth = LayoutState.minLeftPanelWidth
      app.actions.goToWorkspace(past)
      @MainActor func cardSays(_ words: String) -> Bool { hints.tourCard.map { HintText.spoken($0.bodyParts).contains(words) } ?? false }
      try await wait(ctx, hints, "out of the narrow bar, the card doesn't say it's there", timeout: 6) {
        E2EViewFrames.frame("sidebar.bottomWorkspace.\(home.id.uuidString)", in: w) == nil && cardSays("Click your starting workspace")
      }
      app.layout.leftPanelWidth = width
      try await wait(ctx, hints, "with room again, it does", timeout: 6) { cardSays("Your last one waits in the bar below") }
      _ = await ctx.poll(timeout: 2.6) { hints.tourCard?.away != true || hints.tourStep != .workspaces }
      ctx.expect(hints.tourCard?.away == true && hints.tourStep == .workspaces, "nothing moves it on by itself")
      try await clickOnCard(ctx, hints, w, "tour.card.hopBack")
      try await wait(ctx, hints, "Hop back came back and went straight on to Ask Dew", timeout: 6) {
        app.currentWorkspace === home && hints.tourStep == .askDew && hints.tourCard?.step == .askDew && hints.tourCard?.hidden == false
      }
      ctx.expect(hints.tourCard?.result == nil, "with no result card: Hop back was the go-ahead")
      ctx.expect(!hints.ledger.tour.practiced.contains(.workspaces), "the card brought them back: no practice credit")
    }

    // The list look (`WorkspaceRowLayout`): Hop between them's two beats, on the box and then on the open list, light
    // and dark, captured with the card. The card rings the whole list at rest.
    s.test("tips: with the workspace list, Hop between them asks on the box and then rings the open list",
           timeout: 150, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let (app, hints) = try tips(ctx, used: 0)
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      try workspaceRowOn(ctx, app)
      let layout = WorkspaceRowLayout.shared
      let wasList = layout.isList
      layout.isList = true
      app.workspaceRow?.planChanged()
      let (scheme, appearance) = (app.preferences.colorScheme, NSApp.appearance)
      ctx.onCleanup {
        if hints.isTourRunning { hints.send(.tourSkip) }
        layout.isList = wasList
        app.workspaceRow?.planChanged()
        app.preferences.colorScheme = scheme
        NSApp.appearance = appearance
      }
      let named: [(String, String)] = [("Side projects", "🔥"), ("YC", "🟧"), ("Work", "🧑‍💻"), ("Reading", "📖"),
                                       ("Robots", "🤖"), ("Garden", "🌿"), ("Playful Picasso", "🎨")]
      for (i, (title, icon)) in named.enumerated() {
        let made = try await ctx.workspace(d, "Tour list \(i)", tree: [("t\(i)", [])])
        let ws = try ctx.unwrap(WorkspaceRowSlots.regular(app).first { $0.id.uuidString == made.ws }, "workspace \(title)")
        app.actions.editWorkspace(ws, title: title, icon: icon)
      }
      // The tour runs in the last one made (current): Playful Picasso.
      let home = try ctx.unwrap(app.currentWorkspace, "home")
      ctx.expectEqual(home.title, "Playful Picasso", "the tour's workspace")
      @MainActor func ringsAround(_ id: HintAnchorID) -> Bool {
        guard let ring = HintPresenter.lastShown?.placement?.target, let control = HintAnchors.visibleFrame(id, in: w),
              let height = w.contentView?.bounds.height else { return false }
        return ring.contains(CGPoint(x: control.midX, y: height - control.midY))
      }
      @MainActor func atRest(_ id: HintAnchorID) -> Bool {
        hints.tourCard?.anchor == id && hints.tourCard?.hidden == false && HintPresenter.lastShown?.holding == false
          && HintPresenter.lastShown?.gliding == false && ringsAround(id)
      }
      env.run(.restartWalkthrough)
      try await wait(ctx, hints, "the first card is up", timeout: 8) { hints.tourCard?.step == TourStep.first && hints.tourCard?.hidden == false }
      await jumpTo(ctx, hints, .workspaces)
      try await wait(ctx, hints, "Hop's first beat on the box", timeout: 8) {
        hints.tourCard?.step == .workspaces && hints.tourCard?.rowOpen == false && atRest(.workspaceRow)
      }
      try await cardAtRest(ctx, w, "tour list hop beat1 settled", withConnector: true)
      keepWithCard(ctx, w, "tour-list-hop-beat1-light")
      try await clickOnCard(ctx, hints, w, "tour.card.showMe")
      try await wait(ctx, hints, "Hop's second beat: the card at rest on the open list", timeout: 6) {
        hints.tourCard?.rowOpen == true && atRest(.workspaceRow)
      }
      let list = try ctx.unwrap(app.workspaceRow?.rowFrameInWindow, "the open list")
      let ring = try ctx.unwrap(HintPresenter.lastShown?.placement?.target, "the card's ring")
      ctx.log("list \(list), ring \(ring)")
      ctx.expect(ring.height >= list.height - 1, "the ring takes in the whole list", "\(ring) \(list)")
      let said = hints.tourCard.map { HintText.spoken($0.bodyParts) } ?? ""
      ctx.expect(said.contains("by name") && said.contains("Click one to switch"), "it says the list shows them by name", said)
      try await cardAtRest(ctx, w, "tour list hop beat2 light settled", withConnector: true)
      keepWithCard(ctx, w, "tour-list-hop-beat2-light")
      app.preferences.colorScheme = .dark
      NSApp.appearance = NSAppearance(named: .darkAqua)
      try await self.waitAppearance(ctx, in: w, dark: true)
      try await cardAtRest(ctx, w, "tour list hop beat2 dark settled", withConnector: true)
      keepWithCard(ctx, w, "tour-list-hop-beat2-dark")
    }

    // A tip told someone on Classic shortcuts to press ⇧→. Classic's "Always the website" keeps a key with
    // no ⌘ / ⌥ / ⌃ for the page while it has the keyboard, so the cards and tips name the click or drag instead
    // (`ShortcutStore.isOffOverPages`), VoiceOver's words too; a ⌘ key the command has stays. Modern is unchanged.
    s.test("tips: under Always the website the cards and tips name no key a page keeps, and Modern's keep theirs",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let (app, hints) = try tips(ctx, used: 0)
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      let ai = try ctx.unwrap(app.backend?.ai, "AI controls")
      let saved = env.settings.settings, wasOn = ai.enabled, chatWasOn = ai.isSwitchedOn(.chat)
      _ = try await ctx.workspace(d, "Tips keys home", tree: [("mine", [])])
      ctx.onCleanup {
        if hints.isTourRunning { hints.send(.tourSkip) }
        env.settings.settings = saved
        env.shortcuts.rebuild()
        ai.enabled = wasOn
        ai.set(.chat, on: chatWasOn)
        app.rightPanel.showing = false
      }
      ai.enabled = true
      ai.set(.chat, on: true)
      let number = w.windowNumber
      @MainActor func card(_ hint: HintID) throws -> (said: String, keys: [String]) {
        let model = try ctx.unwrap(hints.cardModel(hint, token: 1, window: number), "\(hint)'s card")
        return (HintText.spoken(model.bodyParts), model.keys)
      }
      @MainActor func compact(_ hint: HintID, _ command: CommandID? = nil) -> [String]? {
        guard let definition = HintCatalog.definition(hint) else { return nil }
        return hints.words(definition.copy, command: command ?? definition.command, hint: hint)?.keys
      }
      @MainActor func tourCard(_ step: TourStep) async throws -> (said: String, keys: [String])? {
        await jumpTo(ctx, hints, step)
        guard hints.tourStep == step else { ctx.log("no \(step.rawValue) step in this window"); return nil }
        try await wait(ctx, hints, "the \(step.rawValue) card is up") { hints.tourCard?.step == step && hints.tourCard?.hidden == false }
        let model = try ctx.unwrap(hints.tourCard, "\(step.rawValue)'s card")
        return (HintText.spoken(model.bodyParts), model.keys)
      }

      // A key shown is never one the page keeps: no single key (⇧ or none) under "Always the website".
      func single(_ keys: [String]) -> Bool { !keys.isEmpty && !keys.contains { ["command", "option", "control"].contains($0) } }
      // Classic with its own clash option (Always the website); Modern with it picked by hand; Modern as it comes.
      for (mode, preference) in [(ShortcutMappingMode.classic, ShortcutModePreference.preferWebsite), (.modern, .preferWebsite),
                                 (.modern, CommandSettings.defaultShortcutPreference(for: .modern))] {
        let website = preference == .preferWebsite
        let label = "\(mode.title), \(preference)"
        try await ctx.step(label) {
          env.setMappingMode(mode)
          env.settings.settings.shortcutPreference = preference
          env.settings.settings.enableSingleKeyShortcuts = true
          var shown: [(String, said: String?, keys: [String])] = []

          env.run(.restartWalkthrough)
          try await wait(ctx, hints, "the first card is up", timeout: 8) { hints.tourCard?.step == TourStep.first && hints.tourCard?.hidden == false }
          // (Two things at once is a dormant step the tour passes over, its tip teaching it: its card as a UI scenario
          // shows it, below.)
          for step in [TourStep.lazySearch, .done, .workspaces, .askDew] {
            if let card = try await tourCard(step) { shown.append(("tour \(step.rawValue)", card.said, card.keys)) }
          }
          hints.send(.tourSkip)
          try await wait(ctx, hints, "the tour is over") { !hints.isTourRunning }
          let split = hints.tourModel(.split, cohort: .fresh, resumed: false, hidden: false, window: number)
          shown.append(("tour \(TourStep.split.rawValue)", HintText.spoken(split.bodyParts), split.keys))
          for hint in [HintID.focus, .overview, .findPage, .markDone, .split, .tidy] {
            let tip = try card(hint)
            shown.append(("\(hint)", tip.said, tip.keys))
          }
          for (name, keys) in [("cheatSheet", compact(.cheatSheet)), ("shortcut L", compact(.shortcut, .copyLinkMainPage)),
                               ("shelves", compact(.shelves)), ("\(HintID.askDew)", compact(.askDew)),
                               ("\(HintID.tourSkipped)", compact(.tourSkipped)), ("\(HintID.recentPages)", compact(.recentPages))] {
            if let keys { shown.append((name, nil, keys)) }
          }

          if website {
            for (name, said, keys) in shown {
              ctx.expect(!single(keys), "\(label) \(name): no key a page keeps", keys.joined(separator: " "))
              if keys.isEmpty, let said { ctx.expect(!said.contains("Press"), "\(label) \(name): names the click, not a key", said) }
            }
          }
          @MainActor func keys(_ name: String) -> [String]? { shown.first { $0.0 == name }?.keys }
          @MainActor func said(_ name: String) -> String { shown.first { $0.0 == name }?.said ?? "" }
          switch (mode, website) {
          case (.classic, _):
            // New Page's ⌘T, then Lazy Search's own key over a page when one works there (not ⌘T again).
            let lazyKeys = keys("tour \(TourStep.lazySearch.rawValue)") ?? []
            let ownKey = env.shortcuts.keycaps(for: .lazySearch)
            ctx.expectEqual(Array(lazyKeys.prefix(2)), ["command", "t"], "Classic: New Page's ⌘T first")
            ctx.expectEqual(Array(lazyKeys.dropFirst(2)), ownKey == ["command", "t"] ? [] : ownKey, "Classic: then Lazy Search's own key, if any")
            ctx.expect(keys("tour \(TourStep.split.rawValue)")?.isEmpty == false, "Classic: Two things at once names a key that works over a page")
          case (.modern, true):
            ctx.expectEqual(keys("tour \(TourStep.split.rawValue)"), [], "Modern, Always the website: ⇧→ stays the page's, so no key")
            ctx.expect(said("tour \(TourStep.split.rawValue)").hasSuffix("Drag this page to the right side."), "it names the drag", said("tour \(TourStep.split.rawValue)"))
            ctx.expectEqual(keys("tour \(TourStep.askDew.rawValue)"), [], "Modern, Always the website: A stays the page's")
            ctx.expect(said("\(HintID.focus)").hasSuffix("Click Focus above."), "Focus names its button", said("\(HintID.focus)"))
            // New Page's ⌘T, then Lazy Search's own key over a page that pages don't keep (⌘J), not Space.
            let quick = env.shortcuts.keycaps(for: .lazySearch)
            // Find page names Lazy Search's key over a page (⌘J); New Page's ⌘T only when Lazy Search has none.
            ctx.expectEqual(keys("\(HintID.findPage)"), quick.isEmpty ? ["command", "t"] : quick,
                            "Find page: Space stays the page's, so Lazy Search's key that works over a page")
            ctx.expectEqual(keys("tour \(TourStep.lazySearch.rawValue)"), ["command", "t"] + (quick == ["command", "t"] ? [] : quick),
                            "Lazy Search's step: Space stays the page's, so New Page's ⌘T and Lazy Search's key that works over a page")
            ctx.expect(quick != ["space"], "Always the website: Lazy Search's key named is never Space", quick.joined(separator: " "))
            ctx.expectEqual(keys("\(HintID.markDone)"), ["command", "d"], "Mark done: D stays the page's, so its ⌘D")
            ctx.log("Tidy: \(said("\(HintID.tidy)")) [\(keys("\(HintID.tidy)")?.joined(separator: " ") ?? "")]")
            ctx.expectEqual(keys("\(HintID.askDew)"), [], "the Ask Dew tip: A stays the page's")
            ctx.expectEqual(compact(.cheatSheet), nil, "the cheat sheet's tip shows only with a key")
            ctx.expectEqual(compact(.shortcut, .copyLinkMainPage), nil, "Faster with a shortcut shows only with a key")
          default:
            ctx.expectEqual(keys("tour \(TourStep.split.rawValue)"), ["shift", "arrow.right"], "Modern: ⇧→")
            ctx.expect(said("tour \(TourStep.split.rawValue)").contains("Press shift arrow.right"), "VoiceOver says the key", said("tour \(TourStep.split.rawValue)"))
            ctx.expectEqual(keys("tour \(TourStep.askDew.rawValue)"), ["a"], "Modern: A")
            ctx.expectEqual(keys("tour \(TourStep.lazySearch.rawValue)"), ["command", "t", "space"], "Modern: New Page's ⌘T, then Space over any page")
            ctx.expectEqual(keys("\(HintID.focus)"), ["f"], "Modern: F")
            ctx.expectEqual(keys("\(HintID.markDone)"), ["d"], "Modern: Mark done's D")
            ctx.expectEqual(compact(.cheatSheet), ["c"], "Modern: the cheat sheet's C")
          }
        }
      }
    }

    // The Create tip's card at the sidebar's "+", then the + menu opened under it, composed as on screen, in each popover
    // capture look (`DEW_E2E_POPOVER_LOOKS`): the card's glass and the menu's glass side by side, for the popover glass
    // before/after diffs.
    s.test("tips-create-menu: the Create tip's card, then the + menu opened under it",
           timeout: 300, requires: [.shellDriver, .fixtures, .captures]) { ctx in
      if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
      let (d, w) = try await ctx.shell()
      let (app, hints) = try tips(ctx)
      let wasClassic = app.preferences.classicSidebar
      ctx.onCleanup {
        hints.showForScenario(card: nil)
        app.setBoolPreference(.classicSidebar, wasClassic)
      }
      app.setBoolPreference(.classicSidebar, false)
      try workspaceRowOn(ctx, app)
      let tree = try await ctx.workspace(d, "Create tip", tree: [("a", [])])
      let ws = try ctx.unwrap(UUID(uuidString: tree.ws).flatMap { app.library.workspace(withID: $0) }, "workspace")
      try await ctx.env.ensureForeground(w)
      let looks = PopoverGlassLooks(ctx, app, d, home: ws)
      @MainActor func menuWindow() -> NSWindow? {
        NSApp.windows.first { $0 !== w && $0.isVisible && E2EViewFrames.frame("sidebar.createMenu", in: $0) != nil }
      }
      var tok = 9000
      for style in PopoverGlassLook.selected(incognito: false) {
        try await looks.apply(style)
        tok += 1
        let name = "tips-create-menu-\(style.name)"
        let model = try ctx.unwrap(hints.cardModel(.sidebarCreate, token: tok, window: w.windowNumber), "\(name): the Create tip's card")
        hints.showForScenario(card: model)
        let shown = await ctx.poll(timeout: 3) { cardPanel(w) != nil }
        ctx.expect(shown, "\(name): the Create tip's card shows")
        try await cardAtRest(ctx, w, "\(name) card settled")
        filmCapture(ctx, w, "\(name)-card")
        let plus = try await ctx.visibleControl("sidebar.create", in: w, "the sidebar's corner +")
        await E2EInput.hover(to: NSPoint(x: plus.midX, y: plus.midY), in: w)
        await E2EInput.click(at: NSPoint(x: plus.midX, y: plus.midY), in: w)
        try await ctx.waitUntil("\(name): the + menu opens", timeout: 3) { menuWindow() != nil }
        let menu = try ctx.unwrap(menuWindow(), "the + menu's window")
        try await self.windowAtRest(ctx, "\(name) menu settled", in: menu)
        let windows = [menu] + [cardPanel(w)].compactMap { $0 } + [w]
        if let both = PopoverGlassProbe.composite(windows, always: true), let png = E2ECapture.pngData(both) {
          _ = ctx.attach(png, name: E2EContext.slug("\(name)-menu") + ".png")
        } else {
          ctx.log("\(name): no composite of the menu over the card here")
        }
        _ = ctx.capture(menu, "popover-\(name)-menu")
        await E2EInput.press(.escape, in: menu)
        try await ctx.waitUntil("\(name): Esc closes the + menu", timeout: 3) { menuWindow() == nil }
        hints.showForScenario(card: nil)
        _ = await ctx.poll(timeout: 2) { cardPanel(w) == nil }
      }
    }

    s.test("tips-gallery: every tip captured in light and dark", timeout: 240, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let (app, hints) = try tips(ctx)
      let wasClassic = app.preferences.classicSidebar
      let wasScheme = app.preferences.colorScheme
      let wasAppearance = NSApp.appearance
      let frame = w.frame
      ctx.onCleanup {
        hints.showForScenario(card: nil)
        hints.showForScenario(compact: nil, in: app)
        app.setBoolPreference(.classicSidebar, wasClassic)
        app.preferences.colorScheme = wasScheme
        NSApp.appearance = wasAppearance
        app.updatePalette()
        w.setFrame(frame, display: true)
      }
      app.setBoolPreference(.classicSidebar, false)
      let screen = w.screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
      let wide = max(frame.width, min(1240, screen.width - 20))
      w.setFrame(NSRect(x: max(screen.minX, min(frame.minX, screen.maxX - wide)), y: frame.minY, width: wide, height: max(frame.height, 760)), display: true)
      let pageNames = [
        "PR 812: sync fix – GitHub",
        "PR 815: import tabs – GitHub",
        "PR 820: sidebar – GitHub",
        "Q4 Roadmap – Figma",
        "Standup notes – Docs",
      ]
      let ws = try await ctx.workspace(d, "Work", tree: pageNames.map { ($0, []) })
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws.ws) }
      if let workspace = app.library.workspaces.first(where: { $0.id.uuidString == ws.ws }) {
        let primaryTabs = workspace.tabs.filter { $0.parent == nil && !$0.isNewPage }
        for (tab, title) in zip(primaryTabs, pageNames) { app.actions.renameTab(tab, as: title) }
        if let first = primaryTabs.first { app.actions.goToTab(first, userInitiated: false) }
      }
      app.refreshDisplayedTabs(immediately: true)
      try await self.windowAtRest(ctx, "gallery workspace settled", in: w)

      let skipInRegularWorkspace: Set<HintID> = [.siteSearch, .hindsight, .mediaPlayer]
      var tok = 8000
      for dark in [false, true] {
        let mode = dark ? "dark" : "light"
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        app.preferences.colorScheme = dark ? .dark : .light
        app.updatePalette()
        try await self.waitAppearance(ctx, in: w, dark: dark)
        for (idx, def) in HintCatalog.all.enumerated() where !skipInRegularWorkspace.contains(def.id) {
          tok += 1
          let num = String(format: "%02d", idx + 1)
          let name = "tip-\(mode)-\(num)-\(def.id.rawValue)"
          if def.style != .compact {
            guard let model = hints.cardModel(def.id, token: tok, window: w.windowNumber) else {
              ctx.expect(false, "GALLERY nil model for \(name)")
              continue
            }
            hints.showForScenario(card: model)
            let shown = await ctx.poll(timeout: 3) { cardPanel(w) != nil }
            ctx.expect(shown, "GALLERY card panel appeared for \(name)")
            if def.id == .markDone {
              ctx.expect(hints.cardDoneRow != nil, "markDone reveals the active row's ✓ button")
              let doneMounted = await ctx.poll(timeout: 2) { HintAnchors.visibleFrame(.practiceDoneButton, in: w) != nil }
              ctx.expect(doneMounted, "markDone ✓ button anchor mounted on the active row")
            }
            try await cardAtRest(ctx, w, "\(name) settled")
            filmCapture(ctx, w, name)
            hints.showForScenario(card: nil)
            _ = await ctx.poll(timeout: 2) { cardPanel(w) == nil }
            try await self.windowAtRest(ctx, "\(name) dismissed", in: w)
          } else {
            hints.showForScenario(compact: def.id, in: app)
            let shown = await ctx.poll(timeout: 3) { hints.footerCard?.hint == def.id }
            ctx.expect(shown, "GALLERY footer strip appeared for \(name)")
            try await self.sidebarAtRest(ctx, "\(name) footer settled", in: w)
            filmCapture(ctx, w, name)
            hints.showForScenario(compact: nil, in: app)
            _ = await ctx.poll(timeout: 2) { hints.footerCard == nil }
            try await self.sidebarAtRest(ctx, "\(name) footer dismissed", in: w)
          }
        }
      }
    }

    s.test("tips-glass-proof: live MaxGlass blur, tint parity, Magic, Incognito, Custom, solid fallback, tour, and Lazy Search side tip",
           timeout: 240, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let (app, hints) = try tips(ctx)
      let wasClassic = app.preferences.classicSidebar
      let wasScheme = app.preferences.colorScheme
      let wasCustom = app.preferences.customTheme
      let wasAppearance = NSApp.appearance
      let wasGlassFrame = app.palette.glassFrame
      let frame = w.frame
      let previousWorkspace = app.currentWorkspace
      var extraOverlays: [NSView] = []
      var postedToasts: [String] = []
      ctx.onCleanup {
        for v in extraOverlays { v.removeFromSuperview() }
        for id in postedToasts { app.toasts.dismiss(id: id) }
        hints.showForScenario(card: nil)
        hints.showForScenario(tour: nil)
        hints.showForScenario(compact: nil, in: app)
        if hints.isTourRunning { hints.send(.tourSkip) }
        app.commandSystem?.env.modals.dismiss()
        if let previousWorkspace, app.library.workspaces.contains(previousWorkspace) {
          app.actions.hints.automated { app.actions.goToWorkspace(previousWorkspace, userInitiated: false) }
        }
        app.setBoolPreference(.classicSidebar, wasClassic)
        app.preferences.colorScheme = wasScheme
        app.customTheme = wasCustom
        NSApp.appearance = wasAppearance
        app.updatePalette()
        app.palette.glassFrame = wasGlassFrame
        w.setFrame(frame, display: true)
      }
      app.setBoolPreference(.classicSidebar, false)
      let screen = w.screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
      let wide = min(1440, screen.width - 10)
      w.setFrame(NSRect(x: max(screen.minX, min(frame.minX, screen.maxX - wide)), y: frame.minY,
                        width: max(frame.width, wide), height: max(frame.height, min(840, screen.height - 10))), display: true)
      let ws = try await ctx.workspace(d, "GlassProof", tree: [("PR 812: sync fix – GitHub", []), ("Q4 Roadmap – Figma", [])])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws.ws) }
      try await self.windowAtRest(ctx, "glass proof workspace settled", in: w)

      @MainActor func logRect(_ label: String, panel: NSWindow? = nil, toastID: String? = nil, extraFrameID: String? = nil) {
        var parts = ["name=\(label)", "win=\(Int(w.frame.width))x\(Int(w.frame.height))", "scale=\(w.backingScaleFactor)"]
        if let panel {
          let f = w.convertFromScreen(panel.frame)
          parts.append("panel=\(Int(f.minX)),\(Int(f.minY)),\(Int(f.width)),\(Int(f.height))")
        }
        if let toastID, let tf = E2EViewFrames.frame("toast.\(toastID)", in: w) {
          parts.append("toast=\(Int(tf.minX)),\(Int(tf.minY)),\(Int(tf.width)),\(Int(tf.height))")
        }
        if let extraFrameID, let ef = E2EViewFrames.frame(extraFrameID, in: w) {
          parts.append("\(extraFrameID)=\(Int(ef.minX)),\(Int(ef.minY)),\(Int(ef.width)),\(Int(ef.height))")
        }
        ctx.log("GLASS_PROOF " + parts.joined(separator: " "))
      }

      @MainActor func showFindCard(_ tok: Int) async -> NSWindow? {
        guard let model = hints.cardModel(.findPage, token: tok, window: w.windowNumber) else { return nil }
        hints.showForScenario(card: model)
        _ = await ctx.poll(timeout: 3) { cardPanel(w) != nil }
        _ = await ctx.poll(timeout: 4) {
          guard let presenter = HintPresenter.lastShown, let panel = cardPanel(w), let view = panel.contentView else { return false }
          return presenter.stage == .shown && !presenter.holding && !presenter.gliding && panel.alphaValue >= 0.99 && Self.layersAtRest(in: view)
        }
        return cardPanel(w)
      }

      @MainActor func clearCard() async {
        hints.showForScenario(card: nil)
        _ = await ctx.poll(timeout: 2) { cardPanel(w) == nil }
        _ = await ctx.poll(timeout: 3) { w.contentView.map { Self.layersAtRest(in: $0) } ?? true }
      }

      // 1. Dense black-on-white PopoverGlassText behind Find card (shown vs dismissed, light & dark) for the blur ratio.
      var tok = 9700
      for dark in [false, true] {
        let mode = dark ? "dark" : "light"
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        app.preferences.colorScheme = dark ? .dark : .light
        app.updatePalette()
        try await self.waitAppearance(ctx, in: w, dark: dark)
        tok += 1
        if let panel = await showFindCard(tok), let content = w.contentView {
          let underRect = content.convert(w.convertFromScreen(panel.frame.insetBy(dx: -40, dy: -40)), from: nil)
            .intersection(content.bounds)
          let under = PopoverGlassText(frame: underRect)
          content.addSubview(under, positioned: .above, relativeTo: nil)
          extraOverlays.append(under)
          try await self.windowAtRest(ctx, "glass proof text overlay settled", in: w)
          logRect("proof-\(mode)-text-shown", panel: panel)
          filmCapture(ctx, w, "proof-\(mode)-text-shown")
          await clearCard()
          logRect("proof-\(mode)-text-dismissed")
          filmCapture(ctx, w, "proof-\(mode)-text-dismissed")
          under.removeFromSuperview()
          extraOverlays.removeAll { $0 === under }
        }
      }

      // 2. Real page + sticky Toast beside Find card: Light, Dark, Magic Light (lavender), Magic Dark (indigo).
      let toastVariants: [(String, ColorSchemeSetting, Bool, PageColors?)] = [
        ("light-toast", .light, false, nil),
        ("dark-toast", .dark, true, nil),
        ("magic-light-toast", .magic, false,
         PageColors(sampledTop: RGBA(r: 0.88, g: 0.82, b: 0.98), themeColor: RGBA(r: 0.88, g: 0.82, b: 0.98),
                    background: RGBA(r: 0.92, g: 0.88, b: 0.99), accentOverride: RGBA(r: 0.45, g: 0.25, b: 0.82))),
        ("magic-dark-toast", .magic, true,
         PageColors(sampledTop: RGBA(r: 0.14, g: 0.11, b: 0.24), themeColor: RGBA(r: 0.14, g: 0.11, b: 0.24),
                    background: RGBA(r: 0.12, g: 0.10, b: 0.21), accentOverride: RGBA(r: 0.65, g: 0.48, b: 0.98))),
      ]
      for (slug, scheme, dark, pageColors) in toastVariants {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        app.preferences.colorScheme = scheme
        app.updatePalette()
        if let pageColors { app.palette.apply(page: pageColors) }
        try await self.waitAppearance(ctx, in: w, dark: dark)
        try await self.windowAtRest(ctx, "\(slug) palette settled", in: w)
        let tid = "glass-proof-\(slug)"
        _ = app.toasts.post(Toast(id: tid, title: "Glass parity", text: "Toast beside tip card", sticky: true))
        postedToasts.append(tid)
        _ = await ctx.poll(timeout: 3) { E2EViewFrames.frame("toast.\(tid)", in: w) != nil }
        tok += 1
        let panel = await showFindCard(tok)
        logRect("proof-\(slug)", panel: panel, toastID: tid)
        filmCapture(ctx, w, "proof-\(slug)")
        await clearCard()
        app.toasts.dismiss(id: tid)
        postedToasts.removeAll { $0 == tid }
        _ = await ctx.poll(timeout: 2) { E2EViewFrames.frame("toast.\(tid)", in: w) == nil }
        try await self.windowAtRest(ctx, "\(slug) toast dismissed", in: w)
      }

      // 3. Incognito (InkGlass) + Custom theme (Dusk) + Solid fallback (full screen, light & dark).
      let incog = app.actions.createWorkspace(title: "GlassProof Private", icon: Workspace.incognitoIcon,
                                              isPrivate: true, closesWhenEmpty: false, goTo: true)
      ctx.onCleanup { app.actions.deleteWorkspace(incog, undoable: false, userInitiated: false) }
      try await ctx.waitUntil("incognito active", timeout: 3) { app.currentWorkspace === incog }
      try await self.windowAtRest(ctx, "incognito settled", in: w)
      tok += 1
      let incogPanel = await showFindCard(tok)
      logRect("proof-incognito", panel: incogPanel)
      filmCapture(ctx, w, "proof-incognito")
      await clearCard()
      if let reg = app.library.workspaces.first(where: { $0.id.uuidString == ws.ws }) {
        app.actions.hints.automated { app.actions.goToWorkspace(reg, userInitiated: false) }
        try await ctx.waitUntil("regular workspace active", timeout: 3) { app.currentWorkspace === reg }
      }
      try await self.windowAtRest(ctx, "regular workspace settled", in: w)

      NSApp.appearance = NSAppearance(named: .darkAqua)
      app.customTheme = CustomTheme.default.taking(CustomTheme.gradientPresets[4])
      app.preferences.colorScheme = .custom
      app.updatePalette()
      try await self.waitAppearance(ctx, in: w, dark: true)
      try await self.windowAtRest(ctx, "custom dusk settled", in: w)
      tok += 1
      let customPanel = await showFindCard(tok)
      logRect("proof-custom-dusk", panel: customPanel)
      filmCapture(ctx, w, "proof-custom-dusk")
      await clearCard()

      for dark in [false, true] {
        let mode = dark ? "dark" : "light"
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        app.preferences.colorScheme = dark ? .dark : .light
        app.updatePalette()
        app.palette.glassFrame = false
        try await self.waitAppearance(ctx, in: w, dark: dark)
        try await self.windowAtRest(ctx, "solid \(mode) settled", in: w)
        tok += 1
        let solidPanel = await showFindCard(tok)
        logRect("proof-solid-\(mode)", panel: solidPanel)
        filmCapture(ctx, w, "proof-solid-\(mode)")
        await clearCard()
      }
      app.palette.glassFrame = wasGlassFrame

      // 4. Walkthrough TourCard in Light and Magic Light (verifies button ink & tour glass).
      if let env = app.commandSystem?.env {
        for (slug, scheme, pageColors) in [
          ("tour-light", ColorSchemeSetting.light, Optional<PageColors>.none),
          ("tour-magic-light", ColorSchemeSetting.magic,
           Optional(PageColors(sampledTop: RGBA(r: 0.88, g: 0.82, b: 0.98), themeColor: RGBA(r: 0.88, g: 0.82, b: 0.98),
                               background: RGBA(r: 0.92, g: 0.88, b: 0.99), accentOverride: RGBA(r: 0.45, g: 0.25, b: 0.82)))),
        ] {
          NSApp.appearance = NSAppearance(named: .aqua)
          app.preferences.colorScheme = scheme
          app.updatePalette()
          env.run(.restartWalkthrough)
          _ = await ctx.poll(timeout: 6) { hints.tourCard?.hidden == false && cardPanel(w) != nil }
          if let pageColors {
            app.preferences.colorScheme = .magic
            app.updatePalette()
            app.palette.apply(page: pageColors)
          }
          try await cardAtRest(ctx, w, "\(slug) settled")
          logRect("proof-\(slug)", panel: cardPanel(w))
          filmCapture(ctx, w, "proof-\(slug)")
          if hints.isTourRunning { hints.send(.tourSkip) }
          _ = await ctx.poll(timeout: 3) { cardPanel(w) == nil }
          try await self.windowAtRest(ctx, "\(slug) dismissed", in: w)
        }

        // 5. Lazy Search side tip (in-window, captured with [w] alone) in light & dark.
        if let system = app.commandSystem {
          for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            app.preferences.colorScheme = dark ? .dark : .light
            app.updatePalette()
            try await self.waitAppearance(ctx, in: w, dark: dark)
            hints.reset()
            env.run(.lazySearch)
            _ = await ctx.poll(timeout: 3) { system.currentLazySearchModel != nil }
            if let model = system.currentLazySearchModel {
              model.searchText = "yt"
              _ = await ctx.poll(timeout: 3) { E2EViewFrames.frame("lazySearch.sideTip", in: w) != nil }
              try await self.windowAtRest(ctx, "lazyside \(mode) settled", in: w)
              logRect("proof-lazyside-\(mode)", extraFrameID: "lazySearch.sideTip")
              filmCapture(ctx, w, "proof-lazyside-\(mode)")
            }
            env.modals.dismiss()
            _ = await ctx.poll(timeout: 2) { env.modals.modal == nil }
            try await self.windowAtRest(ctx, "lazyside \(mode) dismissed", in: w)
          }
        }
      }
    }
  }
}

/// The menu a right-click on a tip opened (`rightClickMenu`).
@MainActor private final class TipMenuSeen { var menu: NSMenu?; var ended = false }
/// Hop between them's words on the open row: the list's (the default) or the grid's (`WorkspaceRowLayout`).
@MainActor private func hopRowWords() -> String {
  WorkspaceRowLayout.shared.isList ? "Here are your workspaces by name" : "Switch between your workspaces here"
}
