#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Where a page's cards (its pop-up, a site's question, an alert) show and what they dim, as screenshots of the same
/// scenes on any build: the before and after of the per-page cards change, and the check that a refactor of the modal
/// state changes nothing visible. Captures only (with in-process GPU, the default); fails on harness problems alone.
final class PageCardsShotsSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] { [suite()] }

  private func suite() -> E2ESuite {
    E2ESuite("page-cards-shots", explicitOnly: true) { s in
      s.summary = "Screenshots of pop-ups, site questions and alerts: one pane, split, with the find bar, Lazy Search, a mini-window, switching away and back."
      let needs: Set<E2ERequirement> = [.shellDriver, .fixtures, .realEngine]

      s.test("one pane: a site question, a pop-up, an alert", timeout: 120, requires: needs) { ctx in
        let scene = try await Scene(ctx, "one-pane")
        let asker = try await scene.page(try ctx.fixture("/agent/permissions.html"))
        try await scene.show(asker)
        try await scene.askLocation(asker)
        await scene.shot("01-question")
        await scene.answerAll()
        try await scene.openPopup(from: asker)
        await scene.shot("02-popup")
        await scene.answerAll()
        try await scene.alert(asker)
        await scene.shot("03-alert")
      }

      s.test("split: a question from the side page; a pop-up on the main page with it", timeout: 120, requires: needs) { ctx in
        let scene = try await Scene(ctx, "split")
        let main = try await scene.page(try ctx.fixture("/tab", ["n": "main"]))
        let side = try await scene.page(try ctx.fixture("/agent/permissions.html"))
        try await scene.show(main)
        try await scene.split(side: side)
        try await scene.ask(side, .notifications)
        await scene.shot("04-split-question-side")
        try await scene.openPopup(from: main)
        await scene.shot("05-split-popup-main-and-question-side")
      }

      s.test("with the find bar and with Lazy Search", timeout: 120, requires: needs) { ctx in
        let scene = try await Scene(ctx, "overlays")
        let asker = try await scene.page(try ctx.fixture("/agent/permissions.html"))
        try await scene.show(asker)
        asker.liveState.isFinding = true
        try await Task.sleep(for: .milliseconds(500))
        try await scene.askLocation(asker)
        await scene.shot("06-find-bar-and-question")
        scene.app.commandSystem?.env.modals.present(.lazySearch(LazySearchRequest()))
        try await ctx.waitUntil("Lazy Search shows", timeout: 3) { scene.app.commandSystem?.env.modals.modal != nil }
        await scene.shot("07-lazy-search-over-question")
        scene.app.commandSystem?.env.modals.dismiss()
        asker.liveState.isFinding = false
      }

      s.test("a mini-window: its page's alert; the main window behind, inactive, with a question", timeout: 150, requires: needs) { ctx in
        let scene = try await Scene(ctx, "mini-window")
        let asker = try await scene.page(try ctx.fixture("/agent/permissions.html"))
        let popped = try await scene.page(try ctx.fixture("/tab", ["n": "mini"]))
        try await scene.show(asker)
        try await scene.ask(asker, .notifications)
        await scene.d.e2eOpenMiniWindow(tabID: popped.id.uuidString)
        ctx.onCleanup { if popped.liveState.miniWindowID != nil { scene.app.effects.returnFromMiniWindow(popped) } }
        let mini = try ctx.unwrap(scene.d.e2eMiniWindow(tabID: popped.id.uuidString), "the mini-window")
        try await ctx.waitUntil("the mini-window's page shows", timeout: 8) {
          scene.d.e2eBrowser(tabID: popped.id.uuidString).map { $0.view.window === mini && !$0.state.isLoading } ?? false
        }
        try await scene.alert(popped)
        try await Task.sleep(for: .milliseconds(700))
        ctx.capture(mini, "08-mini-window-alert")
        await scene.shot("09-main-window-inactive-with-question")
      }

      s.test("split pop-ups: the side page's, both pages', the narrowest side pane, a sign-in page there, a mid-narrow pane", timeout: 200, requires: needs) { ctx in
        // 18, then 19b: the side page's pop-up, then the main page's.
        do {
          let scene = try await Scene(ctx, "split-popups")
          let main = try await scene.page(try ctx.fixture("/tab", ["n": "main"]))
          let side = try await scene.page(try ctx.fixture("/tab", ["n": "side"]))
          try await scene.show(main)
          try await scene.split(side: side)
          try await scene.openPopup(from: side, name: "side")
          await scene.shot("18-split-popup-side-only")
          try await scene.openPopup(from: main, name: "main")
          await scene.shot("19b-split-popups-side-then-main")
          Scene.dismissAll(scene.app)
          scene.app.effects.setSplitScreen(open: false)
        }
        // 19a: the main page's, then the side page's.
        do {
          let scene = try await Scene(ctx, "split-popups-2")
          let main = try await scene.page(try ctx.fixture("/tab", ["n": "main"]))
          let side = try await scene.page(try ctx.fixture("/tab", ["n": "side"]))
          try await scene.show(main)
          try await scene.split(side: side)
          try await scene.openPopup(from: main, name: "main")
          try await scene.openPopup(from: side, name: "side")
          await scene.shot("19a-split-popups-main-then-side")
          Scene.dismissAll(scene.app)
          scene.app.effects.setSplitScreen(open: false)
        }
        // 20, 21: the side pane at its narrowest; the side page's pop-up, then a sign-in page in it.
        do {
          let scene = try await Scene(ctx, "split-narrow")
          let main = try await scene.page(try ctx.fixture("/tab", ["n": "main"]))
          let side = try await scene.page(try ctx.fixture("/tab", ["n": "side"]))
          try await scene.show(main)
          try await scene.split(side: side)
          let width = scene.app.rightPanel.width
          ctx.onCleanup { scene.app.rightPanel.width = width }
          scene.app.rightPanel.width = RightPanelState.minWidth
          try await Task.sleep(for: .milliseconds(900))
          try await scene.openPopup(from: side, name: "side")
          await scene.shot("20-split-narrowest-popup-side")
          Scene.dismissAll(scene.app)
          try await Task.sleep(for: .milliseconds(500))
          try await scene.openPopup(from: side, name: "signin", path: "/popup/signin/authorize.html")
          await scene.shot("21-split-narrowest-signin-popup-side")
          Scene.dismissAll(scene.app)
          // 22: a mid-narrow side pane (about 260 pt), between the default and the narrowest.
          scene.app.rightPanel.width = 270
          try await Task.sleep(for: .milliseconds(900))
          try await scene.openPopup(from: side, name: "side-mid")
          await scene.shot("22-split-mid-narrow-popup-side")
          Scene.dismissAll(scene.app)
          scene.app.effects.setSplitScreen(open: false)
        }
      }

      s.test("narrow side panes: a site's question, an alert", timeout: 120, requires: needs) { ctx in
        let scene = try await Scene(ctx, "split-narrow-question")
        let main = try await scene.page(try ctx.fixture("/tab", ["n": "main"]))
        let side = try await scene.page(try ctx.fixture("/agent/permissions.html"))
        try await scene.show(main)
        try await scene.split(side: side)
        let width = scene.app.rightPanel.width
        ctx.onCleanup { scene.app.rightPanel.width = width }
        scene.app.rightPanel.width = RightPanelState.minWidth
        try await Task.sleep(for: .milliseconds(900))
        try await scene.askLocation(side)
        await scene.shot("23-split-narrowest-question-side")
        await scene.answerAll()
        try await Task.sleep(for: .milliseconds(500))
        try await scene.alert(side)
        await scene.shot("23b-split-narrowest-alert-side")
        await scene.answerAll()
        // 25: a passkey's QR code (a stand-in request, as the passkey spec's).
        let passkey = StandInPasskey()
        scene.app.effects.present(passkey: passkey, for: side)
        try await ctx.waitUntil("the passkey card shows", timeout: 5) { E2EViewFrames.frame("modal.passkey.button.Cancel", in: scene.w) != nil }
        try await Task.sleep(for: .milliseconds(600))
        await scene.shot("25-split-narrowest-passkey-qr-side")
        passkey.close(succeeded: false)
        try await Task.sleep(for: .milliseconds(300))
        // 24: a mid-narrow side pane (about 260 pt): the question, between the default and the narrowest.
        scene.app.rightPanel.width = 270
        try await Task.sleep(for: .milliseconds(900))
        try await scene.ask(side, .notifications)
        await scene.shot("24-split-mid-narrow-question-side")
        await scene.answerAll()
        scene.app.effects.setSplitScreen(open: false)
      }

      s.test("the narrowest side pane grown for a card: an alert, a pop-up asking for 500 pt", timeout: 120, requires: needs) { ctx in
        let scene = try await Scene(ctx, "split-grow")
        let main = try await scene.page(try ctx.fixture("/tab", ["n": "main"]))
        let side = try await scene.page(try ctx.fixture("/tab", ["n": "side"]))
        try await scene.show(main)
        try await scene.split(side: side)
        let width = scene.app.rightPanel.width
        ctx.onCleanup { scene.app.rightPanel.width = width }
        scene.app.rightPanel.width = RightPanelState.minWidth
        try await Task.sleep(for: .milliseconds(900))
        try await scene.alert(side)
        try await Task.sleep(for: .milliseconds(700))
        await scene.shot("26-split-narrowest-grown-alert-side")
        await scene.answerAll()
        try await Task.sleep(for: .milliseconds(900))
        try await scene.openPopup(from: side, name: "grow")
        try await Task.sleep(for: .milliseconds(500))
        await scene.shot("27-split-narrowest-grown-popup-side")
        Scene.dismissAll(scene.app)
        try await Task.sleep(for: .milliseconds(900))
        await scene.shot("28-split-narrowest-after-close")
        scene.app.effects.setSplitScreen(open: false)
      }

      s.test("the narrowest side pane and a site's question whose title needs more than 300 pt", timeout: 120, requires: needs) { ctx in
        let scene = try await Scene(ctx, "split-widened")
        let main = try await scene.page(try ctx.fixture("/tab", ["n": "main"]))
        let side = try await scene.page(try ctx.fixture("/tab", ["n": "side"]))
        try await scene.show(main)
        try await scene.split(side: side)
        let width = scene.app.rightPanel.width
        ctx.onCleanup { scene.app.rightPanel.width = width }
        scene.app.rightPanel.width = RightPanelState.minWidth
        try await Task.sleep(for: .milliseconds(900))
        // Through the app's own routing, as a page's question comes.
        let request = MockPermissionRequest.make(origin: URL(string: "https://appointments.northbay-dental-clinic.example.com"), kinds: [.geolocation])
        scene.app.effects.present(permission: request, for: side)
        try await ctx.waitUntil("the question shows", timeout: 6) { scene.cardIDs().contains { $0.hasPrefix("perm.") } }
        try await Task.sleep(for: .milliseconds(900))
        await scene.shot("29-split-narrowest-widened-question-side")
        await scene.answerAll()
        scene.app.effects.setSplitScreen(open: false)
      }

      s.test("a hidden page asks; a site question's Allow once list open", timeout: 120, requires: needs) { ctx in
        let scene = try await Scene(ctx, "hint-rows")
        let shown = try await scene.page(try ctx.fixture("/tab", ["n": "shown"]))
        let hidden = try await scene.page(try ctx.fixture("/tab", ["n": "hidden"]))
        try await scene.show(shown)
        // Through the app's own routing, as a page's question comes: the hidden page asks.
        let quiet = MockPermissionRequest.make(origin: URL(string: "https://maps.example.com"), kinds: [.geolocation])
        quiet.canAllowOnce = true
        scene.app.effects.present(permission: quiet, for: hidden)
        try await ctx.waitUntil("its question is up", timeout: 6) { scene.cardIDs().contains { $0.hasPrefix("perm.") } }
        try await Task.sleep(for: .milliseconds(1200))
        await scene.shot("30-hidden-page-asks")
        await scene.answerAll()
        // The shown page asks; its Allow once's list open.
        let asking = MockPermissionRequest.make(origin: URL(string: "https://maps.example.com"), kinds: [.geolocation])
        asking.canAllowOnce = true
        scene.app.effects.present(permission: asking, for: shown)
        try await ctx.waitUntil("its question is up", timeout: 6) { scene.cardIDs().contains { $0.hasPrefix("perm.") } }
        try await Task.sleep(for: .milliseconds(1200))
        await scene.shot("31-question-answers")
        // Its window with the list over it, light and dark (asks-31-allow-once-list-<scheme>.png).
        try await AgentDialogE2E.captureOpen(ctx, scene.w, control: "promptModal.button.Allow once.more",
                                             list: "promptModal.button.Allow once.list", "31-allow-once-list")
        await scene.answerAll()
      }

      // A site's question, not an alert: Chromium leaves full screen for an alert.
      s.test("HTML full screen: its page's question", timeout: 120, requires: needs) { ctx in
        let scene = try await Scene(ctx, "full-screen")
        let page = try await scene.page(try ctx.fixture("/agent/permissions.html"))
        try await scene.show(page)
        let b = try ctx.unwrap(scene.d.e2eBrowser(tabID: page.id.uuidString), "the page's browser")
        ctx.onCleanup {
          Scene.dismissAll(scene.app)
          if page.liveState.isFullscreen { scene.app.runtime.browser(for: page)?.exitFullscreen() }
        }
        _ = try await ctx.js(b, "(document.documentElement.requestFullscreen(), 1)", userGesture: true)
        try await ctx.waitUntil("the page is in its full-screen window", timeout: 10) {
          page.liveState.inFullscreenWindow && AppState.pageIsInFullScreenWindow(page)
        }
        try await Task.sleep(for: .milliseconds(800))
        try await scene.ask(page, .notifications)
        // Chromium may leave full screen for the question: whichever window shows the page is captured.
        if let full = scene.d.e2eHTMLFullscreenWindow(tabID: page.id.uuidString) {
          ctx.log("the page is still in full screen with its question")
          ctx.capture(full, "14-full-screen-question")
        } else {
          ctx.log("the page left full screen for its question (full screen \(page.liveState.isFullscreen))")
        }
        await scene.shot("15-main-window-during-full-screen-question")
      }

      s.test("a mini-window's Peek, then its close light, then the page popped out again", timeout: 150, requires: needs) { ctx in
        let scene = try await Scene(ctx, "mini-peek")
        let page = try await scene.page(try ctx.fixture("/popup/links.html"))
        try await scene.show(page)
        let b = try ctx.unwrap(scene.d.e2eBrowser(tabID: page.id.uuidString), "the page's browser")
        await scene.d.e2eOpenMiniWindow(tabID: page.id.uuidString)
        ctx.onCleanup { if page.liveState.miniWindowID != nil { scene.app.effects.returnFromMiniWindow(page) } }
        let mini = try ctx.unwrap(scene.d.e2eMiniWindow(tabID: page.id.uuidString), "the mini-window")
        try await ctx.env.ensureForeground(mini)
        try await ctx.waitUntil("the page is in the mini-window", timeout: 5) { b.view.window === mini }
        @MainActor func peek() -> (any BrowserHandle)? {
          guard case .popup(let handle, _)? = scene.app.effects.miniWindows.modals(for: page.id)?.current,
                scene.app.runtime.isPeek(handle) else { return nil }
          return handle
        }
        await E2EInput.click(at: try await ctx.windowPoint(for: "#plain", handle: b), in: mini, modifiers: [.command, .option])
        try await ctx.waitUntil("Peek shows in the mini-window", timeout: 6) { peek() != nil }
        try await Task.sleep(for: .milliseconds(900))
        ctx.capture(mini, "16-mini-window-peek")
        scene.app.effects.closeMiniWindow(page)
        try await ctx.waitUntil("the mini-window closes", timeout: 4) { scene.d.e2eMiniWindow(tabID: page.id.uuidString) == nil }
        scene.app.effects.openMiniWindows(for: [page])
        let again = try ctx.unwrap(scene.d.e2eMiniWindow(tabID: page.id.uuidString), "the page's mini-window again")
        ctx.env.registerOwnWindow(again)
        @MainActor func live() -> (any BrowserHandle)? { scene.app.runtime.browser(for: page) }
        let shown = await ctx.poll(timeout: 5) { live()?.view.window === again }
        ctx.log("popped out again: same browser \(live() === b), in the new mini-window \(shown), mini-window id \(page.liveState.miniWindowID != nil), "
                + "its window \(live()?.view.window.map { "\(type(of: $0)) visible \($0.isVisible)" } ?? "none"), "
                + "its container \(live()?.view.superview.map { "\(type(of: $0)) \(NSStringFromRect($0.frame))" } ?? "none")")
        try await Task.sleep(for: .milliseconds(900))
        ctx.capture(again, "17-mini-window-again-after-close-light")
        if let p = peek() { scene.app.runtime.closePeek(p); scene.app.effects.miniWindows.modals(for: page.id)?.dismissPopup(browserID: p.id) }
      }

      s.test("switching away and back: a question, an alert", timeout: 150, requires: needs) { ctx in
        let scene = try await Scene(ctx, "switch")
        let asker = try await scene.page(try ctx.fixture("/agent/permissions.html"))
        let other = try await scene.page(try ctx.fixture("/tab", ["n": "other"]))
        try await scene.show(asker)
        try await scene.askLocation(asker)
        try await scene.show(other)
        await scene.shot("10-question-page-switched-away")
        try await scene.show(asker)
        await scene.shot("11-question-page-back")
        await scene.answerAll()
        try await scene.alert(asker)
        try await scene.show(other)
        await scene.shot("12-alert-page-switched-away")
        try await scene.show(asker)
        await scene.shot("13-alert-page-back")
      }
    }
  }

  /// One scene: its own workspace (deleted after, which closes its pages and their cards), the main window, the app.
  @MainActor
  private final class Scene {
    let ctx: E2EContext
    let d: any E2EShellDriving
    let w: NSWindow
    let app: AppState
    let ws: String
    let name: String

    init(_ ctx: E2EContext, _ name: String) async throws {
      self.ctx = ctx
      self.name = name
      (d, w) = try await ctx.shell()
      app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      ws = await d.e2eCreateWorkspace(title: "E2E Cards \(name)")
      let (d, app, ws) = (d, app, ws)
      ctx.onLateCleanup {
        app.effects.setSplitScreen(open: false)
        Scene.dismissAll(app)
        await d.e2eDeleteWorkspace(id: ws)
      }
      await d.e2eSelectWorkspace(id: ws)
    }

    func page(_ url: URL) async throws -> BrowserTab {
      let id = try ctx.unwrap(await d.e2eCreateTabs(urls: [url], parents: [nil], workspaceID: ws).first, "a page")
      return try ctx.unwrap(app.library.tab(withID: UUID(uuidString: id)!), "the page")
    }

    func show(_ tab: BrowserTab) async throws {
      app.goToTab(tab.id)
      try await ctx.waitUntil("\(tab.url?.path ?? "page") shows", timeout: 8) {
        self.d.e2eBrowser(tabID: tab.id.uuidString).map { $0.view.window === self.w && !$0.state.isLoading } ?? false
      }
      try await Task.sleep(for: .milliseconds(500))
    }

    func split(side: BrowserTab) async throws {
      let workspace = try ctx.unwrap(app.currentWorkspace, "workspace")
      app.actions.setSecondary(side, in: workspace)
      app.effects.setSplitScreen(open: true)
      try await ctx.waitUntil("the side page shows", timeout: 8) {
        self.d.e2eBrowser(tabID: side.id.uuidString).map { $0.view.window === self.w && !$0.state.isLoading } ?? false
      }
      try await Task.sleep(for: .milliseconds(600))
    }

    private func browser(_ tab: BrowserTab) throws -> any BrowserHandle {
      try ctx.unwrap(d.e2eBrowser(tabID: tab.id.uuidString), "\(tab.url?.path ?? "page")'s browser")
    }

    enum Question: String { case location = "locate", notifications = "notify" }

    /// The page asks for its location (or to send notifications). Chromium blocks a site's permission for a while after
    /// its third dismissal: the scenes' questions are taken down uncounted (`dismissAll`).
    func ask(_ tab: BrowserTab, _ question: Question) async throws {
      _ = try await ctx.js(try browser(tab), "(document.getElementById('\(question.rawValue)').click(), 1)", userGesture: true)
      try await ctx.waitUntil("the \(question) question shows", timeout: 6) { self.cardIDs().contains { $0.hasPrefix("perm.") } }
      try await Task.sleep(for: .milliseconds(600))
    }

    func askLocation(_ tab: BrowserTab) async throws { try await ask(tab, .location) }

    func openPopup(from tab: BrowserTab, name: String = "cards", path: String = "/popup/child.html") async throws {
      let child = try ctx.fixture(path, ["via": name])
      let before = Set(cardIDs().filter { $0.hasPrefix("popup.") }).count
      _ = try await ctx.js(try browser(tab), "(window.open(\(ctx.jsString(child.absoluteString)), \(ctx.jsString(name)), 'popup,width=500,height=600'), 1)",
                           userGesture: true)
      try await ctx.waitUntil("the pop-up shows", timeout: 6) {
        Set(self.cardIDs().filter { $0.hasPrefix("popup.") }).count > before
          && (self.d.e2ePresentedPopupTabID().flatMap(self.d.e2eBrowser(tabID:)).map { $0.view.window != nil } ?? false)
      }
      try await Task.sleep(for: .milliseconds(1200))
    }

    func alert(_ tab: BrowserTab) async throws {
      _ = try await ctx.js(try browser(tab), "(setTimeout(() => alert('Hello from the page'), 0), 1)")
      try await ctx.waitUntil("the alert shows", timeout: 6) { self.cardIDs().contains { $0.hasPrefix("js.") } }
      try await Task.sleep(for: .milliseconds(600))
    }

    /// The cards up anywhere (every list `dew` and the tests can see), and the command system's.
    func cardIDs() -> [String] {
      ModalCards.allPresenters(app).flatMap(\.all).map(\.id) + d.e2ePresentedModalIDs()
    }

    /// Every card answered as a click beside it is, pop-ups closed.
    func answerAll() async {
      Self.dismissAll(app)
      try? await Task.sleep(for: .milliseconds(500))
    }

    /// Every list's cards (`ModalCards.allPresenters`), centered and at the top right: a pop-up closed, a site's question
    /// taken down as Dew's own uncounted no, the rest answered as a click beside, so a scene starts with none left from
    /// the one before. Counted, the scenes' "not now"s to the fixtures' site would have Chromium stop it asking after
    /// the third (its embargo), and a later scene's question would never show, whichever scenes ran before it.
    static func dismissAll(_ app: AppState) {
      for presenter in ModalCards.allPresenters(app) {
        while let modal = presenter.all.last {
          if case .popup(let handle, _) = modal {
            app.runtime.closePopup(handle); presenter.dismissPopup(browserID: handle.id)
          } else if case .permission(let request, _) = modal {
            presenter.remove(id: modal.id)
            request.dismissUnseen()
          } else {
            presenter.dismissNewest()
          }
        }
      }
    }

    func shot(_ label: String) async {
      try? await Task.sleep(for: .milliseconds(200))
      ctx.capture(w, label)
    }
  }
}
