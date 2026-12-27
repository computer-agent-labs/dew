#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The quick-click step's down, sent once as its alert's card comes up.
private final class QuickClickDown { var sent = false }

/// The grow step's samples of the side page's width and edges, and the side card's shadow.
private final class GrowWidths {
  var seen: [CGFloat] = []; var minXs: [CGFloat] = []; var maxXs: [CGFloat] = []; var shadow: [Float] = []
  /// Each sample as drawn and as laid out, with the motions on the page's and the pane's layers: attached when the page
  /// wasn't still, so a failure comes with its frames.
  var frames: [String] = []
}

/// A page's cards (its pop-up, its site's questions, its alerts) are its own (`PageCards`): each shows
/// over its page wherever the page shows and dims only that page; in split view each page has its own; a question stays
/// with its page, unanswered, while the page is hidden; an alert goes and comes back with its page, in the main window
/// and from a mini-window. Each step fails on the window-wide cards before it (one list per window, its follow rules).
extension UISuites {
  /// The page that asks for its location, from the fixtures' other origin: the specs before these ask this origin for
  /// notifications, and Chromium stops a site asking for a permission after its third "not now" (its embargo).
  static func askingPage(_ ctx: E2EContext) throws -> URL {
    let fixtures = try ctx.unwrap(ctx.fixtures, "fixture server")
    return try ctx.unwrap(fixtures.altOrigin.map { _ in fixtures.url("/agent/permissions.html", alt: true) }, "the fixtures' other origin")
  }

  func addPageCardsTests(_ s: E2ESuite) {
    s.test("page cards: a page's question is drawn in its pane's card layer, over the page", timeout: 60,
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Page cards layer", tree: [("asker", [])], urls: [try Self.askingPage(ctx)])
      try await ctx.clickRow(d, w, t["asker"])
      let asker = try await ctx.readyBrowser(d, w, t["asker"], fixtureReady: false)
      ctx.onCleanup { app.cards.dismissAllInWindow(closingPopups: true) }
      _ = try await ctx.js(asker, "(document.getElementById('locate').click(), 1)", userGesture: true)
      try await ctx.waitUntil("the question shows", timeout: 6) { d.e2ePresentedModalIDs().contains { $0.hasPrefix("perm.") } }
      await ctx.sleep(0.5)
      @MainActor func layers(in view: NSView) -> [PageCardsLayerView] {
        (view as? PageCardsLayerView).map { [$0] } ?? view.subviews.flatMap { layers(in: $0) }
      }
      let all = layers(in: try ctx.unwrap(w.contentView?.superview, "frame view"))
      for layer in all {
        ctx.log("layer \(layer.tabID?.uuidString.prefix(8) ?? "none") frame \(NSStringFromRect(layer.convert(layer.bounds, to: nil))) "
                + "subviews \(layer.subviews.map { NSStringFromRect($0.frame) }) hidden \(layer.isHiddenOrHasHiddenAncestor)")
      }
      ctx.log("hosts made \(PageCards.hostsMade); this page's host \(PageCards.host(for: UUID(uuidString: t["asker"])!).map { NSStringFromRect($0.frame) } ?? "none")")
      let page = asker.view.convert(asker.view.bounds, to: nil)
      let holding = all.first { $0.tabID?.uuidString == t["asker"] && !$0.subviews.isEmpty }
      ctx.expect(holding != nil, "the page's card layer holds its card")
      if let holding {
        let frame = holding.convert(holding.bounds, to: nil)
        ctx.expect(frame.contains(CGRect(x: page.midX - 10, y: page.midY - 10, width: 20, height: 20)), "it is over the page",
                   "\(frame) vs page \(page)")
      }
      ctx.capture(w, "page-card-layer-question")
    }


    s.test("page cards: in split view each page's card shows over its own page, both at once; the other page takes clicks; a question and an alert fit the narrowest side pane",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Page cards split", tree: [("main", []), ("side", [])],
                                      urls: [try ctx.fixture("/popup/opener.html"), try Self.askingPage(ctx)])
      try await ctx.clickRow(d, w, t["main"])
      let main = try await ctx.readyBrowser(d, w, t["main"])
      let sideTab = try ctx.unwrap(app.library.tab(withID: UUID(uuidString: t["side"])!), "the side page")
      let workspace = try ctx.unwrap(app.currentWorkspace, "workspace")
      app.actions.setSecondary(sideTab, in: workspace)
      app.effects.setSplitScreen(open: true)
      ctx.onCleanup { app.effects.setSplitScreen(open: false) }
      try await ctx.waitUntil("the side page shows", timeout: 8) {
        d.e2eBrowser(tabID: t["side"]).map { $0.view.window === w && !$0.state.isLoading } ?? false
      }
      let side = try ctx.unwrap(d.e2eBrowser(tabID: t["side"]), "side browser")
      ctx.onCleanup { app.cards.dismissAllInWindow(closingPopups: true) }

      try await ctx.step("the side page asks: the main page still takes a click") {
        _ = try await ctx.js(side, "(document.getElementById('locate').click(), 1)", userGesture: true)
        try await ctx.waitUntil("the side page's question shows", timeout: 6) { d.e2ePresentedModalIDs().contains { $0.hasPrefix("perm.") } }
        await ctx.sleep(0.5)
        _ = try await ctx.js(main, "(window.__clicks = 0, document.addEventListener('mousedown', function () { window.__clicks++ }), 1)")
        let frame = main.view.convert(main.view.bounds, to: nil)
        await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.maxY - 80), in: w)
        try await ctx.waitForJS(main, "window.__clicks > 0", timeout: 3)
        ctx.expect(d.e2ePresentedModalIDs().contains { $0.hasPrefix("perm.") }, "the side page's question is still up")
        ctx.capture(w, "split-question-over-side-page")
      }

      // The side pane at its narrowest, under the card's own width: the card fits the pane (`modalCardRoom`).
      let width = app.rightPanel.width
      ctx.onCleanup { app.rightPanel.width = width }
      @MainActor func narrowSide() async throws -> NSRect {
        app.rightPanel.width = RightPanelState.minWidth
        // The pane, not the page: a page blocked in alert() keeps its size until it's answered (`keepPageSize`).
        let container = try ctx.unwrap(side.view.superview as? BrowserContainerView, "the side page's container")
        try await ctx.waitUntil("the side pane is at its narrowest", timeout: 4) {
          container.currentPageSize.width <= RightPanelState.minWidth
        }
        let pane = container.convert(container.bounds, to: nil)
        // Given time to lay the card out again; the expects say what's wrong if it never fits.
        try? await ctx.waitUntil("the card fits the pane", timeout: 3) {
          UIAnchors.frame("contentModal.card", in: w).map { pane.insetBy(dx: -0.5, dy: -0.5).contains($0) } ?? false
        }
        return pane
      }
      @MainActor func expectInside(_ pane: NSRect, _ what: String, buttons: [String]) throws {
        let inside = pane.insetBy(dx: -0.5, dy: -0.5)
        let card = try ctx.unwrap(UIAnchors.frame("contentModal.card", in: w), "the \(what) card")
        ctx.expect(inside.contains(card), "the \(what) card lies inside the narrowest pane", "card \(card), pane \(pane)")
        for title in buttons {
          let button = try ctx.unwrap(UIAnchors.frame("promptModal.button.\(title)", in: w), "the \(what) card's \(title)")
          ctx.expect(card.contains(button), "the \(what) card's \(title) lies inside the card", "\(title) \(button), card \(card)")
        }
      }

      try await ctx.step("the side pane at its narrowest: the side page's question fits it") {
        let pane = try await narrowSide()
        // Location: Chrome can allow it once, so Allow once / Don't allow, each with its ⌄ (`PageCards.answers`).
        try expectInside(pane, "question", buttons: ["Allow once", "Don't allow"])
        ctx.capture(w, "split-narrowest-question-side")
        app.rightPanel.width = width
        try await ctx.waitUntil("the side pane is back to its width", timeout: 4) {
          side.view.convert(side.view.bounds, to: nil).width > RightPanelState.minWidth
        }
      }

      try await ctx.step("the main page's pop-up shows over it with the side page's question still up") {
        await E2EInput.click(at: try await ctx.windowPoint(for: "#open-manual", handle: main), in: w)
        try await ctx.waitUntil("the pop-up's page is in the window", timeout: 6) {
          d.e2ePresentedPopupTabID().flatMap(d.e2eBrowser(tabID:))?.view.window === w
        }
        let popup = try ctx.unwrap(d.e2ePresentedPopupTabID().flatMap(d.e2eBrowser(tabID:)), "the pop-up")
        ctx.expect(d.e2ePresentedModalIDs().contains { $0.hasPrefix("perm.") }, "the side page's question is still up too")
        let popupFrame = popup.view.convert(popup.view.bounds, to: nil)
        let sideFrame = side.view.convert(side.view.bounds, to: nil)
        ctx.expect(!popupFrame.intersects(sideFrame), "the pop-up is over the main page, not the side page",
                   "\(popupFrame) vs side \(sideFrame)")
        await ctx.sleep(0.5)
        ctx.capture(w, "split-popup-main-question-side")
      }

      try await ctx.step("the side pane at its narrowest: the side page's alert fits it") {
        _ = try await ctx.js(side, "(setTimeout(function () { alert('Hello from the side page') }, 0), 1)")
        try await ctx.waitUntil("the side page's alert shows", timeout: 6) { d.e2ePresentedModalIDs().contains { $0.hasPrefix("js.") } }
        let pane = try await narrowSide()
        try expectInside(pane, "alert", buttons: ["Got it!"])
        ctx.capture(w, "split-narrowest-alert-side")
      }
    }

    // Clicking on and on at an alert's button never answered it: AppKit sent the quick clicks after the first to the
    // view the first hit, the page under the card, blocked on its alert (`PageCardsLayerView.asFirstClick`). With a
    // longer pause first (two misses in 100), a click after the pause lands on the card and answers it, the next opens
    // the alert again from the page, and the quick clicks after went to the first card's view, gone.
    s.test("page cards: clicking on and on at an alert's button answers its alert, as a first click would, also when the clicks began on an earlier alert's card: the main page and the side page",
           timeout: 150, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Page cards quick clicks", tree: [("main", []), ("side", [])],
                                      urls: [try ctx.fixture("/tab", ["n": "main"]), try ctx.fixture("/tab", ["n": "side"])])
      try await ctx.clickRow(d, w, t["main"])
      let main = try await ctx.readyBrowser(d, w, t["main"])
      let workspace = try ctx.unwrap(app.currentWorkspace, "workspace")
      app.actions.setSecondary(try ctx.unwrap(app.library.tab(withID: UUID(uuidString: t["side"])!), "the side page"), in: workspace)
      app.effects.setSplitScreen(open: true)
      ctx.onCleanup { app.effects.setSplitScreen(open: false) }
      try await ctx.waitUntil("the side page shows", timeout: 8) {
        d.e2eBrowser(tabID: t["side"]).map { $0.view.window === w && !$0.state.isLoading } ?? false
      }
      let side = try ctx.unwrap(d.e2eBrowser(tabID: t["side"]), "side browser")
      ctx.onCleanup { app.cards.dismissAllInWindow(closingPopups: true) }
      @MainActor func alertUp() -> Bool { d.e2ePresentedModalIDs().contains { $0.hasPrefix("js.") } }
      /// One click at `point` with the click count macOS gives the n-th quick click at one spot (a double, a triple …).
      @MainActor func click(_ point: NSPoint, count: Int) async {
        if let e = E2EInput.mouseEvent(.leftMouseDown, at: point, in: w, clickCount: count) { E2EInput.dispatch(e) }
        await ctx.sleep(0.04)
        if let e = E2EInput.mouseEvent(.leftMouseUp, at: point, in: w, clickCount: count, pressure: 0) { E2EInput.dispatch(e) }
      }
      /// Quick clicks at `point`, counting on from `from`, 200 ms apart, until the alert up now is answered (at most 6).
      @MainActor func clickOn(_ point: NSPoint, from: Int, _ log: inout [String]) async -> Bool {
        for n in from..<(from + 6) {
          await click(point, count: n)
          if await ctx.poll(timeout: 0.16, interval: 0.02, { !alertUp() }) { log.append("c\(n) answered"); return true }
          log.append("c\(n) up")
        }
        return false
      }

      for (which, page, pane) in [("main", main, FocusedPane.primary), ("side", side, FocusedPane.secondary)] {
        try await ctx.env.ensureForeground(w)
        _ = try await ctx.js(page, "(function(){let b=document.getElementById('quick-alert');if(!b){b=document.createElement('button');b.id='quick-alert';b.textContent='alert()';b.style.cssText='position:fixed;left:20px;top:120px;width:120px;height:40px;z-index:99999';b.onclick=function(){alert('Hello from the '+document.title)};document.body.appendChild(b)}return 1})()")
        let point = try await ctx.windowPoint(for: "#quick-alert", handle: page)
        /// An alert opened again by a later click lands on the button: answered in its pane before the next case.
        @MainActor func clear() async throws {
          if workspace.liveState.focusedOn != pane { workspace.liveState.focusedOn = pane }
          for _ in 0..<4 where alertUp() {
            await E2EInput.press(.returnKey, in: w)
            await ctx.sleep(0.5)
          }
          try await ctx.waitUntil("\(which): no alert left", timeout: 4) { !alertUp() }
          await ctx.sleep(NSEvent.doubleClickInterval + 0.1)
        }

        try await ctx.step("\(which) page: a click on its alert() button, then quick clicks at the same spot") {
          var log: [String] = []
          await click(point, count: 1)
          try await ctx.waitUntil("\(which): the alert shows", timeout: 5) { alertUp() }
          log.append("c1 opened it")
          let answered = await clickOn(point, from: 2, &log)
          ctx.expect(answered, "\(which): the quick clicks after the one that opened the alert answer it", log.joined(separator: ", "))
          try await clear()
        }

        try await ctx.step("\(which) page: after a pause a click answers the alert, the next opens it again, the quick clicks after answer the new one") {
          var log: [String] = []
          _ = try await ctx.js(page, "(setTimeout(function () { alert('Hello again') }, 0), 1)")
          try await ctx.waitUntil("\(which): the alert shows", timeout: 5) { alertUp() }
          await ctx.sleep(NSEvent.doubleClickInterval + 0.15)
          await click(point, count: 1)
          let first = await ctx.poll(timeout: 0.2, interval: 0.02) { !alertUp() }
          ctx.expect(first, "\(which): a click after a pause answers the alert, as a first click")
          log.append(first ? "c1 answered" : "c1 up")
          await click(point, count: 2)
          let again = await ctx.poll(timeout: 0.3, interval: 0.02) { alertUp() }
          ctx.expect(again, "\(which): the next quick click lands on the button and opens the alert again")
          log.append(again ? "c2 opened it again" : "c2 opened nothing")
          if again {
            let answered = await clickOn(point, from: 3, &log)
            ctx.expect(answered, "\(which): the quick clicks after it answer the new alert", log.joined(separator: ", "))
          }
          try await clear()
        }

        // The quick click right as the card comes up: in the turn it's attached, before the window's display pass lays
        // it out (a run loop observer ahead of that pass). It took nothing: the card's views weren't at their places yet.
        try await ctx.step("\(which) page: a quick click in the turn its alert's card comes up answers it") {
          await click(point, count: 1)
          let down = QuickClickDown()
          let observer = CFRunLoopObserverCreateWithHandler(kCFAllocatorDefault, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { _, _ in
            MainActor.assumeIsolated {
              guard !down.sent, alertUp() else { return }
              down.sent = true
              if let e = E2EInput.mouseEvent(.leftMouseDown, at: point, in: w, clickCount: 2) { E2EInput.dispatch(e, via: .send) }
            }
          }
          CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
          try? await ctx.waitUntil("\(which): the alert shows", timeout: 5) { down.sent }
          CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
          ctx.expect(down.sent, "\(which): the alert showed and the click went down as it came up")
          await ctx.sleep(0.04)
          if let e = E2EInput.mouseEvent(.leftMouseUp, at: point, in: w, clickCount: 2, pressure: 0) { E2EInput.dispatch(e, via: .send) }
          let answered = await ctx.poll(timeout: 0.3, interval: 0.02) { !alertUp() }
          ctx.expect(answered, "\(which): the quick click as the card came up answers the alert")
          try await clear()
        }
      }
    }

    // A card wider than the right panel grows the panel while it shows, and the panel goes back to its size once the
    // card closes (`AppState.fitSideCard`). The pane itself: the split's side pane a popped-out page comes back to is
    // the same one only when SwiftUI keeps it across the panel's open, so the end-to-end step can't always reach it;
    // this does, every time. A page blocked in alert() keeps its size here, leaves (a mini-window takes it, the pane
    // empty), is answered there and comes back to this pane, now wider: it fits the pane, unfilled.
    s.test("page cards: a pane that kept a blocked page's size drops it when the page leaves; back, the page fits the pane, unfilled",
           timeout: 20) { ctx in
      let fill = NSColor.systemRed.cgColor
      let pane = BrowserContainerView(frame: CGRect(x: 0, y: 0, width: 200, height: 400))
      let elsewhere = BrowserContainerView(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
      let page = NSView(frame: .zero)
      pane.show(page, frame: CGRect(x: 0, y: 0, width: 200, height: 400))
      pane.keepPageSize(of: page, fill: fill)
      pane.frame.size.width = 300
      pane.show(page, frame: CGRect(x: 0, y: 0, width: 300, height: 400))
      ctx.expect(page.frame.width == 200 && pane.layer?.backgroundColor != nil, "blocked, the page keeps its size, the pane filled past it",
                 "page \(page.frame.width), fill \(String(describing: pane.layer?.backgroundColor))")
      elsewhere.show(page, frame: CGRect(x: 0, y: 0, width: 300, height: 400))
      elsewhere.keepPageSize(of: page, fill: nil)
      pane.show(nil, frame: CGRect(x: 0, y: 0, width: 300, height: 400))
      pane.frame.size.width = 320
      pane.show(page, frame: CGRect(x: 0, y: 0, width: 320, height: 400))
      ctx.expect(page.superview === pane && page.frame.width == 320, "back, the page fits its pane", "page \(page.frame.width)")
      ctx.expect(pane.layer?.backgroundColor == nil, "back, the pane isn't filled", "\(String(describing: pane.layer?.backgroundColor))")
    }

    s.test("page cards: a side page's card wider than its pane grows the right panel for now; closed, the person's width is back (an alert, a pop-up asking for 500 pt, a drag while grown stands)",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Page cards grow", tree: [("main", []), ("side", [])],
                                      urls: [try ctx.fixture("/tab", ["n": "main"]), try ctx.fixture("/tab", ["n": "side"])])
      try await ctx.clickRow(d, w, t["main"])
      _ = try await ctx.readyBrowser(d, w, t["main"])
      let sideTab = try ctx.unwrap(app.library.tab(withID: UUID(uuidString: t["side"])!), "the side page")
      app.actions.setSecondary(sideTab, in: try ctx.unwrap(app.currentWorkspace, "workspace"))
      // The person's saved width comes back for the specs after this one: set while the panel is open, then closed.
      let savedWidth = app.rightPanel.savedWidth
      app.effects.setSplitScreen(open: true)
      ctx.onCleanup {
        app.cards.dismissAllInWindow(closingPopups: true)
        app.rightPanel.width = savedWidth
        app.effects.setSplitScreen(open: false)
      }
      try await ctx.waitUntil("the side page shows", timeout: 8) {
        d.e2eBrowser(tabID: t["side"]).map { $0.view.window === w && !$0.state.isLoading } ?? false
      }
      let side = try ctx.unwrap(d.e2eBrowser(tabID: t["side"]), "side browser")
      // The person's width: the narrowest.
      app.rightPanel.width = RightPanelState.minWidth
      @MainActor func pane() -> NSRect { side.view.convert(side.view.bounds, to: nil) }
      @MainActor func atPersonsWidth() -> Bool { abs(app.rightPanel.width - RightPanelState.minWidth) < 0.5 }
      try await ctx.waitUntil("the side pane is at its narrowest", timeout: 4) { atPersonsWidth() && pane().width < 200 }
      @MainActor func alertUp() -> Bool { d.e2ePresentedModalIDs().contains { $0.hasPrefix("js.") } }

      // The side page's widths while its pane moves, sampled every few milliseconds: one layout each way, at the grow's
      // start and at the give-back's end. A page resized on the way (in steps) held the window's frames until it had
      // drawn, and just after its alert it's busy: the give-back showed its start, one frame and its end.
      // The side card's shadow as drawn, where a `SideCardShadowView` hosts it (-1 without one: the app's shadow
      // doesn't fall on the main card). Found once, by its class's name; walking the window's views every sample kept
      // the main thread from going idle, and the panel's grow waits for that.
      func findShadow(_ v: NSView) -> NSView? { String(describing: type(of: v)) == "SideCardShadowView" ? v : v.subviews.lazy.compactMap(findShadow).first }
      let shadowLayer = (w.contentView?.superview ?? w.contentView).flatMap(findShadow)?.layer
      @MainActor func sideShadowOpacity() -> Float {
        guard let layer = shadowLayer else { return -1 }
        return (layer.presentation() ?? layer).opacity
      }
      // Where the page shows in the window, as drawn (the AppKit app moves its panes with Core Animation).
      @MainActor func shownInWindow() -> CGRect {
        guard let layer = side.view.layer, let root = w.contentView?.superview?.layer ?? w.contentView?.layer else { return .null }
        let shown = layer.presentation() ?? layer
        return shown.convert(shown.bounds, to: root.presentation() ?? root)
      }
      @MainActor func sampleWidths(for seconds: Double) -> (GrowWidths, Task<Void, Never>) {
        let widths = GrowWidths()
        let start = CACurrentMediaTime()
        let task = Task { @MainActor in
          while CACurrentMediaTime() - start < seconds {
            let shown = shownInWindow()
            widths.shadow.append(sideShadowOpacity())
            widths.minXs.append(shown.minX)
            widths.maxXs.append(shown.maxX)
            if let pane = side.view.superview {
              let paneShown = pane.layer.map { ($0.presentation() ?? $0).frame }.map(NSStringFromRect) ?? "-"
              let keys = { (v: NSView) in (v.layer?.animationKeys() ?? []).joined(separator: ",") }
              widths.frames.append(String(format: "%7.1f ms  page shown %.1f…%.1f, laid out %@; pane laid out %@, shown %@; motions page [%@] pane [%@]",
                                          (CACurrentMediaTime() - start) * 1000, shown.minX, shown.maxX,
                                          NSStringFromRect(side.view.convert(side.view.bounds, to: nil)),
                                          NSStringFromRect(pane.convert(pane.bounds, to: nil)), paneShown, keys(side.view), keys(pane)))
            }
            let w = side.view.frame.width
            // Over a point: a spring that stops a fraction short of its end is fitted there by the settle pass, then
            // once more when the layout lands on the end (the shared hold's, not this motion's).
            if widths.seen.last.map({ abs($0 - w) > 1 }) ?? true { widths.seen.append(w) }
            try? await Task.sleep(for: .milliseconds(4))
          }
        }
        return (widths, task)
      }

      // A page blocked in alert() can't lay out until it's answered, and then laid out
      // first at the size it was given meanwhile (the grown pane's, the whole give-back long). It keeps its size while the
      // card is up and the pane moves back, the pane past it filled with the color its view shows where it hasn't drawn.
      try await ctx.step("an alert grows it to fit, the page kept at its size and the pane past it filled; answered, it lays out at no other width; closed, the person's width is back") {
        // From a page that has fitted its narrowest pane (its settle pass), not one still on its way there: its view at the
        // pane's width and still across two reads, and the page itself laid out there (`innerWidth`). Under load the
        // renderer lagged the view: the alert came at the old 390 pt, and the answer's settle to 190 read as a layout at
        // the grown width; and the settle pass's sub-point refit (190.5 to 190) read as the page moving.
        let container = try ctx.unwrap(side.view.superview as? BrowserContainerView, "the side page's container")
        var lastWidth: CGFloat = -1
        try await ctx.waitUntil("the side page has laid out at its narrowest pane's width, settled", timeout: 8, poll: 0.1) {
          let width = side.view.frame.width
          defer { lastWidth = width }
          guard abs(width - container.currentPageSize.width) < 0.5, width == lastWidth else { return false }
          let inner = (try? await ctx.js(side, "innerWidth").double) ?? -1
          return abs(inner - width.rounded()) <= 1
        }
        let narrow = side.view.frame.width
        // The page's own widths from the moment alert() returns: each one it lays out at (ResizeObserver: a frame's layout).
        let before = try await ctx.js(side, """
          (function () {
            window.__widths = [];
            new ResizeObserver(function () { if (window.__answered) __widths.push(innerWidth) }).observe(document.documentElement);
            setTimeout(function () { alert('Hello from the side page'); window.__answered = 1; __widths.push(innerWidth) }, 0);
            return innerWidth;
          })()
          """).double ?? 0
        let (grow, growing) = sampleWidths(for: 1.2)
        try await ctx.waitUntil("the side page's alert shows", timeout: 6) { alertUp() }
        let need = Metrics.modalWidthSkinny + 2 * PopupCardMetrics.margin
        try await ctx.waitUntil("the panel grows for the card", timeout: 4) { container.currentPageSize.width >= need - 0.5 }
        await growing.value
        ctx.expect(grow.seen.count == 1, "the side page kept its size as the pane grew", "\(grow.seen)")
        // The page keeps still: a page moving beside the fill was redrawn at each place and showed a line.
        // Within 1.5 pt: the pane's width and place land in separate passes, and the AppKit app's two Core Animation motions
        // don't cancel exactly, so a still page wobbles up to about a point at the end of a slide (measured 0.17–1.0 pt); a
        // page moving with its pane moved the whole grow (141 pt).
        let stillWithin: CGFloat = 1.5
        @MainActor func still(_ xs: [CGFloat]) -> Bool { (xs.max() ?? 0) - (xs.min() ?? 0) <= stillWithin }
        // In a recording the side card's shadow, set where the card would rest, lay over the main card as a
        // gray line until the divider got there. It waits out the move now and is back once the card has landed.
        if grow.shadow.contains(where: { $0 >= 0 }) {
          ctx.expect((grow.shadow.min() ?? 1) < 0.05, "the side card's shadow is hidden while the pane grows", "\(grow.shadow.min() ?? -1)")
          ctx.expect(sideShadowOpacity() == 1, "the side card's shadow is back once it has landed", "\(sideShadowOpacity())")
        }
        if !(still(grow.minXs) && still(grow.maxXs)) { _ = ctx.attach(Data(grow.frames.joined(separator: "\n").utf8), name: "grow-frames.txt") }
        ctx.expect(still(grow.minXs) && still(grow.maxXs), "the side page stayed where it was on screen as the pane grew",
                   "left \(grow.minXs.min() ?? 0)…\(grow.minXs.max() ?? 0), right \(grow.maxXs.min() ?? 0)…\(grow.maxXs.max() ?? 0)")
        ctx.expect(abs(side.view.frame.width - narrow) < 0.5, "the side page is at its narrow width", "\(side.view.frame.width), was \(narrow)")
        let fill = container.layer?.backgroundColor
        let pageColor = side.view.layer?.backgroundColor ?? side.state.pageBackgroundColor?.nsColor.cgColor
        ctx.expect(fill != nil && pageColor != nil && fill == pageColor, "the pane past the page shows the page's own fill",
                   "fill \(String(describing: fill)), page \(String(describing: pageColor))")
        let card = try ctx.unwrap(UIAnchors.frame("contentModal.card", in: w), "the alert's card")
        let paneFrame = container.convert(container.bounds, to: nil)
        ctx.expect(abs(card.width - Metrics.modalWidthSkinny) <= 1, "the card at its own width", "\(card.width)")
        ctx.expect(paneFrame.insetBy(dx: -0.5, dy: -0.5).contains(card), "the card inside the pane", "card \(card), pane \(paneFrame)")
        ctx.expectEqual(app.rightPanel.savedWidth, RightPanelState.minWidth, "the person's width is kept, not the grown one")
        ctx.capture(w, "grow-alert-side")
        let (back, givingBack) = sampleWidths(for: 1.2)
        app.cards.dismissAllInWindow()
        try await ctx.waitUntil("closed, the person's width is back", timeout: 4) { !alertUp() && atPersonsWidth() }
        await givingBack.value
        ctx.expect(back.seen.count == 1, "the side page kept its size as the pane gave back", "\(back.seen)")
        if !(still(back.minXs) && still(back.maxXs)) { _ = ctx.attach(Data(back.frames.joined(separator: "\n").utf8), name: "give-back-frames.txt") }
        ctx.expect(still(back.minXs) && still(back.maxXs), "the side page stayed where it was on screen as the pane gave back",
                   "left \(back.minXs.min() ?? 0)…\(back.minXs.max() ?? 0), right \(back.maxXs.min() ?? 0)…\(back.maxXs.max() ?? 0)")
        ctx.expect(abs(side.view.frame.width - container.currentPageSize.width) < 0.5, "given back, the side page fits its pane exactly",
                   "page \(side.view.frame.width), pane \(container.currentPageSize.width)")
        ctx.expect(container.layer?.backgroundColor == nil, "given back, the pane's fill is gone", "\(String(describing: container.layer?.backgroundColor))")
        try await Task.sleep(for: .milliseconds(300))
        let widths = try await ctx.js(side, "JSON.stringify(window.__widths)").string ?? "?"
        let laidOut = (try? JSONDecoder().decode([Double].self, from: Data(widths.utf8))) ?? []
        // Its own width: within the settle pass's sub-point refit (a pixel either way), not the grown pane's.
        ctx.expect(!laidOut.isEmpty && laidOut.allSatisfy { abs($0 - before) <= 1.5 }, "answered, the page laid out at its own width only",
                   "\(widths), its width \(before)")
      }

      // The panel grows for the card as laid out, widened to keep its title on one line, up to 460 pt.
      try await ctx.step("a site's question whose title needs more than 300 pt grows it to the card as laid out, up to 460 pt, the usual margin each side; answered, the person's width is back") {
        let container = try ctx.unwrap(side.view.superview as? BrowserContainerView, "the side page's container")
        let pageWidth = side.view.frame.width
        @MainActor func rightGap() -> CGFloat { container.convert(container.bounds, to: nil).maxX - side.view.convert(side.view.bounds, to: nil).maxX }
        let gapBefore = rightGap()
        let request = MockPermissionRequest.make(origin: URL(string: "https://appointments.northbay-dental-clinic.example.com"), kinds: [.geolocation])
        let modal = ModalPresenter.Modal.permission(request, tabTitle: nil)
        let list = PageCards.presenter(for: sideTab.id)
        list.present(modal, for: sideTab.id)
        ctx.onCleanup { list.remove(id: modal.id) }
        try await ctx.waitUntil("the panel grows for the card", timeout: 4) { app.rightPanel.temporaryWidth != nil }
        var last: CGRect?
        try await ctx.waitUntil("its card stops moving", timeout: 5, poll: 0.05) {
          let now = UIAnchors.frame("contentModal.card", in: w)
          defer { last = now }
          return now != nil && now == last
        }
        let card = try ctx.unwrap(last, "its card")
        let paneFrame = container.convert(container.bounds, to: nil)
        // Up to 460 pt (`ModalButtonRow.widestCard`).
        ctx.expect(card.width > Metrics.modalWidthSkinny + 1 && card.width <= 461, "widened past its own width, up to 460",
                   "\(card.width)")
        // Its title on one line, unless it needs more than the 460 pt card (this host does: wrapped in the widest card).
        let title = try ctx.unwrap(UIAnchors.frame("contentModal.title", in: w), "its title")
        ctx.expect(title.height < 40 || card.width >= 459, "its title on one line, or the card at its widest", "\(title.height) in \(card.width)")
        ctx.expect(paneFrame.insetBy(dx: -0.5, dy: -0.5).contains(card), "the card inside the grown pane", "card \(card), pane \(paneFrame)")
        ctx.expect(abs(paneFrame.width - card.width - 2 * PopupCardMetrics.margin) <= 1.5, "the usual margin each side",
                   "pane \(paneFrame.width), card \(card.width)")
        // The page under it keeps its size, held to the pane's right, as under an alert: it doesn't lay out again under the
        // card and move what the person was clicking.
        ctx.expect(abs(side.view.frame.width - pageWidth) < 0.5, "the page under it keeps its size", "\(side.view.frame.width) vs \(pageWidth)")
        ctx.expect(abs(rightGap() - gapBefore) < 0.5, "held to the pane's right", "\(rightGap()) vs \(gapBefore)")
        ctx.capture(w, "grow-widened-side")
        list.remove(id: modal.id)
        try await ctx.waitUntil("answered, the person's width is back", timeout: 4) { atPersonsWidth() && app.rightPanel.temporaryWidth == nil }
      }

      // The hold is worked out wherever the panel is fitted to the side page's cards, not only as they change: a page
      // shown as the side page with its question already up keeps its size too.
      try await ctx.step("a side page shown again with its question already up: the panel grows for it and the page keeps its size") {
        let pageWidth = side.view.frame.width
        app.effects.setSplitScreen(open: false)
        try await ctx.waitUntil("the side page is put away", timeout: 6) { !app.splitScreenShowsSideTab }
        let request = MockPermissionRequest.make(origin: URL(string: "https://appointments.northbay-dental-clinic.example.com"), kinds: [.geolocation])
        let modal = ModalPresenter.Modal.permission(request, tabTitle: nil)
        let list = PageCards.presenter(for: sideTab.id)
        list.present(modal, for: sideTab.id)
        ctx.onCleanup { list.remove(id: modal.id) }
        app.effects.setSplitScreen(open: true)
        try await ctx.waitUntil("shown again, the panel grows for its card", timeout: 6) {
          app.splitScreenShowsSideTab && side.view.window === w && app.rightPanel.temporaryWidth != nil
        }
        try await Task.sleep(for: .milliseconds(900))
        ctx.expect(abs(side.view.frame.width - pageWidth) < 0.5, "the page keeps its size", "\(side.view.frame.width) vs \(pageWidth)")
        list.remove(id: modal.id)
        try await ctx.waitUntil("answered, the person's width is back", timeout: 4) { atPersonsWidth() && app.rightPanel.temporaryWidth == nil }
        try await ctx.waitUntil("the side page at its pane's width again", timeout: 4) { pane().width < 200 }
      }

      // A page that leaves its pane while its alert is up and is answered elsewhere comes back to
      // fit its pane: what its old pane kept for it is over.
      try await ctx.step("a side page's alert, popped out and answered in its mini-window, the page back as the side page in a wider panel: it fits its pane, unfilled") {
        let container = side.view.superview
        _ = try await ctx.js(side, "(setTimeout(function () { alert('Hello again') }, 0), 1)")
        try await ctx.waitUntil("the side page's alert shows", timeout: 6) { alertUp() }
        try await ctx.waitUntil("the panel grows for the card", timeout: 4) { !atPersonsWidth() }
        app.effects.openInMiniWindow(sideTab)
        try await ctx.waitUntil("the side page is in its mini-window", timeout: 6) {
          sideTab.liveState.miniWindowID != nil && side.view.window != nil && side.view.window !== w
        }
        try ctx.unwrap(PageCards.existingPresenter(for: sideTab.id), "the side page's cards").dismiss()
        try await ctx.waitUntil("answered in the mini-window", timeout: 4) { !alertUp() }
        app.effects.returnFromMiniWindow(sideTab)
        try await ctx.waitUntil("the mini-window closed", timeout: 6) { sideTab.liveState.miniWindowID == nil }
        app.goToTab(try ctx.unwrap(UUID(uuidString: t["main"]), "main id"))
        app.actions.setSecondary(sideTab, in: try ctx.unwrap(app.currentWorkspace, "workspace"))
        app.effects.setSplitScreen(open: true)
        // Back, and the panel no longer grown for the card it had: a width set while it's grown is the person's over it.
        try await ctx.waitUntil("the page back as the side page", timeout: 8) {
          side.view.window === w && app.displayedSecondaryTab === sideTab && app.rightPanel.temporaryWidth == nil
        }
        // The pane it's in now: the split's side pane is sometimes built afresh on the way back (SwiftUI's identity for it
        // across the panel's open), the one it left out of the window at its old size. Back in the same one, that one's
        // kept size is over (the re-review's case); in a new one there's none.
        let back = try ctx.unwrap(side.view.superview as? BrowserContainerView, "the side page's container, back")
        // Which one, for the log: the same pane is the case its kept size must be dropped in (also checked directly, in
        // "a pane that kept a blocked page's size drops it when the page leaves").
        ctx.log("back in \(back === container ? "the same pane" : "a pane built afresh")")
        app.rightPanel.width = RightPanelState.minWidth + 120
        try await ctx.waitUntil("its pane at the wider width", timeout: 4) { back.currentPageSize.width > 250 }
        try await Task.sleep(for: .milliseconds(800))
        ctx.expect(side.view.superview === back, "still in that pane", "\(String(describing: side.view.superview))")
        ctx.expect(abs(side.view.frame.width - back.currentPageSize.width) < 0.5, "back, the side page fits its pane",
                   "page \(side.view.frame.width), pane \(back.currentPageSize.width)")
        ctx.expect(back.layer?.backgroundColor == nil, "back, the pane isn't filled", "\(String(describing: back.layer?.backgroundColor))")
        app.rightPanel.width = RightPanelState.minWidth
        try await ctx.waitUntil("the side pane at its narrowest again", timeout: 4) { atPersonsWidth() && pane().width < 200 }
      }

      try await ctx.step("a pop-up asking for 500 pt grows it to that, with the margins; closed, the person's width is back") {
        let child = try ctx.fixture("/popup/child.html", ["via": "grow"])
        _ = try await ctx.js(side, "(window.open(\(ctx.jsString(child.absoluteString)), 'grow', 'popup,width=500,height=600'), 1)", userGesture: true)
        try await ctx.waitUntil("the side page's pop-up shows", timeout: 6) {
          d.e2ePresentedPopupTabID().flatMap(d.e2eBrowser(tabID:))?.view.window === w
        }
        let popup = try ctx.unwrap(d.e2ePresentedPopupTabID().flatMap(d.e2eBrowser(tabID:)), "the pop-up")
        // The pane as wide as the pop-up asked, with the margins (unless the window's share for the side view stops it); the
        // page under the pop-up keeps its size meanwhile, as under an alert, and doesn't lay out again under it.
        let pageWidth = side.view.frame.width
        let place = try ctx.unwrap(side.view.superview as? BrowserContainerView, "the side page's pane")
        let want = 500 + 2 * PopupCardMetrics.margin
        try await ctx.waitUntil("the panel grows for the pop-up", timeout: 4) {
          abs(place.currentPageSize.width - want) < 1 || (place.currentPageSize.width < want && abs(app.rightPanel.width - app.rightPanel.maxWidth) < 0.5)
        }
        await ctx.sleep(0.6)
        let shown = popup.view.convert(popup.view.bounds, to: nil)
        ctx.expect(abs(shown.width - min(500, place.currentPageSize.width - 2 * PopupCardMetrics.margin)) <= 1, "the pop-up as wide as it asked",
                   "\(shown.width) in a pane \(place.currentPageSize.width)")
        ctx.expect(abs(side.view.frame.width - pageWidth) < 0.5, "the page under it keeps its size", "\(side.view.frame.width) vs \(pageWidth)")
        ctx.expectEqual(app.rightPanel.savedWidth, RightPanelState.minWidth, "the person's width is kept, not the grown one")
        ctx.capture(w, "grow-popup-side")
        app.cards.dismissAllInWindow(closingPopups: true)
        try await ctx.waitUntil("closed, the person's width is back", timeout: 4) { d.e2ePresentedPopupTabID() == nil && atPersonsWidth() }
      }

      try await ctx.step("the divider dragged while it's grown: the person's new width stands when the card closes") {
        _ = try await ctx.js(side, "(setTimeout(function () { alert('Again') }, 0), 1)")
        try await ctx.waitUntil("the alert shows", timeout: 6) { alertUp() }
        try await ctx.waitUntil("the panel grows for it", timeout: 4) { !atPersonsWidth() }
        app.rightPanel.width = 260  // as the divider's drag sets it
        app.cards.dismissAllInWindow()
        try await ctx.waitUntil("the alert closes", timeout: 4) { !alertUp() }
        await ctx.sleep(0.4)
        ctx.expectEqual(app.rightPanel.width, 260, "the dragged width stays")
        ctx.expectEqual(app.rightPanel.savedWidth, 260, "and is the person's")
      }
    }

    s.test("page cards: a site's question and an alert go and come back with their page", timeout: 120,
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Page cards switch", tree: [("asker", []), ("other", [])],
                                      urls: [try Self.askingPage(ctx), try ctx.fixture("/tab", ["n": "other"])])
      try await ctx.clickRow(d, w, t["asker"])
      let asker = try await ctx.readyBrowser(d, w, t["asker"], fixtureReady: false)
      ctx.onCleanup { app.cards.dismissAllInWindow(closingPopups: true) }
      @MainActor func shown(_ prefix: String) -> Bool { d.e2ePresentedModalIDs().contains { $0.hasPrefix(prefix) } }

      try await ctx.step("a site's question stays with its page, unanswered, and is back with it") {
        _ = try await ctx.js(asker, "(document.getElementById('locate').click(), 1)", userGesture: true)
        try await ctx.waitUntil("the question shows", timeout: 6) { shown("perm.") }
        // In its answer guard, a Return is dropped while the question shows; under the sign-in or setup card (its page's
        // card hidden), it goes on to what shows.
        let layer = try ctx.unwrap(PageCards.shownLayers(in: w).first { $0.tabID != nil && PageCards.hasCard($0.tabID) },
                                   "the question's layer")
        let question = try ctx.unwrap(layer.tabID.flatMap { PageCards.existingPresenter(for: $0)?.current }, "the question")
        let pageCard = try ctx.unwrap(layer.superview, "its page's card")
        let returnKey = try ctx.unwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                                        context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                                                        isARepeat: false, keyCode: 36), "a Return")
        @MainActor func dropped() -> Bool {
          if case .drop = PageCardsLayerView.filter(returnKey, in: w) { return true }
          return false
        }
        PageCards.notePlaced(question.id)
        ctx.expect(dropped(), "in its answer guard, Return is dropped")
        PageCards.notePlaced(question.id)
        pageCard.isHidden = true
        let droppedHidden = dropped()
        pageCard.isHidden = false
        ctx.expect(!droppedHidden, "out of sight, its answer guard leaves Return to what shows")
        try await ctx.clickRow(d, w, t["other"])
        try await ctx.waitUntil("the other page shows", timeout: 5) { ctx.isDisplayed(d, w, t["other"]) }
        await ctx.sleep(0.4)
        ctx.expect(!shown("perm."), "no question over the other page")
        let state = try await ctx.js(asker, "Notification.permission")
        ctx.expectEqual(state.string, "default", "it isn't answered while its page is hidden")
        try await ctx.clickRow(d, w, t["asker"])
        try await ctx.waitUntil("the asking page shows again", timeout: 5) { ctx.isDisplayed(d, w, t["asker"]) }
        try await ctx.waitUntil("its question is back over it", timeout: 3) { shown("perm.") }
        app.cards.dismissAllInWindow()
        try await ctx.waitUntil("answered", timeout: 3) { !shown("perm.") }
      }

      try await ctx.step("an alert goes with its page and comes back with it") {
        _ = try await ctx.js(asker, "(setTimeout(function () { alert('Hello from the page') }, 0), 1)")
        try await ctx.waitUntil("the alert shows", timeout: 6) { shown("js.") }
        try await ctx.clickRow(d, w, t["other"])
        try await ctx.waitUntil("the other page shows", timeout: 5) { ctx.isDisplayed(d, w, t["other"]) }
        await ctx.sleep(0.4)
        ctx.expect(!shown("js."), "no alert over the other page")
        ctx.capture(w, "alert-page-switched-away")
        try await ctx.clickRow(d, w, t["asker"])
        try await ctx.waitUntil("the asking page shows again", timeout: 5) { ctx.isDisplayed(d, w, t["asker"]) }
        try await ctx.waitUntil("its alert is back over it", timeout: 3) { shown("js.") }
        // Out of sight (its card hidden, or its page: under the sign-in or setup card), a Return is for what shows, never
        // the alert's answer. (An alert has no answer guard: `PageCards.answerWaits`.)
        @MainActor func cardShown() -> PromptCard? {
          func find(_ view: NSView) -> PromptCard? {
            if let card = view as? PromptCard, !card.isHiddenOrHasHiddenAncestor, PageCardsLayerView.containing(card) != nil { return card }
            return view.subviews.lazy.compactMap(find).first
          }
          return (w.contentView?.superview).flatMap(find)
        }
        let card = try ctx.unwrap(cardShown(), "the alert's card")
        card.isHidden = true
        await E2EInput.press(.returnKey, in: w)
        await ctx.sleep(0.4)
        card.isHidden = false
        ctx.expect(shown("js."), "Return doesn't answer the alert while it's out of sight")
        await E2EInput.press(.returnKey, in: w)
        try await ctx.waitUntil("Return answers it", timeout: 3) { !shown("js.") }
      }
    }

    s.test("page cards: Return goes to the card on top: the window's own over a page's alert; dew ui isn't refused for a hidden page's question",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine]) { [self] ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let t = try await ctx.workspace(d, "Page cards keys", tree: [("asker", []), ("other", [])],
                                      urls: [try Self.askingPage(ctx), try ctx.fixture("/tab", ["n": "other"])])
      try await ctx.clickRow(d, w, t["asker"])
      let asker = try await ctx.readyBrowser(d, w, t["asker"], fixtureReady: false)
      ctx.onCleanup { app.cards.dismissAllInWindow(closingPopups: true) }
      @MainActor func shown(_ prefix: String) -> Bool { d.e2ePresentedModalIDs().contains { $0.hasPrefix(prefix) } }

      try await ctx.step("a page's alert, then one of the window's own cards over it: Return answers the window's") {
        _ = try await ctx.js(asker, "(setTimeout(function () { alert('Behind') }, 0), 1)")
        try await ctx.waitUntil("the page's alert shows", timeout: 6) { shown("js.") }
        var pressed = false
        app.modals.present(.confirmation(ConfirmationRequest(title: "Over the page", message: "The window's own card.", icon: "questionmark.circle",
                                                             buttons: [.init(title: "OK", style: .main) { [weak app] in
                                                               pressed = true
                                                               app?.modals.remove(id: "confirm.Over the page")
                                                             }])))
        await ctx.sleep(0.6)
        await E2EInput.press(.returnKey, in: w)
        try await ctx.waitUntil("Return answers the window's card", timeout: 3) { pressed }
        ctx.expect(shown("js."), "the page's alert, under it, is still up (not answered by the same Return)")
        await E2EInput.press(.returnKey, in: w)
        try await ctx.waitUntil("the next Return answers the alert", timeout: 3) { !shown("js.") }
      }

      try await ctx.step("a hidden page's question doesn't refuse dew ui") {
        // Notifications: the specs before this one asked this origin for its location three times (Chromium's embargo).
        _ = try await ctx.js(asker, "(document.getElementById('notify').click(), 1)", userGesture: true)
        try await ctx.waitUntil("the question shows", timeout: 6) { shown("perm.") }
        try await ctx.clickRow(d, w, t["other"])
        try await ctx.waitUntil("the other page shows", timeout: 5) { ctx.isDisplayed(d, w, t["other"]) }
        let (dew, _) = try await dewTool(ctx, delegate)
        let r = await dew(["ui", "key", "escape"])
        ctx.expect(r.status != DewPermissionPrompts.personOnlyCode, "dew ui isn't refused for a question no one can see", "\(r.status) \(r.stderr)")
        ctx.expect(PageCards.hasCard(UUID(uuidString: t["asker"])), "the hidden page's question is still waiting with its page")
      }
    }

    // A site's question asked while its page shows nowhere: its needs-you card. In the foreground: the needs-you cards
    // show only while Dew is the active app (`NeedsYou.pickHost` reads `NSApp.isActive`).
    s.test("page cards: a site's question asked while its page shows nowhere has a needs-you card naming the page (Go to it only), after split view closed too; a private page's only in its own window; one asking only to send notifications has none",
           timeout: 120, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Page cards hint", tree: [("asker", []), ("other", [])],
                                      urls: [try ctx.fixture("/tab", ["n": "asker"]), try ctx.fixture("/tab", ["n": "other"])])
      try await ctx.clickRow(d, w, t["asker"])
      _ = try await ctx.readyBrowser(d, w, t["asker"])
      ctx.onCleanup { app.cards.dismissAllInWindow(closingPopups: true) }
      @MainActor func shown(_ prefix: String) -> Bool { d.e2ePresentedModalIDs().contains { $0.hasPrefix(prefix) } }

      // A site's question asked while its page shows nowhere gets a needs-you
      // card naming the page and what it asks, as main's corner card did; Go to it shows the page, whose card answers it.
      try await ctx.step("a site's question asked while its page is hidden: a needs-you card names the page and what it asks; Go to it shows the page with its card, answering nothing; seen, it doesn't come back; one that ends goes") {
        let needsYou = app.services.needsYou
        let askerID = try ctx.unwrap(UUID(uuidString: t["asker"]), "the asking page")
        let askerTab = try ctx.unwrap(app.library.tab(withID: askerID), "its page")
        @MainActor func hint() -> NeedsYou.Entry? {
          needsYou.cards(for: needsYou.host(of: app)).first { $0.kind == .waitingPage && $0.tabID == askerID }
        }
        try await ctx.clickRow(d, w, t["other"])
        try await ctx.waitUntil("the other page shows", timeout: 5) { ctx.isDisplayed(d, w, t["other"]) }
        let request = MockPermissionRequest.make(origin: URL(string: "https://maps.example.com"), kinds: [.geolocation])
        app.effects.present(permission: request, for: askerTab)
        try await ctx.waitUntil("a needs-you card for it", timeout: 5) {
          hint().flatMap { E2EViewFrames.frame("needsYou.card.\($0.id)", in: w) } != nil
        }
        let entry = try ctx.unwrap(hint(), "its card")
        ctx.expect(entry.title.contains(askerTab.drawnRowTitle), "it names the page as its row does", entry.title)
        ctx.expect(entry.need.contains("maps.example.com") && entry.need.contains("your location"), "and what it asks", entry.need)
        ctx.expect(!shown("perm.") || PageCards.existingPresenter(for: askerID)?.current != nil, "nothing over the page shown")
        await ctx.sleep(0.6)
        ctx.capture(w, "hidden-page-asks-hint")
        let goTo = try ctx.unwrap(E2EViewFrames.frame("needsYou.goTo.\(entry.id)", in: w), "its Go to it")
        await E2EInput.click(at: NSPoint(x: goTo.midX, y: goTo.midY), in: w)
        try await ctx.waitUntil("its page shows, its card over it, the hint gone", timeout: 5) {
          ctx.isDisplayed(d, w, t["asker"]) && PageCards.existingPresenter(for: askerID)?.current?.isPermissionPrompt == true && hint() == nil
        }
        ctx.expect(request.decision == nil, "Go to it answered nothing")
        // Seen now: leaving the page again, it waits with it, no hint.
        try await ctx.clickRow(d, w, t["other"])
        try await ctx.waitUntil("the other page shows", timeout: 5) { ctx.isDisplayed(d, w, t["other"]) }
        await ctx.sleep(0.5)
        ctx.expect(hint() == nil, "seen, it doesn't come back as a hint")
        PageCards.existingPresenter(for: askerID)?.take().forEach(ModalPresenter.answerDefault)
        // One that ends while hidden (its page reloaded or closed): its hint goes with it.
        let ending = MockPermissionRequest.make(origin: URL(string: "https://maps.example.com"), kinds: [.geolocation])
        app.effects.present(permission: ending, for: askerTab)
        try await ctx.waitUntil("a needs-you card for the next", timeout: 5) { hint() != nil }
        app.effects.pageQuestionsEnded(of: askerTab)
        try await ctx.waitUntil("gone with its question", timeout: 5) { hint() == nil }
        try await ctx.clickRow(d, w, t["asker"])
        try await ctx.waitUntil("the asking page shows again", timeout: 5) { ctx.isDisplayed(d, w, t["asker"]) }
      }

      // A site asking only to send notifications never calls the person away: no needs-you card, it just waits on its
      // page's card for when they go there. Asking for that and something else is still a hint.
      try await ctx.step("a hidden page asking only to send notifications: no needs-you card; it waits on its page's card, unanswered, shown with the page; mixed with another kind it's a hint as before") {
        let needsYou = app.services.needsYou
        let askerID = try ctx.unwrap(UUID(uuidString: t["asker"]), "the asking page")
        let askerTab = try ctx.unwrap(app.library.tab(withID: askerID), "its page")
        @MainActor func hint() -> NeedsYou.Entry? { needsYou.entries.first { $0.kind == .waitingPage && $0.tabID == askerID } }
        try await ctx.clickRow(d, w, t["other"])
        try await ctx.waitUntil("the other page shows", timeout: 5) { ctx.isDisplayed(d, w, t["other"]) }
        let notify = MockPermissionRequest.make(origin: URL(string: "https://video.example.com"), kinds: [.notifications])
        app.effects.present(permission: notify, for: askerTab)
        ctx.onCleanup { PageCards.existingPresenter(for: askerID)?.take().forEach(ModalPresenter.answerDefault) }
        try await ctx.waitUntil("its question is its page's", timeout: 5) { PageCards.hasCard(askerID) }
        await ctx.sleep(1.0)
        ctx.capture(w, "hidden-page-asks-notifications")
        ctx.expect(hint() == nil, "no needs-you card for it", hint()?.need)
        ctx.expect(E2EViewFrames.ids(prefix: "needsYou.card.waiting.", in: w).isEmpty, "nothing in the window's corner")
        ctx.expect(notify.decision == nil, "unanswered: not turned down")
        try await ctx.clickRow(d, w, t["asker"])
        try await ctx.waitUntil("its page shows with its card over it", timeout: 5) {
          ctx.isDisplayed(d, w, t["asker"]) && PageCards.existingPresenter(for: askerID)?.current?.onlyAsksToNotify == true
        }
        ctx.expect(notify.decision == nil, "still unanswered, for the person to answer there")
        PageCards.existingPresenter(for: askerID)?.take().forEach(ModalPresenter.answerDefault)
        try await ctx.clickRow(d, w, t["other"])
        try await ctx.waitUntil("the other page shows", timeout: 5) { ctx.isDisplayed(d, w, t["other"]) }
        let mixed = MockPermissionRequest.make(origin: URL(string: "https://video.example.com"), kinds: [.notifications, .geolocation])
        app.effects.present(permission: mixed, for: askerTab)
        try await ctx.waitUntil("notifications with your location: a needs-you card as before", timeout: 5) { hint() != nil }
        PageCards.existingPresenter(for: askerID)?.take().forEach(ModalPresenter.answerDefault)
        try await ctx.clickRow(d, w, t["asker"])
        try await ctx.waitUntil("the asking page shows again", timeout: 5) { ctx.isDisplayed(d, w, t["asker"]) }
      }

      // A page that was split view's side page, split view closed (its slide out done) and the page shown nowhere: it asks,
      // and its hint shows; no pane holds its card (the side pane let it go with the page).
      try await ctx.step("the side page asks once split view has closed: its hint shows, and its card is in no pane") {
        let needsYou = app.services.needsYou
        let askerID = try ctx.unwrap(UUID(uuidString: t["asker"]), "the asking page")
        let askerTab = try ctx.unwrap(app.library.tab(withID: askerID), "its page")
        try await ctx.clickRow(d, w, t["other"])
        try await ctx.waitUntil("the other page shows", timeout: 5) { ctx.isDisplayed(d, w, t["other"]) }
        app.actions.setSecondary(askerTab, in: try ctx.unwrap(app.currentWorkspace, "workspace"))
        app.effects.setSplitScreen(open: true)
        try await ctx.waitUntil("the asking page is the side page", timeout: 8) { app.displayedSecondaryTab === askerTab }
        await ctx.sleep(0.8)
        app.effects.setSplitScreen(open: false)
        try await ctx.waitUntil("split view closed, the side page let go", timeout: 8) { app.displayedSecondaryTab == nil }
        await ctx.sleep(1.0)
        let request = MockPermissionRequest.make(origin: URL(string: "https://maps.example.com"), kinds: [.geolocation])
        app.effects.present(permission: request, for: askerTab)
        ctx.onCleanup { PageCards.existingPresenter(for: askerID)?.take().forEach(ModalPresenter.answerDefault) }
        try await ctx.waitUntil("its question is its page's", timeout: 5) { PageCards.hasCard(askerID) }
        await ctx.sleep(0.6)
        let hint = needsYou.cards(for: needsYou.host(of: app)).first { $0.kind == .waitingPage && $0.tabID == askerID }
        ctx.expect(hint != nil, "its hint shows: the page is shown nowhere")
        let holder = PageCards.host(for: askerID)?.superview
        ctx.expect(holder?.window == nil, "no pane in a window holds its card", "\(holder.map { String(describing: type(of: $0)) } ?? "none")")
        PageCards.existingPresenter(for: askerID)?.take().forEach(ModalPresenter.answerDefault)
      }

      // Privacy: a private page's hint shows only in its own window, as its question stayed there on main; never
      // its name, address or asking site in an ordinary window's corner.
      try await ctx.step("a private window's hidden page asks: no hint naming it in the ordinary window; its own window shows it") {
        let needsYou = app.services.needsYou
        let windows = try ctx.unwrap(app.services.windows, "the windows")
        let priv = try ctx.unwrap(windows.openNewWindow(presentsSearch: false, private: true), "a private window")
        let privWindow = try ctx.unwrap(priv.window, "its window")
        ctx.onCleanup { if !priv.isClosed { privWindow.close() } }
        let privateWorkspace = try ctx.unwrap(priv.currentWorkspace, "its private workspace")
        ctx.expect(privateWorkspace.isPrivate, "a private workspace")
        // Its workspace outlives its window: left, a later test's window could take it up (a workspace in no window) and
        // hide that test's page.
        let privateID = privateWorkspace.id.uuidString
        ctx.onLateCleanup { await d.e2eDeleteWorkspace(id: privateID) }
        let hiddenID = await d.e2eCreateTab(url: try ctx.fixture("/tab", ["n": "private-hidden"]), workspaceID: privateWorkspace.id.uuidString,
                                            parentID: nil, select: false)
        let hidden = try ctx.unwrap(UUID(uuidString: hiddenID).flatMap(app.library.tab(withID:)), "the private window's hidden page")
        ctx.expect(hidden.isPrivatePage, "a private page")
        ctx.onCleanup { PageCards.existingPresenter(for: hidden.id)?.take().forEach(ModalPresenter.answerDefault) }
        // The ordinary window in front: the needs-you cards show there.
        w.makeKeyAndOrderFront(nil)
        try await ctx.env.ensureForeground(w)
        try await ctx.waitUntil("the ordinary window is the active one", timeout: 5) { windows.active === app }
        needsYou.refresh()
        let request = MockPermissionRequest.make(origin: URL(string: "https://bank.example.com"), kinds: [.geolocation])
        app.effects.present(permission: request, for: hidden)
        try await ctx.waitUntil("its question waits on its page's card", timeout: 5) { PageCards.hasCard(hidden.id) }
        await ctx.sleep(1.0)
        @MainActor func hint(in window: AppState) -> NeedsYou.Entry? {
          needsYou.cards(for: needsYou.host(of: window)).first { $0.kind == .waitingPage && $0.tabID == hidden.id }
        }
        ctx.expect(hint(in: app) == nil && !needsYou.entries.contains { $0.tabID == hidden.id }, "no hint for it while the ordinary window shows the cards")
        ctx.expect(E2EViewFrames.ids(prefix: "needsYou.card.waiting.", in: w).isEmpty, "nothing naming it in the ordinary window's corner")
        // Its own window in front: its hint shows there.
        privWindow.makeKeyAndOrderFront(nil)
        try await ctx.env.ensureForeground(privWindow)
        needsYou.refresh()
        try await ctx.waitUntil("its hint in its own window", timeout: 5) { hint(in: priv) != nil }
        ctx.expect(request.decision == nil, "unanswered")
        privWindow.close()
        try await ctx.waitUntil("the private window closed", timeout: 5) { priv.isClosed }
        w.makeKeyAndOrderFront(nil)
        try await ctx.env.ensureForeground(w)
      }
    }

    s.test("page cards: a click into the side page's pop-up makes it the focused pane: the pop-up's commands act on it, not the main page; the card and its action bar fit the narrowest side pane",
           timeout: 120, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Page cards focus", tree: [("main", []), ("side", [])],
                                      urls: [try ctx.fixture("/tab", ["n": "main"]), try ctx.fixture("/popup/opener.html")])
      try await ctx.clickRow(d, w, t["main"])
      let main = try await ctx.readyBrowser(d, w, t["main"])
      let sideTab = try ctx.unwrap(app.library.tab(withID: UUID(uuidString: t["side"])!), "the side page")
      app.actions.setSecondary(sideTab, in: try ctx.unwrap(app.currentWorkspace, "workspace"))
      app.effects.setSplitScreen(open: true)
      ctx.onCleanup { app.effects.setSplitScreen(open: false); app.cards.dismissAllInWindow(closingPopups: true) }
      try await ctx.waitUntil("the side page shows", timeout: 8) {
        d.e2eBrowser(tabID: t["side"]).map { $0.view.window === w && !$0.state.isLoading } ?? false
      }
      let side = try ctx.unwrap(d.e2eBrowser(tabID: t["side"]), "side browser")
      try await ctx.waitForJS(side, "window.__ready === true", timeout: 10)
      // The click as the page should get it: a click the page never saw (no mousedown in it, on a page just loaded: one
      // run in 25 on a test Mac, 27 Nov) is tried again, once, and counted as lost (`input.lost_clicks`), as the links
      // spec does; one it saw that opens no pop-up fails below.
      try await ctx.env.ensureForeground(w)
      _ = try await ctx.js(side, "(window.__dewTestDown = null, window.addEventListener('mousedown', function (e) { window.__dewTestDown = (e.target && e.target.id) + ' trusted=' + e.isTrusted }, true), true)")
      let popupShows = { d.e2ePresentedPopupTabID().flatMap(d.e2eBrowser(tabID:))?.view.window === w }
      for attempt in 0..<2 {
        await E2EInput.click(at: try await ctx.windowPoint(for: "#open-manual", handle: side), in: w)
        let seen = await ctx.poll(timeout: 1.5, interval: 0.03) {
          if popupShows() { return true }
          return (try? await ctx.js(side, "window.__dewTestDown").string) != nil
        }
        if seen { break }
        ctx.runner.lostClicks += 1
        ctx.log("click #open-manual NOT seen by the side page (window key \(w.isKeyWindow), app active \(NSApp.isActive))\(attempt == 0 ? ": trying once more" : "")")
        if attempt == 0 { try await ctx.env.ensureForeground(w) }
      }
      try await ctx.waitUntil("the side page's pop-up shows", timeout: 6) { popupShows() }
      let popup = try ctx.unwrap(d.e2ePresentedPopupTabID().flatMap(d.e2eBrowser(tabID:)), "the pop-up")
      try await ctx.waitForJS(popup, "window.__ready === true", timeout: 10)
      let mainFrame = main.view.convert(main.view.bounds, to: nil)
      await E2EInput.click(at: NSPoint(x: mainFrame.midX, y: mainFrame.midY), in: w)
      try await ctx.waitUntil("the main pane is focused", timeout: 3) { app.focusedTab?.id.uuidString == t["main"] }
      let popupFrame = popup.view.convert(popup.view.bounds, to: nil)
      await E2EInput.click(at: NSPoint(x: popupFrame.midX, y: popupFrame.midY), in: w)
      try await ctx.waitUntil("the click into the pop-up focuses the side pane", timeout: 3) { app.focusedTab?.id.uuidString == t["side"] }
      ctx.expect(app.popupModalTabID != nil, "the pop-up's commands are live (the focused pane's pop-up)")
      // The side pane at its narrowest, under the card's smallest size: the card and its action bar fit inside the pane.
      let width = app.rightPanel.width
      ctx.onCleanup { app.rightPanel.width = width }
      app.rightPanel.width = RightPanelState.minWidth
      @MainActor func inside() -> (pane: NSRect, card: NSRect, bar: NSRect)? {
        guard let bar = UIAnchors.frame("popup.actionBar", in: w) else { return nil }
        return (side.view.convert(side.view.bounds, to: nil), popup.view.convert(popup.view.bounds, to: nil), bar)
      }
      try await ctx.waitUntil("the side pane is at its narrowest", timeout: 4) {
        inside().map { $0.pane.width <= RightPanelState.minWidth } ?? false
      }
      // Given time to lay the card out again; the expects below say what's wrong if it never fits.
      try? await ctx.waitUntil("the card fits the pane", timeout: 3) {
        inside().map { $0.pane.insetBy(dx: -0.5, dy: -0.5).contains($0.card) } ?? false
      }
      let narrow = try ctx.unwrap(inside(), "the pane, card and action bar")
      let pane = narrow.pane.insetBy(dx: -0.5, dy: -0.5)
      ctx.expect(pane.contains(narrow.card), "the card lies inside the narrowest pane (card \(narrow.card), pane \(narrow.pane))")
      ctx.expect(pane.contains(narrow.bar), "the action bar lies inside the narrowest pane (bar \(narrow.bar), pane \(narrow.pane))")
      ctx.expect(abs(narrow.bar.maxX - narrow.card.maxX) <= 1, "the action bar is over the card's right edge")
      // The pop-up's Close (its Done key: ⌘W is a Peek's alone), as its key runs it.
      app.commandSystem?.env.run(.closePopup, keyboardShortcut: true)
      try await ctx.waitUntil("Close closes the pop-up", timeout: 4) { d.e2ePresentedPopupTabID() == nil }
      ctx.expect(app.library.tab(withID: UUID(uuidString: t["main"])!) != nil, "the main page is still open")
      ctx.expect(app.library.tab(withID: UUID(uuidString: t["side"])!) != nil, "the side page is still open")
    }

    s.test("page cards: Tab moves between a sign-in card's fields in a mini-window", timeout: 90,
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, _) = try await ctx.shell()
      let (_, tab, mini) = try await ctx.externalMiniWindow(d, "/tab")
      ctx.guardWindow = mini
      let b = try ctx.unwrap(d.e2eBrowser(tabID: tab.id.uuidString), "page browser")
      // From the fixtures' other origin: a sign-in here is remembered for the origin, and the prompt-card specs sign in on
      // the usual one.
      let fixtures = try ctx.unwrap(ctx.fixtures, "fixture server")
      let signIn = try ctx.unwrap(fixtures.altOrigin.map { _ in fixtures.url("/auth/basic?user=dew&pass=os", alt: true) }, "the other origin")
      b.load(signIn)
      try await ctx.waitUntil("the sign-in card shows in the mini-window", timeout: 10) {
        if case .httpAuth? = PageCards.existingPresenter(for: tab.id)?.current { return true } else { return false }
      }
      await ctx.sleep(0.5)
      @MainActor func inPassword() -> Bool { (mini.firstResponder as? NSTextView)?.delegate is NSSecureTextField }
      await E2EInput.type("dew", in: mini)
      await E2EInput.press(.tab, in: mini)
      try await ctx.waitUntil("Tab: the password field", timeout: 2) { inPassword() }
      await E2EInput.type("os", in: mini)
      await E2EInput.press(.returnKey, in: mini)
      try await ctx.waitUntil("signed in with what was typed", timeout: 10) { tab.title == "Authorized" }
    }

    s.test("page cards: in split view a Return typed in the main page doesn't answer the side page's question; typing stays in its page when the other one's card goes; typed sign-in text survives a switch",
           timeout: 300, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let fixtures = try ctx.unwrap(ctx.fixtures, "fixture server")
      ctx.onCleanup { app.effects.setSplitScreen(open: false); app.cards.dismissAllInWindow(closingPopups: true) }
      @MainActor func shown(_ prefix: String) -> Bool { d.e2ePresentedModalIDs().contains { $0.hasPrefix(prefix) } }

      try await ctx.step("split: the side page asks; a Return in the main page is the main page's") {
        let t = try await ctx.workspace(d, "Page cards split keys", tree: [("main", []), ("side", [])],
                                        urls: [try ctx.fixture("/tab", ["n": "main"]), try Self.askingPage(ctx)])
        try await ctx.clickRow(d, w, t["main"])
        let main = try await ctx.readyBrowser(d, w, t["main"])
        let sideTab = try ctx.unwrap(app.library.tab(withID: UUID(uuidString: t["side"])!), "the side page")
        app.actions.setSecondary(sideTab, in: try ctx.unwrap(app.currentWorkspace, "workspace"))
        app.effects.setSplitScreen(open: true)
        try await ctx.waitUntil("the side page shows", timeout: 8) {
          d.e2eBrowser(tabID: t["side"]).map { $0.view.window === w && !$0.state.isLoading } ?? false
        }
        let side = try ctx.unwrap(d.e2eBrowser(tabID: t["side"]), "side browser")
        _ = try await ctx.js(side, "(document.getElementById('notify').click(), 1)", userGesture: true)
        try await ctx.waitUntil("the side page's question shows", timeout: 6) { shown("perm.") }
        _ = try await ctx.js(main, "(window.__enters = 0, document.addEventListener('keydown', function (e) { if (e.key === 'Enter') window.__enters++ }), 1)")
        let frame = main.view.convert(main.view.bounds, to: nil)
        await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.maxY - 80), in: w)
        try await ctx.waitUntil("the main pane is focused", timeout: 3) { app.focusedTab?.id.uuidString == t["main"] }
        await ctx.sleep(0.3)
        await E2EInput.press(.returnKey, in: w)
        try await ctx.waitForJS(main, "window.__enters > 0", timeout: 3)
        await ctx.sleep(0.3)
        ctx.expect(shown("perm."), "the side page's question is still up: the Return wasn't its")
        app.effects.setSplitScreen(open: false)
      }

      // Privacy: a card that comes up in the other pane never takes the keyboard from the page being typed in (taken as
      // it appeared, the next keys would go into the side site's sign-in, and Return would press Log In).
      try await ctx.step("split: the side page's sign-in box comes while the main page is typed in; the typing and Return stay the main page's") {
        let signIn = try ctx.unwrap(fixtures.altOrigin.map { _ in fixtures.url("/auth/basic?user=split&pass=keys", alt: true) }, "the other origin")
        let t = try await ctx.workspace(d, "Page cards split typing", tree: [("main", []), ("side", [])],
                                        urls: [try ctx.fixture("/tab", ["n": "main"]), try ctx.fixture("/tab", ["n": "side"])])
        try await ctx.clickRow(d, w, t["main"])
        let main = try await ctx.readyBrowser(d, w, t["main"])
        let sideID = try ctx.unwrap(UUID(uuidString: t["side"]), "side id")
        let sideTab = try ctx.unwrap(app.library.tab(withID: sideID), "the side page")
        app.actions.setSecondary(sideTab, in: try ctx.unwrap(app.currentWorkspace, "workspace"))
        app.effects.setSplitScreen(open: true)
        try await ctx.waitUntil("the side page shows", timeout: 8) {
          d.e2eBrowser(tabID: t["side"]).map { $0.view.window === w && !$0.state.isLoading } ?? false
        }
        let side = try ctx.unwrap(d.e2eBrowser(tabID: t["side"]), "side browser")
        _ = try await ctx.js(main, """
          (document.body.insertAdjacentHTML('beforeend', '<input id="typed" style="font-size:20px">'), window.__enters = 0,
           document.addEventListener('keydown', function (e) { if (e.key === 'Enter') window.__enters++ }), 1)
          """)
        await E2EInput.click(at: try await ctx.windowPoint(for: "#typed", handle: main), in: w)
        try await ctx.waitUntil("the main pane is focused", timeout: 3) { app.focusedTab?.id.uuidString == t["main"] }
        try await ctx.waitForJS(main, "document.activeElement && document.activeElement.id === 'typed'", timeout: 3)
        await E2EInput.type("ab", in: w)
        try await ctx.waitForJS(main, "document.getElementById('typed').value === 'ab'", timeout: 3)
        side.load(signIn)
        try await ctx.waitUntil("the side page's sign-in box shows", timeout: 10) {
          if case .httpAuth? = PageCards.existingPresenter(for: sideID)?.current { return true } else { return false }
        }
        // Past the card's own focus request (made a turn after it appears) and the layer's.
        await ctx.sleep(0.6)
        await E2EInput.type("cd", in: w)
        await E2EInput.press(.returnKey, in: w)
        await ctx.sleep(0.4)
        let typed = try await ctx.js(main, "document.getElementById('typed').value").string
        ctx.expectEqual(typed, "abcd", "the typing after the box came is still the main page's")
        let enters = try await ctx.js(main, "window.__enters").double ?? 0
        ctx.expect(enters > 0, "the Return reached the main page")
        ctx.expect(app.focusedTab?.id.uuidString == t["main"], "the main pane is still the focused one")
        if case .httpAuth? = PageCards.existingPresenter(for: sideID)?.current {} else {
          ctx.expect(false, "the side page's sign-in box is still up, unanswered (the Return didn't press Log In)")
        }
        // A click on the side card itself (its title, not its field) focuses its pane and gives its field the keyboard.
        @MainActor func username() -> NSTextField? {
          guard let host = PageCards.host(for: sideID) else { return nil }
          var found: [NSTextField] = []
          func collect(_ v: NSView) {
            if let f = v as? NSTextField, f.isEditable, !(f is NSSecureTextField) { found.append(f) }
            v.subviews.forEach(collect)
          }
          collect(host)
          return found.first
        }
        let card = try ctx.unwrap(UIAnchors.frame("contentModal.card", in: w), "the side page's sign-in card")
        await E2EInput.click(at: NSPoint(x: card.midX, y: card.maxY - 24), in: w)
        try await ctx.waitUntil("the side pane is focused", timeout: 3) { app.focusedTab?.id == sideID }
        try await ctx.waitUntil("its username field has the keyboard", timeout: 3) {
          guard let field = username(), let editor = w.firstResponder as? NSTextView else { return false }
          return editor.delegate as? NSTextField === field
        }
        await E2EInput.type("zz", in: w)
        try await ctx.waitUntil("the typing lands in the side page's sign-in box", timeout: 3) { username()?.stringValue == "zz" }
        let mainValue = try await ctx.js(main, "document.getElementById('typed').value").string
        ctx.expectEqual(mainValue, "abcd", "nothing more reached the main page")
        app.effects.setSplitScreen(open: false)
      }

      // Privacy: a page's card going never moves the keyboard from the page the person went on in (given back to the page
      // it was over, the rest of a password would go to that site, or run single-key shortcuts on it).
      try await ctx.step("split: a page's card goes while the other page is typed in; the rest of the typing stays there") {
        _ = try await ctx.probeExtension()
        let t = try await ctx.workspace(d, "Page cards typing on", tree: [("main", []), ("side", []), ("next", [])],
                                        urls: try ["main", "side", "next"].map { try ctx.fixture("/tab", ["n": $0]) })
        let ids = try ["main", "side", "next"].reduce(into: [String: UUID]()) { $0[$1] = try ctx.unwrap(UUID(uuidString: t[$1]), $1) }
        /// A page with a field, keeping the keys it gets.
        @MainActor func prepared(_ name: String) async throws -> any BrowserHandle {
          try await ctx.waitUntil("\(name) shows", timeout: 10) {
            d.e2eBrowser(tabID: t[name]).map { $0.view.window === w && !$0.state.isLoading } ?? false
          }
          let page = try ctx.unwrap(d.e2eBrowser(tabID: t[name]), name)
          try await ctx.waitForJS(page, "document.readyState === 'complete'", timeout: 10)
          _ = try await ctx.js(page, """
            (document.getElementById('typed') || (document.body.insertAdjacentHTML('beforeend', '<input id="typed" style="font-size:20px">'),
             window.__keys = '', addEventListener('keydown', (e) => { window.__keys += e.key }, true)), true)
            """)
          return page
        }
        @MainActor func click(_ name: String, _ page: any BrowserHandle) async throws {
          await E2EInput.click(at: try await ctx.windowPoint(for: "#typed", handle: page), in: w)
          try await ctx.waitUntil("\(name) has the keyboard", timeout: 3) { (w.firstResponder as? NSView)?.isDescendant(of: page.view) ?? false }
          try await ctx.waitForJS(page, "document.hasFocus() && document.activeElement.id === 'typed'", timeout: 3)
        }
        try await ctx.clickRow(d, w, t["main"])
        let main = try await prepared("main")
        for name in ["next", "side"] {
          // As a person sends a page to the side: it's a side page then, and a click in it makes the side pane the focused one.
          app.actions.toggleTabInSideView(try ctx.unwrap(app.library.tab(withID: ids[name]!), name))
          _ = try await prepared(name)
        }
        let side = try await prepared("side")

        /// A page's card has the keyboard, in a field of its.
        @MainActor func cardHasKeyboard() -> Bool { (w.firstResponder as? NSView).map { PageCardsLayerView.containing($0) != nil } ?? false }
        @MainActor func hasKeyboard(_ page: any BrowserHandle, _ name: String) -> Bool {
          app.focusedTab?.id == ids[name] && ((w.firstResponder as? NSView)?.isDescendant(of: page.view) ?? false)
        }
        /// A passkey card asking for a PIN over `name`'s page: a stand-in, whose field takes the keyboard in the focused pane.
        @MainActor func pinCard(over name: String) async throws -> StandInPasskey {
          let card = StandInPasskey()
          card.state = StandInPasskey.designStates.first { $0.0 == "12-pin-entry" }!.1
          PageCards.presenter(for: ids[name]!).present(.passkey(card), for: ids[name]!)
          if app.focusedTab?.id == ids[name] {
            try await ctx.waitUntil("the card over \(name) has the keyboard", timeout: 5) { cardHasKeyboard() }
          }
          return card
        }
        /// A card comes up over `over`, its field in use; the person goes to `into` (`go`: a click in its field) and types
        /// `first`; the card goes; they type on. `into` has every letter and `over` got no key. None is a shortcut, so the
        /// keys a page got are the check, not what they did.
        @MainActor func typingOn(_ label: String, over: String, into: String, first: String = "ghin", go: (@MainActor () async throws -> Void)? = nil,
                                 open: @MainActor () async throws -> Void, meanwhile: (@MainActor () async throws -> String)? = nil,
                                 close: @MainActor () async throws -> Void) async throws {
          let pages = ["main": main, "side": side], card = try ctx.unwrap(pages[over], over), target = try ctx.unwrap(pages[into], into)
          for page in [main, side] { _ = try await ctx.js(page, "(document.activeElement.blur(), document.getElementById('typed').value = '', true)") }
          try await click(over, card)
          try await open()
          try await ctx.waitUntil("\(label): the card", timeout: 15) { PageCards.hasCard(ids[over]) }
          _ = try await ctx.js(card, "(window.__keys = '', true)")
          if let go { try await go() } else { try await click(into, target) }
          if !first.isEmpty { await E2EInput.type(first, in: w) }
          let last = try await meanwhile?() ?? into
          try await close()
          try await ctx.waitUntil("\(label): no card is left", timeout: 10) { !app.cards.anyShownInWindow }
          await ctx.sleep(0.15)
          await E2EInput.type("qrtuvy", in: w)
          let page = try ctx.unwrap(d.e2eBrowser(tabID: t[last]), last)
          let whole = last == into ? first + "qrtuvy" : "qrtuvy"
          _ = await ctx.poll(timeout: 2) { (try? await ctx.js(page, "document.getElementById('typed').value"))?.string == whole }
          let typed = try await ctx.js(page, "document.getElementById('typed').value").string
          ctx.expectEqual(typed, whole, "\(label): every letter is in the page typed in")
          ctx.expectEqual(try await ctx.js(card, "window.__keys").string, "", "\(label): the card's page got no key")
          ctx.expect(app.focusedTab?.id == ids[last], "\(label): the pane typed in is the focused one")
        }
        let windowURL = try ctx.fixture("/popup/child.html", ["via": "chrome-windows-create"]).absoluteString
        @MainActor func ask(_ what: String) async throws {
          _ = try await ctx.js(main, "(window.postMessage({type: 'dewprobe-request', what: '\(what)', url: '\(windowURL)'}, '*'), true)")
        }
        try await typingOn("an extension's window closes itself", over: "main", into: "side",
                           open: { try await ask("open-window") }, close: { try await ask("close-window") })
        try await typingOn("the side page's pop-up closes itself", over: "side", into: "main", open: {
          _ = try await ctx.js(side, "(window.popup = open('/popup/child.html', 'p', 'popup,width=380,height=420'), true)", userGesture: true)
        }, close: { _ = try await ctx.js(side, "(window.popup.close(), true)") })

        var card = StandInPasskey(), other = StandInPasskey()
        // The click alone says where the person went: the card goes before they type.
        try await typingOn("the card goes right after the click", over: "main", into: "side", first: "", go: {
          await E2EInput.click(at: try await ctx.windowPoint(for: "#typed", handle: side), in: w)
        }, open: { card = try await pinCard(over: "main") }, close: { card.close(succeeded: false) })
        // Its row shows the side page's pane as the focused one, the card's field still with the keyboard.
        try await typingOn("the card goes after a click on the other page's row", over: "main", into: "side", first: "", go: {
          _ = try await ctx.js(side, "(document.getElementById('typed').focus(), true)")
          try await ctx.clickRow(d, w, t["side"])
          try await ctx.waitUntil("the row's page is the focused pane", timeout: 3) { app.focusedTab?.id == ids["side"] }
        }, open: { card = try await pinCard(over: "main") }, close: { card.close(succeeded: false) })

        // From a field of Dew's in the same pane (the page's find bar) into that pane's page.
        let sideState = try ctx.unwrap(app.library.tab(withID: ids["side"]!), "side").liveState
        try await typingOn("from the find bar into its page", over: "main", into: "side", open: {
          try await click("side", side)
          // Opened with its query, not the Find pasteboard's: one search, and its own answer. A search landing after the
          // click takes the caret from the page's field, card or not.
          sideState.findQuery = "zz"
          await E2EInput.press("f", modifiers: .command, in: w)
          try await ctx.waitUntil("the side page's find bar has the keyboard", timeout: 3) {
            w.firstResponder.flatMap { FindFieldRegistry.tabID(editingIn: $0) } == ids["side"]
          }
          try await ctx.waitUntil("the find bar has searched", timeout: 3) { sideState.findResult?.isFinal == true }
          card = try await pinCard(over: "main")
        }, close: { card.close(succeeded: false) })
        ctx.expectEqual(sideState.findQuery, "zz", "from the find bar into its page: no letter went to the find bar")
        FindBar.setShown(false, for: sideState)

        // More than one card: what had the keyboard before the first isn't where the person is by the last.
        try await typingOn("the page typed in gets a card too, answered after the first one's gone", over: "main", into: "side",
                           open: { card = try await pinCard(over: "main") }, close: {
          other = try await pinCard(over: "side")
          card.close(succeeded: false)
          try await ctx.waitUntil("the first card is gone", timeout: 5) { !PageCards.hasCard(ids["main"]) }
          await E2EInput.type("1", in: w)
          other.close(succeeded: false)
        })
        try await typingOn("a card over the whole window goes last", over: "main", into: "side",
                           open: { card = try await pinCard(over: "main") }, close: {
          app.modals.present(.confirmation(ConfirmationRequest(title: "Over the window", message: "The window's own card.", icon: "questionmark.circle",
                                                               buttons: [.init(title: "OK", style: .main) { [weak app] in
                                                                 app?.modals.remove(id: "confirm.Over the window")
                                                               }])))
          await ctx.sleep(0.6)  // as the specs above: the card takes its keys once it's up
          card.close(succeeded: false)
          await E2EInput.press(.returnKey, in: w)
        })

        // The engine giving the other page the keyboard by itself isn't the person going there, though they had been there:
        // on the main page's card since, they are back.
        try await click("main", main)
        card = try await pinCard(over: "main")
        try await click("side", side)
        await E2EInput.type("ghin", in: w)
        let back = try await ctx.visibleControl("contentModal.card", in: w, "the main page's card")
        await E2EInput.click(at: NSPoint(x: back.midX, y: back.midY), in: w)
        try await ctx.waitUntil("the main page's card has the keyboard", timeout: 3) { app.focusedTab?.id == ids["main"] && cardHasKeyboard() }
        await E2EInput.type("1", in: w)
        side.focusContent()
        try await ctx.waitUntil("the side page has the keyboard, no press having put it there", timeout: 3) { app.focusedTab?.id == ids["side"] }
        card.close(succeeded: false)
        try await ctx.waitUntil("the main page, where the person was, has the keyboard back", timeout: 3) { hasKeyboard(main, "main") }

        // Answering a card over the other page isn't going on there: the page they were in has the keyboard back.
        try await click("main", main)
        other = try await pinCard(over: "side")
        let field = try await ctx.visibleControl("contentModal.card", in: w, "the side page's card")
        await E2EInput.click(at: NSPoint(x: field.midX, y: field.midY), in: w)
        try await ctx.waitUntil("the side page's card has the keyboard", timeout: 3) { app.focusedTab?.id == ids["side"] && cardHasKeyboard() }
        await E2EInput.type("1", in: w)
        other.close(succeeded: false)
        try await ctx.waitUntil("the main page, where the person was, has the keyboard back from the side page's card", timeout: 3) { hasKeyboard(main, "main") }

        // The pane they went to shows another page by the time the card goes.
        try await typingOn("the pane typed in shows another page", over: "main", into: "side", open: { card = try await pinCard(over: "main") }, meanwhile: {
          try await ctx.clickRow(d, w, t["next"])
          let next = try await prepared("next")
          _ = try await ctx.js(next, "(document.getElementById('typed').focus(), true)")
          try await ctx.waitUntil("the next page has the keyboard", timeout: 3) { (w.firstResponder as? NSView)?.isDescendant(of: next.view) ?? false }
          return "next"
        }, close: { card.close(succeeded: false) })
        app.effects.setSplitScreen(open: false)
      }

      try await ctx.step("a page's card goes while an extension's popup docked on the side is typed in; the rest of the typing stays there") {
        let extensions = try ctx.unwrap(app.extensions, "extensions")
        guard (try? ctx.requireExtensionActionPatch()) != nil else {
          ctx.log("no extension actions in this engine: the side popup isn't tried")
          return
        }
        let probe = try await ctx.probeExtension()
        try await ctx.waitUntil("the probe in the extensions model", timeout: 10) { extensions.model.info(probe.id) != nil }
        let t = try await ctx.workspace(d, "Page cards side popup", tree: [("page", [])], urls: [try ctx.fixture("/tab", ["n": "page"])])
        try await ctx.clickRow(d, w, t["page"])
        let page = try await ctx.readyBrowser(d, w, t["page"])
        let pageID = try ctx.unwrap(UUID(uuidString: t["page"]), "page id")
        ctx.onCleanup { extensions.closePopup() }
        extensions.togglePopup(probe.id, placement: .side)
        try await ctx.waitUntil("the popup docked on the side", timeout: 10) { extensions.sidePopupExtensionID == probe.id && extensions.popup?.handle != nil }
        let popup = try ctx.unwrap(extensions.popup?.handle, "popup")
        try await ctx.waitForJS(popup, "!!document.querySelector('#q')", timeout: 10)
        await ctx.sleep(0.8)  // the side panel's slide
        _ = try await ctx.js(page, "(window.__keys = '', addEventListener('keydown', (e) => { window.__keys += e.key }, true), true)")
        let frame = page.view.convert(page.view.bounds, to: nil)
        await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.minY + 60), in: w)
        try await ctx.waitUntil("the page has the keyboard", timeout: 3) { (w.firstResponder as? NSView)?.isDescendant(of: page.view) ?? false }
        let passkey = StandInPasskey()
        passkey.state = StandInPasskey.designStates.first { $0.0 == "12-pin-entry" }!.1
        PageCards.presenter(for: pageID).present(.passkey(passkey), for: pageID)
        try await ctx.waitUntil("the card's field has the keyboard", timeout: 5) {
          (w.firstResponder as? NSView).map { PageCardsLayerView.containing($0) != nil } ?? false
        }
        await E2EInput.click(at: try await ctx.windowPoint(for: "#q", handle: popup), in: w)
        try await ctx.waitUntil("the popup has the keyboard", timeout: 3) { w.firstResponder.map { extensions.popupBrowser(containing: $0) != nil } ?? false }
        await E2EInput.type("ghin", in: w)
        passkey.close(succeeded: false)
        try await ctx.waitUntil("the card is gone", timeout: 3) { !PageCards.hasCard(pageID) }
        await ctx.sleep(0.15)
        await E2EInput.type("qrtuvy", in: w)
        _ = await ctx.poll(timeout: 2) { (try? await ctx.js(popup, "document.querySelector('#q').value"))?.string == "ghinqrtuvy" }
        ctx.expectEqual(try await ctx.js(popup, "document.querySelector('#q').value").string, "ghinqrtuvy", "every letter is in the popup's field")
        ctx.expectEqual(try await ctx.js(page, "window.__keys").string, "", "the page got no key")
        extensions.togglePopup(probe.id, placement: .side)
        try await ctx.waitUntil("the side popup closed", timeout: 5) { extensions.sidePopupExtensionID == nil }
      }

      try await ctx.step("a sign-in card's typed username is still there after switching away and back") {
        let signIn = try ctx.unwrap(fixtures.altOrigin.map { _ in fixtures.url("/auth/basic?user=kept&pass=typed", alt: true) }, "the other origin")
        let t = try await ctx.workspace(d, "Page cards typed", tree: [("auth", []), ("other", [])],
                                        urls: [signIn, try ctx.fixture("/tab", ["n": "other"])])
        let authID = try ctx.unwrap(UUID(uuidString: t["auth"]), "auth id")
        try await ctx.clickRow(d, w, t["auth"])
        try await ctx.waitUntil("the sign-in card shows", timeout: 10) {
          if case .httpAuth? = PageCards.existingPresenter(for: authID)?.current { return true } else { return false }
        }
        @MainActor func usernameField() -> NSTextField? {
          guard let host = PageCards.host(for: authID) else { return nil }
          var found: [NSTextField] = []
          func collect(_ v: NSView) {
            if let f = v as? NSTextField, f.isEditable, !(f is NSSecureTextField) { found.append(f) }
            v.subviews.forEach(collect)
          }
          collect(host)
          return found.first
        }
        try await ctx.waitUntil("its username field has the keyboard", timeout: 3) {
          guard let field = usernameField(), let editor = w.firstResponder as? NSTextView else { return false }
          return editor.delegate as? NSTextField === field
        }
        await E2EInput.type("kept", in: w)
        try await ctx.waitUntil("typed", timeout: 2) { usernameField()?.stringValue == "kept" }
        try await ctx.clickRow(d, w, t["other"])
        try await ctx.waitUntil("the other page shows", timeout: 5) { ctx.isDisplayed(d, w, t["other"]) }
        try await ctx.clickRow(d, w, t["auth"])
        try await ctx.waitUntil("the sign-in page shows again with its card", timeout: 5) { ctx.isDisplayed(d, w, t["auth"]) && usernameField()?.window === w }
        ctx.expectEqual(usernameField()?.stringValue, "kept", "the typed username is still there")
      }
    }

    s.test("page cards: a mini-window closed with its close light keeps its page's alert with the page", timeout: 120,
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let (app, tab, mini) = try await ctx.externalMiniWindow(d, "/dialogs/index.html")
      let id = tab.id.uuidString
      let b = try ctx.unwrap(d.e2eBrowser(tabID: id), "page browser")
      try await ctx.waitForJS(b, "window.__ready === true", timeout: 15)
      ctx.guardWindow = mini
      @MainActor func alertUp() -> Bool { d.e2ePresentedModalIDs().contains { $0.hasPrefix("js.") } }
      _ = try await ctx.js(b, "(setTimeout(function () { document.getElementById('alert').click(); }, 0), true)")
      try await ctx.waitUntil("the alert shows in the mini-window", timeout: 5) { alertUp() }
      ctx.guardWindow = w
      app.effects.closeMiniWindow(tab)
      try await ctx.waitUntil("the mini-window closes", timeout: 3) { d.e2eMiniWindow(tabID: id) == nil }
      await ctx.sleep(0.4)
      ctx.expect(app.cards.shownInWindow.allSatisfy { if case .jsDialog = $0 { return false } else { return true } },
                 "no alert over the main window's page")
      ctx.capture(w, "main-window-after-close-light-with-alert")
      app.actions.goToTab(tab)
      try await ctx.waitUntil("the page shows in the main window", timeout: 5) { b.view.window === w }
      // Drawn there, not only in its list: the main card shows the page's cards on the root's next layout.
      try await ctx.waitUntil("its alert shows over it there", timeout: 3) {
        app.cards.shownInWindow.contains { if case .jsDialog = $0 { return true } else { return false } }
          && PageCards.host(for: tab.id)?.window === w
      }
      await E2EInput.press(.returnKey, in: w)
      try await ctx.waitForJS(b, "window.__result.alertDone === true", timeout: 5)
    }
  }
}
