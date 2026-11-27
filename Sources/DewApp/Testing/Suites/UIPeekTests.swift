#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Peek: a link a locked page (or an applet) opens in a new page, or a plain click there to another
/// site (straight or through the site's own redirect), shows over it instead, in a card with its buttons in a column on its right; so does a ⌘⌥-click on any page. Every way out, with real clicks and keys:
/// Esc, D (Modern) and ⌘W (Traditional) close it and Undo brings it back; a click beside it closes it; ⌥→ (⌘O in
/// Traditional) keeps it as a subpage; its split-screen button sends it to the side. ⌘-click and the off switch open a
/// page as before.
extension UISuites {
  func addPeekTests(_ s: E2ESuite) {
    s.test("peek: a locked page's link shows in Peek, a plain click to another site too; Esc / D / a click beside close it, Undo brings it back; ⌥→ and ⌘O keep it as a subpage; ⌘W closes it in Traditional; ⌘⌥-click peeks any page (not Chromium's split view); ⌘-click and the off switch open a page",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let t = try await ctx.workspace(d, "Peek", tree: [("page", [])])
      let (ws, page) = (t.ws, t["page"])
      let tab = try ctx.unwrap(UUID(uuidString: page).flatMap { app.library.tab(withID: $0) }, "page")
      try await ctx.clickRow(d, w, page)
      let b = try await ctx.readyBrowser(d, w, page, fixtureReady: false)
      try await ctx.loadFixture(b, "/popup/links.html")
      tab.locked = true
      tab.lockedURL = tab.url
      let mode = system.env.shortcuts.mappingMode
      let lockedOn = app.preferences.peekLockedPageLinks
      ctx.onCleanup {
        system.env.setMappingMode(mode)
        app.preferences.peekLockedPageLinks = lockedOn
        tab.locked = false
        if case .popup(let handle, _)? = app.modals.current { app.runtime.closePopup(handle); app.modals.dismissPopup(browserID: handle.id) }
      }
      system.env.setMappingMode(.modern)

      @MainActor func peek() -> (any BrowserHandle)? {
        guard case .popup(let handle, _)? = app.modals.current, app.runtime.isPeek(handle) else { return nil }
        return handle
      }
      @MainActor func children() -> [String] { ctx.children(d, ws, of: page) }
      /// How far the page is cut back on each side (its container's mask): 0 unless a Peek is over it.
      @MainActor func cutBack() -> CGSize {
        guard let container = b.view.superview, let mask = container.layer?.mask else { return .zero }
        let shown = mask.presentation()?.bounds.size ?? mask.bounds.size
        return CGSize(width: (container.bounds.width - shown.width) / 2, height: (container.bounds.height - shown.height) / 2)
      }
      @MainActor func whole() -> Bool { b.view.superview?.layer?.mask == nil }
      @MainActor func open(_ selector: String, modifiers: NSEvent.ModifierFlags = [], _ step: String) async throws -> any BrowserHandle {
        // A Peek just closed: the page grows back first, else the link isn't where it's clicked yet.
        try await ctx.waitUntil("\(step): the page is whole", timeout: 3) { whole() }
        await E2EInput.click(at: try await ctx.windowPoint(for: selector, handle: b), in: w, modifiers: modifiers)
        try await ctx.waitUntil("\(step): Peek shows", timeout: 6) { peek() != nil }
        let p = try ctx.unwrap(peek(), "peek")
        try await ctx.waitUntil("\(step): its page loads", timeout: 10) { p.state.url?.path == "/popup/child.html" && !p.state.isLoading }
        try await ctx.waitUntil("\(step): its buttons show", timeout: 3) { E2EViewFrames.frame("peek.close", in: w) != nil }
        return p
      }
      @MainActor func closedWithUndo(_ step: String) async throws {
        try await ctx.waitUntil("\(step): Peek closed", timeout: 3) { peek() == nil && app.modals.current == nil }
        ctx.expect(app.toasts.visibleToasts.contains { $0.title == "Peek closed" && $0.action?.title == "Undo" }, "\(step): “Peek closed” with Undo")
        ctx.expect(children().isEmpty, "\(step): nothing left behind")
        ctx.expect(ctx.isDisplayed(d, w, page), "\(step): back on the locked page")
      }

      // 1. target=_blank on the locked page: Peek, nothing added; its card and buttons where Peek puts them.
      let pageContainer = try ctx.unwrap(b.view.superview, "the page's container")
      let resting = pageContainer.convert(pageContainer.bounds, to: nil)
      let restingPage = b.view.convert(b.view.bounds, to: nil)
      let first = try await open("#blank", "target=_blank")
      ctx.expect(children().isEmpty && ctx.order(d, ws).count == 1, "no page added")
      try await ctx.waitUntil("it opened like an eye: its mask is gone", timeout: 3) { first.view.superview?.layer?.mask == nil }
      try await Task.sleep(for: .milliseconds(400))   // the buttons' slide and the page's shrink settle
      let card = first.view.convert(first.view.bounds, to: nil)
      let close = try ctx.unwrap(E2EViewFrames.frame("peek.close", in: w), "close button")
      ctx.expect(close.minX > card.maxX, "the buttons are on the card's right", "card \(card) close \(close)")
      ctx.expect(close.maxY < card.maxY && close.maxY > card.maxY - 20, "the column starts by the card's top", "card \(card) close \(close)")
      for id in ["peek.keep", "peek.sendToSide", "peek.popOut"] { ctx.expect(E2EViewFrames.frame(id, in: w) != nil, "\(id) shown") }
      // The page card behind is cut back by a gutter on every side (the gutter doubles); the page itself doesn't move or
      // resize (a scale moved its content around). It stays cut back while the Peek is open, whatever lays the
      // window out meanwhile. The Peek stands where the card's bottom was.
      let pageCard = pageContainer.convert(pageContainer.bounds, to: nil)
      ctx.expect(abs((card.minX - pageCard.minX) - (pageCard.maxX - card.maxX)) < 3 && card.minX - pageCard.minX > 40,
                 "centred over the page, an equal strip of it on each side", "card \(card) page \(pageCard)")
      let gutter = ShellGeometry.margin
      ctx.expect(abs(cutBack().width - gutter) < 0.6 && abs(cutBack().height - gutter) < 0.6,
                 "the page card behind is cut back by a gutter on every side", "\(cutBack())")
      ctx.expect(pageCard == resting && b.view.convert(b.view.bounds, to: nil) == restingPage,
                 "the page didn't move or resize", "page \(b.view.convert(b.view.bounds, to: nil)) was \(restingPage)")
      ctx.expect(abs(card.minY - (resting.minY - ShellGeometry.cardOutlineInset)) < 1, "the Peek is flush with the card's bottom as it was",
                 "card \(card) resting \(resting)")
      try await Task.sleep(for: .milliseconds(1500))
      ctx.expect(abs(cutBack().width - gutter) < 0.6, "still cut back while the Peek is open", "\(cutBack())")
      ctx.capture(w, "peek-open")

      // 1b. A link the Peek opens in a new page loads in the Peek itself: nothing opens unseen behind it.
      await E2EInput.click(at: try await ctx.windowPoint(for: "#next", handle: first), in: w)
      try await ctx.waitUntil("the Peek goes to the link", timeout: 10) {
        first.state.url?.query()?.contains("via=from-peek") == true && !first.state.isLoading
      }
      ctx.expect(peek() === first, "the same Peek")
      ctx.expect(children().isEmpty && ctx.order(d, ws).count == 1, "no page added")

      // 2. Esc closes it; Z (Undo) brings it back.
      await E2EInput.press(.escape, in: w)
      try await closedWithUndo("Esc")
      try await ctx.waitUntil("closed: the page is whole again", timeout: 3) { whole() }
      await E2EInput.press("z", in: w)
      try await ctx.waitUntil("Undo: the Peek is back", timeout: 6) { peek()?.state.url?.path == "/popup/child.html" }

      // 3. A click beside it closes it, no "Close pop-up?".
      let again = try ctx.unwrap(peek(), "peek")
      let shown = again.view.convert(again.view.bounds, to: nil)
      await E2EInput.click(at: NSPoint(x: shown.minX - 14, y: shown.midY), in: w)
      try await closedWithUndo("a click beside")

      // 4. D closes it (Modern).
      _ = try await open("#blank", "D")
      await E2EInput.press("d", in: w)
      try await closedWithUndo("D")

      // 4b. A plain click on a link to another site: Peek too; the locked page stays where it was.
      _ = try await b.evaluateJavaScript("""
        (() => { const a = document.createElement('a'); a.id = 'other-site'; a.className = 'btn'; a.textContent = 'another site';
          const u = new URL('/popup/child.html?via=other', location.href);
          u.hostname = location.hostname === 'localhost' ? '127.0.0.1' : 'localhost';
          a.href = u.href; document.body.prepend(a); return u.href; })()
        """, userGesture: false)
      let lockedAt = b.state.url
      _ = try await open("#other-site", "a plain click to another site")
      ctx.expectEqual(b.state.url, lockedAt, "the locked page stays where it was")
      await E2EInput.press(.escape, in: w)
      try await closedWithUndo("Esc after a plain click")

      // 4c. A link through the site's own redirect to another site (Google's results: /goto?url=… answers 302): Peek.
      _ = try await b.evaluateJavaScript("""
        (() => { const a = document.createElement('a'); a.id = 'tracked'; a.className = 'btn'; a.textContent = 'tracked';
          const to = new URL('/popup/child.html?via=redirect', location.href);
          to.hostname = location.hostname === 'localhost' ? '127.0.0.1' : 'localhost';
          a.href = '/redirect?to=' + encodeURIComponent(to.href); document.body.prepend(a); return a.href; })()
        """, userGesture: false)
      _ = try await open("#tracked", "a click through the site's redirect")
      ctx.expectEqual(b.state.url, lockedAt, "through a redirect: the locked page stays where it was")
      await E2EInput.press(.escape, in: w)
      try await closedWithUndo("Esc after a redirect")

      // 5. ⌥→ keeps it: a subpage of the locked page, shown, with the Peek's own browser.
      let kept = try await open("#blank", "⌥→")
      await E2EInput.press(.rightArrow, modifiers: .option, in: w)
      try await ctx.waitUntil("⌥→: kept as a subpage", timeout: 4) { peek() == nil && children().count == 1 }
      let keptID = try ctx.unwrap(children().first, "kept page")
      try await ctx.waitUntil("⌥→: the kept page is shown", timeout: 4) { ctx.isDisplayed(d, w, keptID) }
      ctx.expect(d.e2eBrowser(tabID: keptID) === kept, "the Peek's browser: nothing reloaded")
      await d.e2eSelectTab(id: page)
      try await ctx.waitUntil("back on the locked page", timeout: 4) { ctx.isDisplayed(d, w, page) }

      // 6. Traditional: ⌘W closes it, ⌘O keeps it.
      system.env.setMappingMode(.traditional)
      _ = try await open("#blank", "⌘W")
      await E2EInput.press("w", modifiers: .command, in: w)
      try await ctx.waitUntil("⌘W: Peek closed, the locked page stays", timeout: 3) { peek() == nil && ctx.order(d, ws).contains(page) }
      ctx.expect(ctx.isDisplayed(d, w, page), "⌘W closed the Peek, not the page")
      _ = try await open("#blank", "⌘O")
      await E2EInput.press("o", modifiers: .command, in: w)
      try await ctx.waitUntil("⌘O: kept as a subpage", timeout: 4) { peek() == nil && children().count == 2 }
      system.env.setMappingMode(.modern)
      await d.e2eSelectTab(id: page)
      try await ctx.waitUntil("back on the locked page", timeout: 4) { ctx.isDisplayed(d, w, page) }

      // 7. ⌘-click on the locked page: a background subpage, as before.
      try await ctx.waitUntil("⌘-click: the page is whole", timeout: 3) { whole() }
      let plainPoint = try await ctx.windowPoint(for: "#plain", handle: b)
      await E2EInput.click(at: plainPoint, in: w, modifiers: .command)
      do {
        try await ctx.waitUntil("⌘-click: a subpage", timeout: 6) { children().count == 3 }
      } catch {
        ctx.log("⌘-click at \(plainPoint): children \(children().count), peek \(peek() != nil), modal \(app.modals.current != nil), "
                + "page \(b.state.url?.path ?? "nil"), tabs \(ctx.order(d, ws).count), mods \(app.runtime.linkClickModifiers().rawValue)")
        throw error
      }
      ctx.expect(peek() == nil, "⌘-click: no Peek")

      // 8. The off switch: target=_blank opens a subpage again.
      app.preferences.peekLockedPageLinks = false
      try await ctx.waitUntil("switched off: the page is whole", timeout: 3) { whole() }
      await E2EInput.click(at: try await ctx.windowPoint(for: "#blank", handle: b), in: w)
      try await ctx.waitUntil("switched off: a subpage", timeout: 6) { children().count == 4 }
      ctx.expect(peek() == nil, "switched off: no Peek")
      app.preferences.peekLockedPageLinks = true
      await d.e2eSelectTab(id: page)
      try await ctx.waitUntil("back on the locked page", timeout: 4) { ctx.isDisplayed(d, w, page) }

      // 9. Unlocked, ⌘⌥-click peeks it; its split-screen button sends it to the side.
      tab.locked = false
      @MainActor func sidePagesCount() -> Int { d.e2eWorkspaces().first { $0.id == ws }?.tabs.filter { $0.area == .side }.count ?? 0 }
      let sideBefore = sidePagesCount()
      let anyPage = try await open("#plain", modifiers: [.command, .option], "⌘⌥-click")
      ctx.expectEqual(sidePagesCount(), sideBefore, "⌘⌥-click: not Chromium's split view any more")
      let side = try ctx.unwrap(E2EViewFrames.frame("peek.sendToSide", in: w), "split-screen button")
      await E2EInput.click(at: NSPoint(x: side.midX, y: side.midY), in: w)
      @MainActor func sidePages() -> [String] { d.e2eWorkspaces().first { $0.id == ws }?.tabs.filter { $0.area == .side }.map(\.id) ?? [] }
      try await ctx.waitUntil("sent to the split screen, with the Peek's browser", timeout: 4) {
        peek() == nil && sidePages().count == sideBefore + 1 && sidePages().contains { d.e2eBrowser(tabID: $0) === anyPage }
      }
    }

    s.test("peek open: a plain click to another site shows its card before Chromium makes its browser (DEW_PEEK_OPEN_OLD=1: made first), its page loads in it where it opened, and Undo brings it back the same way",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let old = ProcessInfo.processInfo.environment["DEW_PEEK_OPEN_OLD"] == "1"
      let t = try await ctx.workspace(d, "Peek open", tree: [("page", [])])
      let page = t["page"]
      let tab = try ctx.unwrap(UUID(uuidString: page).flatMap { app.library.tab(withID: $0) }, "page")
      try await ctx.clickRow(d, w, page)
      let b = try await ctx.readyBrowser(d, w, page, fixtureReady: false)
      try await ctx.loadFixture(b, "/popup/links.html")
      tab.locked = true
      tab.lockedURL = tab.url
      let lockedOn = app.preferences.peekLockedPageLinks
      app.preferences.peekLockedPageLinks = true
      // At each commit: the first one with a Peek up, and whether its page's Chromium view was in it then.
      var firstCommit: (at: CFTimeInterval, chromium: Bool, url: URL?)?
      // And the first commit with its Chromium view in it (made): its address then, before its page commits.
      var madeURL: URL??
      @MainActor func peek() -> (any BrowserHandle)? {
        guard case .popup(let handle, _)? = app.modals.current, app.runtime.isPeek(handle) else { return nil }
        return handle
      }
      @MainActor func hasChromium(_ v: NSView) -> Bool {
        NSStringFromClass(type(of: v)).contains("WebContentsViewCocoa") || v.subviews.contains { hasChromium($0) }
      }
      let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue,
                                                         true, 2_500_000) { _, _ in
        MainActor.assumeIsolated {
          guard let p = peek(), p.view.window === w, p.view.bounds.width > 0 else { return }
          if firstCommit == nil { firstCommit = (CACurrentMediaTime(), hasChromium(p.view), p.state.url) }
          if madeURL == nil, hasChromium(p.view) { madeURL = .some(p.state.url) }
        }
      }
      CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
      ctx.onCleanup {
        CFRunLoopObserverInvalidate(observer)
        app.preferences.peekLockedPageLinks = lockedOn
        tab.locked = false
        if case .popup(let handle, _)? = app.modals.current { app.runtime.closePopup(handle); app.modals.dismissPopup(browserID: handle.id) }
      }
      _ = try await b.evaluateJavaScript("""
        (() => { const a = document.createElement('a'); a.id = 'other-site'; a.className = 'btn'; a.textContent = 'another site';
          const u = new URL('/popup/child.html?via=open', location.href);
          u.hostname = location.hostname === 'localhost' ? '127.0.0.1' : 'localhost';
          a.href = u.href; document.body.prepend(a); return u.href; })()
        """, userGesture: false)
      let point = try await ctx.windowPoint(for: "#other-site", handle: b)
      let lockedAt = b.state.url
      @MainActor func whole() -> Bool { b.view.superview?.layer?.mask == nil }

      /// Opens it (`step`; `open` clicks or undoes) and checks it: shown, made when the arm says, loaded where it opened.
      @MainActor func opened(_ step: String, _ open: () async -> Void) async throws -> Double {
        try await ctx.waitUntil("\(step): the page is whole", timeout: 3) { whole() && peek() == nil }
        await ctx.sleep(0.3)
        firstCommit = nil
        madeURL = nil
        let t0 = CACurrentMediaTime()
        await open()
        try await ctx.waitUntil("\(step): Peek shows", timeout: 6) { firstCommit != nil }
        let first = try ctx.unwrap(firstCommit, "first commit")
        let ms = (first.at - t0) * 1000
        if old {
          ctx.expect(first.chromium, "\(step): DEW_PEEK_OPEN_OLD=1: its browser was made before the card's first frame")
        } else {
          ctx.expect(!first.chromium, "\(step): the card's first frame came before Chromium made its browser")
        }
        // Its address is known from the start and kept when its browser is made (closed before its page commits, Undo
        // still has it).
        ctx.expect(first.url?.query()?.contains("via=open") == true, "\(step): the Peek's address is set at its first frame",
                   "\(first.url?.absoluteString ?? "nil")")
        try await ctx.waitUntil("\(step): its browser is made", timeout: 6) { madeURL != nil }
        let made = madeURL.flatMap { $0 }
        ctx.expect(made?.query()?.contains("via=open") == true, "\(step): the Peek's address is kept when its browser is made",
                   "\(made?.absoluteString ?? "nil")")
        let p = try ctx.unwrap(peek(), "peek")
        try await ctx.waitUntil("\(step): its page loads in it", timeout: 10) {
          p.state.url?.query()?.contains("via=open") == true && !p.state.isLoading && hasChromium(p.view)
        }
        try await ctx.waitUntil("\(step): its buttons show", timeout: 3) { E2EViewFrames.frame("peek.close", in: w) != nil }
        try await ctx.waitUntil("\(step): it opened like an eye: its mask is gone", timeout: 3) { p.view.superview?.layer?.mask == nil }
        await ctx.sleep(0.4)
        // The page fills its card; Chromium's view fills the page (made at the card's size, or resized to it).
        let card = p.view.convert(p.view.bounds, to: nil)
        let container = try ctx.unwrap(b.view.superview, "the locked page's container")
        let pageCard = container.convert(container.bounds, to: nil)
        ctx.expect(abs((card.minX - pageCard.minX) - (pageCard.maxX - card.maxX)) < 3 && card.minX - pageCard.minX > 40,
                   "\(step): centred over the page", "card \(card) page \(pageCard)")
        let size = (try? await p.evaluateJavaScript("[innerWidth, innerHeight].join('x')")) ?? nil
        let wh = (size ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "\"")).split(separator: "x").compactMap { Double($0) }
        ctx.expect(wh.count == 2 && abs(wh[0] - card.width) <= 1.5 && abs(wh[1] - card.height) <= 1.5,
                   "\(step): the page is laid out at its card's size", "page \(size ?? "-") card \(card.size)")
        ctx.expectEqual(b.state.url, lockedAt, "\(step): the locked page stays where it was")
        ctx.log("\(step): click → the card's first commit \(Int(ms)) ms (\(old ? "browser made first" : "browser made after it"))")
        return ms
      }

      var times: [Double] = []
      for round in 1...3 {
        times.append(try await opened("click \(round)") { await E2EInput.click(at: point, in: w) })
        if round == 3 { ctx.capture(w, "peek-open-other-site") }
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("click \(round): Peek closed", timeout: 3) { peek() == nil && app.modals.current == nil }
      }
      // Undo makes it again the same way (`showInPeek`).
      ctx.expect(app.toasts.visibleToasts.contains { $0.title == "Peek closed" && $0.action?.title == "Undo" }, "“Peek closed” with Undo")
      times.append(try await opened("Undo") { await E2EInput.press("z", in: w) })
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("Undo: Peek closed", timeout: 3) { peek() == nil }
      let sorted = times.sorted()
      ctx.metric("peek.open.first_commit_ms", sorted[sorted.count / 2])
      ctx.expect(ctx.children(d, t.ws, of: page).isEmpty, "nothing left behind")
    }

    s.test("peek perf: it opens as smoothly as a new page and closes without a hitch, its page behind doesn't resize, its buttons' tooltips show on time",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Peek perf", tree: [("page", [])])
      let page = t["page"]
      let tab = try ctx.unwrap(UUID(uuidString: page).flatMap { app.library.tab(withID: $0) }, "page")
      try await ctx.clickRow(d, w, page)
      let b = try await ctx.readyBrowser(d, w, page, fixtureReady: false)
      try await ctx.loadFixture(b, "/popup/links.html")
      tab.locked = true
      tab.lockedURL = tab.url
      let lockedOn = app.preferences.peekLockedPageLinks
      app.preferences.peekLockedPageLinks = true
      ctx.onCleanup {
        app.preferences.peekLockedPageLinks = lockedOn
        tab.locked = false
        if case .popup(let handle, _)? = app.modals.current { app.runtime.closePopup(handle); app.modals.dismissPopup(browserID: handle.id) }
      }
      @MainActor func peek() -> (any BrowserHandle)? {
        guard case .popup(let handle, _)? = app.modals.current, app.runtime.isPeek(handle) else { return nil }
        return handle
      }
      @MainActor func whole() -> Bool { b.view.superview?.layer?.mask == nil }
      let pageFrame = b.view.convert(b.view.bounds, to: nil)
      let point = try await ctx.windowPoint(for: "#blank", handle: b)
      // Each open is timed for a second from its click, a Peek's and, with the switch off, a new page's: the browser a
      // link opens in costs a long frame or two either way (Chromium creating it); the Peek's eye, cut-back, blur and
      // shadow must add no more than a frame or two to that.
      @MainActor func timed(_ open: () async throws -> Void) async throws -> (worst: Double, excess: Double) {
        let timer = E2EFrameTimer()
        timer.start(on: try ctx.unwrap(w.contentView, "content view"))
        try await open()
        await ctx.sleep(1)
        let frames = timer.stop()
        return (frames.max() ?? 0, frames.reduce(0) { $0 + max(0, $1 - timer.refreshMs) })
      }
      var peeks: [(worst: Double, excess: Double)] = [], pages: [(worst: Double, excess: Double)] = [], closes: [Double] = []
      var resized = false
      for round in 1...5 {
        try await ctx.waitUntil("round \(round): the page is whole", timeout: 3) { whole() }
        peeks.append(try await timed {
          await E2EInput.click(at: point, in: w)
          try await ctx.waitUntil("round \(round): Peek shows", timeout: 6) { peek() != nil }
        })
        resized = resized || b.view.convert(b.view.bounds, to: nil) != pageFrame
        closes.append(try await timed {
          await E2EInput.press(.escape, in: w)
          try await ctx.waitUntil("round \(round): Peek closed", timeout: 3) { peek() == nil }
        }.excess)
      }
      app.preferences.peekLockedPageLinks = false
      for round in 1...3 {
        try await ctx.waitUntil("page \(round): back on the locked page", timeout: 4) { ctx.isDisplayed(d, w, page) && whole() }
        let before = ctx.children(d, t.ws, of: page).count
        pages.append(try await timed {
          await E2EInput.click(at: point, in: w)
          try await ctx.waitUntil("page \(round): a subpage shows", timeout: 6) {
            ctx.children(d, t.ws, of: page).count == before + 1 && !ctx.isDisplayed(d, w, page)
          }
        })
        await d.e2eSelectTab(id: page)
      }
      app.preferences.peekLockedPageLinks = true
      try await ctx.waitUntil("back on the locked page", timeout: 4) { ctx.isDisplayed(d, w, page) && whole() }
      func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
      let peekWorst = median(peeks.map { $0.worst }), peekExcess = median(peeks.map { $0.excess })
      let pageWorst = median(pages.map { $0.worst }), pageExcess = median(pages.map { $0.excess })
      ctx.metric("peek.open.worst_ms", peekWorst)
      ctx.metric("peek.open.dropped_ms", peekExcess)
      ctx.metric("peek.close.dropped_ms", median(closes))
      ctx.metric("page.open.worst_ms", pageWorst)
      ctx.metric("page.open.dropped_ms", pageExcess)
      ctx.log("Peek: worst \(Int(peekWorst)) ms, dropped \(Int(peekExcess)) ms (\(peeks.map { Int($0.excess) })); closing dropped \(Int(median(closes))) ms; "
              + "a new page: worst \(Int(pageWorst)) ms, dropped \(Int(pageExcess)) ms (\(pages.map { Int($0.excess) }))")
      ctx.expect(!resized, "the page behind never moved or resized")
      ctx.expect(peekWorst <= pageWorst + 34, "opening a Peek: its longest frame is no longer than a new page's, give or take two",
                 "Peek \(Int(peekWorst)) ms, page \(Int(pageWorst)) ms")
      ctx.expect(peekExcess <= pageExcess + 50, "opening a Peek drops no more than a new page does, give or take three frames",
                 "Peek \(Int(peekExcess)) ms, page \(Int(pageExcess)) ms")
      ctx.expect(median(closes) <= 50, "closing it drops three frames at most", "\(closes.map { Int($0) })")

      // Its buttons' tooltips: on the button's left (above would cover the button over it), 0.3 s after the pointer
      // rests on it. The pointer comes onto the button from the link: a click doesn't move the real pointer, which an
      // earlier launch can have left where the button shows, and a hover to where the pointer already is starts none.
      await E2EInput.hover(to: point, in: w)
      await E2EInput.click(at: point, in: w)
      try await ctx.waitUntil("Peek shows for the tooltip", timeout: 6) { peek() != nil }
      try await ctx.waitUntil("its buttons show", timeout: 3) { E2EViewFrames.frame("peek.keep", in: w) != nil }
      await ctx.sleep(0.6)
      let keep = try ctx.unwrap(E2EViewFrames.frame("peek.keep", in: w), "keep button")
      let hovered = CACurrentMediaTime()
      await E2EInput.hover(to: NSPoint(x: keep.midX, y: keep.midY), in: w)
      @MainActor func tip() -> NSWindow? { w.childWindows?.first { $0.isVisible && $0 is DewToolTipWindow } }
      do {
        try await ctx.waitUntil("the keep button's tooltip shows", timeout: 3) { tip() != nil }
      } catch {
        // A tooltip shows only while Dew is the active app, with nothing over the button: say what held it back.
        ctx.log("no tooltip: app active \(NSApp.isActive), window key \(w.isKeyWindow), front \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"); last refusal: \(DewToolTipCenter.shared.lastRefusal)")
        if let other = UISuites.otherWindowTakingPointer(w, keep) { throw E2EEnvBlocked(description: "keep button: \(other)") }
        throw error
      }
      let delay = (CACurrentMediaTime() - hovered) * 1000
      ctx.metric("peek.tooltip_ms", delay)
      ctx.log("tooltip after \(Int(delay)) ms")
      ctx.expect(delay < 700, "the tooltip shows on time (0.3 s, not later)", "\(Int(delay)) ms")
      let bubble = try ctx.unwrap((tip() as? DewToolTipWindow)?.layout?.bubble, "tooltip")
      let keepOnScreen = w.convertToScreen(keep)
      ctx.expect(bubble.maxX <= keepOnScreen.minX - DewToolTipMetrics.gap + 1 && abs(bubble.midY - keepOnScreen.midY) < 1,
                 "on the button's left, level with it", "bubble \(bubble) button \(keepOnScreen)")
      // Faded in: the bubble beside Peek's buttons. Our own windows only (the bubble's and the main window): a capture of
      // the screen asks macOS for screen-capture approval, which a new build's first run raised on the test Macs.
      await ctx.sleep(0.25)
      if let tipWindow = tip(), let image = E2ECapture.windowsImage([CGWindowID(tipWindow.windowNumber), CGWindowID(w.windowNumber)]),
         let png = E2ECapture.pngData(image) {
        ctx.attach(png, name: "tooltip-peek-keep.png", allowedWhenPrivate: E2EPrivacy.keepsCaptures)
      }
    }
  }
}
