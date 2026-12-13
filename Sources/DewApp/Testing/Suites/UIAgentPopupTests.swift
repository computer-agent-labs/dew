#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Pop-ups and Peeks as pages of their own for agents, with the real `dew` binary as an agent runs it: a sign-in pop-up a
/// click opens is said and listed under its page as `popup-<id>`, read, typed and clicked in, with the agent's marker on
/// its card's top edge and Stop there; other page commands refuse it; closing itself, its ref says so; kept as a page,
/// its ref and marker follow. A Peek the same, its own page navigated and closed. And the sites: a pop-up needs its own
/// site and its opener's. Captures for review (`agent-popup-*.png`, light, 2x).
extension UISuites {
  func addAgentPopupTests(_ s: E2ESuite) {
    s.test("agent popups: a sign-in pop-up a click opens is named and listed under its page, read, typed and clicked in, its marker "
           + "on its card's top edge with Stop; other page commands refuse it; closed, its ref says so; kept as a page, its ref follows",
           timeout: 150, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { [self] ctx in
      let page = try await cursorPage(ctx, "E2E popups", fixture: "/agent/popup-opener.html")
      let (w, id, dew, env, app) = (page.window, page.id, page.dew, page.env, page.app)
      let presence = AgentPresence.shared
      let scheme = app.colorScheme
      app.colorScheme = .light
      ctx.onCleanup { app.colorScheme = scheme }
      ctx.onCleanup { @MainActor in
        for popup in app.runtime.agentPopups(of: page.tab) { app.runtime.closePopup(popup.handle); _ = app.effects.withdrawPopup(popup.handle) }
      }

      // The click opens it, and says so.
      let clicked = await dew(["click", "#signin", "--tab", id], env)
      try ctx.require(clicked.status == 0, "the agent clicks Continue", clicked.stderr)
      let opened = ((clicked.json as? [String: Any])?["openedPopups"] as? [String]) ?? []
      let ref = try ctx.unwrap(opened.first, "the click says it opened a pop-up")
      let popup = try ctx.unwrap(app.runtime.agentPopups(of: page.tab).first, "the pop-up")
      ctx.expectEqual(ref, "popup-\(popup.id.rawValue)", "its ref is its browser's id")
      try await ctx.waitUntil("its page loaded", timeout: 10) { popup.handle.state.url?.path == "/agent/popup-signin.html" && !popup.handle.state.isLoading }

      // Listed under its page (the session's page may be in a workspace of its own: every workspace's list then).
      @MainActor func listed(_ args: [String]) async -> (row: [String: Any]?, json: String) {
        let result = await dew(args, env)
        let rows = (result.json as? [[String: Any]]) ?? []
        let row = rows.first { ($0["popups"] as? [[String: Any]])?.contains { $0["id"] as? String == ref } == true }
        return (row, String(result.stdout.prefix(1500)))
      }
      var found = await listed(["tabs"])
      if found.row == nil { found = await listed(["tabs", "--all"]) }
      ctx.expectEqual(found.row?["id"] as? String, page.tab.id.uuidString, "dew tabs lists it under its page")
      let entry = (found.row?["popups"] as? [[String: Any]])?.first { $0["id"] as? String == ref }
      ctx.expect(entry?["kind"] as? String == "popup", "as a pop-up", found.json)

      // Read, typed and clicked in: its own page, not the one under it.
      let read = await dew(["snapshot", "--tab", ref], env)
      try ctx.require(read.status == 0, "snapshot of the pop-up", read.stderr)
      ctx.expect(((read.json as? [String: Any])?["url"] as? String)?.contains("/agent/popup-signin.html") == true, "the pop-up's page", read.stdout)
      let typed = await dew(["type", "name@example.test", "--into", "#email", "--tab", ref], env)
      ctx.expect(typed.status == 0, "typed in the pop-up", typed.stderr)
      let next = await dew(["click", "#next", "--tab", ref], env)
      ctx.expect(next.status == 0, "clicked in the pop-up", next.stderr)
      ctx.expectEqual(await dew(["js", "document.querySelector('#step').textContent", "--tab", ref], env).json as? String, "Next pressed",
                      "the click reached the pop-up's page")
      ctx.expectEqual(await dew(["js", "document.querySelector('#signed').textContent", "--tab", id], env).json as? String, "Not signed in",
                      "the page under it is as it was")
      let opener = await dew(["snapshot", "--tab", id], env)
      ctx.expectEqual((opener.json as? [String: Any])?["popups"] as? [String], [ref], "the page's snapshot says it's open")

      // Its marker: on the pop-up's card's top edge, from its left, the agent's own (no marker on the page under it).
      let card = popup.handle.view.convert(popup.handle.view.bounds, to: nil)
      try await ctx.waitUntil("the marker shows on the pop-up", timeout: 3) { E2EViewFrames.frame("agent.marker.\(ref)", in: w) != nil }
      let marker = try ctx.unwrap(E2EViewFrames.frame("agent.marker.\(ref)", in: w), "the marker")
      ctx.expect(abs(marker.midY - card.maxY) <= 2, "centered on the card's top edge", "marker \(marker) card \(card)")
      ctx.expect(marker.minX >= card.minX + 10 && marker.maxX <= card.maxX, "from the card's left end", "marker \(marker) card \(card)")
      ctx.expect(presence.popupMarks[popup.id] != nil, "keyed by the pop-up's browser")
      // Past its fade-in, and the page drawn; then dark.
      await ctx.sleep(0.8)
      ctx.capture(w, "agent-popup-marker-light")
      app.colorScheme = .dark
      _ = await dew(["snapshot", "--tab", ref], env)
      await ctx.sleep(0.8)
      ctx.capture(w, "agent-popup-marker-dark")
      app.colorScheme = .light

      // Other page commands are for pages of the sidebar.
      let info = await dew(["tab", ref], env)
      ctx.expectEqual(info.status, 2, "dew tab refuses a pop-up")
      ctx.expect(info.stderr.contains("not a page of the sidebar"), "and says why", info.stderr)

      // Done in the pop-up closes it (window.close()): its ref says so, and names its page.
      _ = await dew(["click", "#done", "--tab", ref], env)
      try await ctx.waitUntil("the pop-up closed", timeout: 5) { app.runtime.agentPopup(popup.id) == nil }
      let gone = await dew(["text", "--tab", ref], env)
      ctx.expect(gone.status != 0 && gone.stderr.contains("is closed") && gone.stderr.contains(String(page.tab.id.uuidString.prefix(8)).lowercased()),
                 "a closed pop-up's ref says so and names its page", gone.stderr)
      ctx.expectEqual(await dew(["js", "document.querySelector('#signed').textContent", "--tab", id], env).json as? String,
                      "Signed in as name@example.test", "its page heard from it")

      // Again, then kept as a page (Pop out): its ref finds the page, and its marker goes with it.
      let again = await dew(["click", "#signin", "--tab", id], env)
      let second = try ctx.unwrap(((again.json as? [String: Any])?["openedPopups"] as? [String])?.first, "a second pop-up")
      let handle = try ctx.unwrap(app.runtime.agentPopups(of: page.tab).first?.handle, "its handle")
      _ = await dew(["snapshot", "--tab", second], env)
      _ = app.effects.withdrawPopup(handle)
      let kept = try ctx.unwrap(app.runtime.adoptPopup(handle, inSide: false, asChildOf: page.tab), "kept as a page")
      ctx.onCleanup { @MainActor in app.closeTab(kept.id, source: .app, stackUndo: false, userInitiated: false, canUndo: false) }
      ctx.expect(presence.marks[kept.id] != nil && presence.popupMarks[handle.id] == nil, "its marker moved to the page it became")
      ctx.expectEqual(presence.marks[kept.id]?.running, 0, "lingering there, nothing left counting on it")
      let followed = await dew(["text", "--tab", second], env)
      ctx.expect(followed.status == 0, "its ref reads the page it became", followed.stderr)

      // Stop on the marker holds the agent off, as on a page's.
      let third = await dew(["click", "#signin", "--tab", id], env)
      let ref3 = try ctx.unwrap(((third.json as? [String: Any])?["openedPopups"] as? [String])?.first, "a third pop-up")
      _ = await dew(["snapshot", "--tab", ref3], env)
      try await ctx.waitUntil("its marker shows", timeout: 3) { E2EViewFrames.frame("agent.marker.stop.\(ref3)", in: w) != nil }
      let stop = try ctx.unwrap(E2EViewFrames.frame("agent.marker.stop.\(ref3)", in: w), "its Stop")
      await E2EInput.click(at: CGPoint(x: stop.midX, y: stop.midY), in: w)
      try await ctx.waitUntil("the marker goes", timeout: 3) { E2EViewFrames.frame("agent.marker.\(ref3)", in: w) == nil }
      ctx.onCleanup { presence.resume(page.key) }
      let refused = await dew(["snapshot", "--tab", ref3], env)
      ctx.expect(refused.status == DewCommands.AgentExit.stopped, "stopped: its next command is refused", refused.stderr)
    }

    s.test("agent popups: a Peek is named and read, its marker on its card's top edge; navigate goes in the Peek, not its page; close closes it",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { [self] ctx in
      let page = try await cursorPage(ctx, "E2E peek", fixture: "/agent/popup-opener.html")
      let (w, id, dew, env, app) = (page.window, page.id, page.dew, page.env, page.app)
      let scheme = app.colorScheme, pinnedOn = app.preferences.peekPinnedPageLinks
      app.colorScheme = .light
      app.preferences.peekPinnedPageLinks = true
      page.tab.pinned = true
      page.tab.pinnedURL = page.tab.url
      ctx.onCleanup { @MainActor in
        app.colorScheme = scheme
        app.preferences.peekPinnedPageLinks = pinnedOn
        page.tab.pinned = false
        for popup in app.runtime.agentPopups(of: page.tab) { _ = app.effects.withdrawPopup(popup.handle); app.runtime.closePeek(popup.handle) }
      }
      let pageURL = page.tab.url

      // A plain click to another site on a pinned page: Peek, said as one.
      let clicked = await dew(["click", "#other-site", "--tab", id], env)
      try ctx.require(clicked.status == 0, "the agent clicks the link", clicked.stderr)
      let ref = try ctx.unwrap(((clicked.json as? [String: Any])?["openedPopups"] as? [String])?.first, "the click says it opened a Peek")
      let peek = try ctx.unwrap(app.runtime.agentPopups(of: page.tab).first, "the Peek")
      ctx.expect(peek.isPeek, "it's a Peek")
      // Its marker goes by its browser's id when it was made: a Peek made before Chromium's browser gets that id after
      // its card shows (its ref from before still finds it, `TabRuntime.agentPopup`), so either.
      @MainActor func peekMarker(_ part: String = "") -> NSRect? {
        for id in [ref, "popup-\(peek.handle.id.rawValue)"] { if let f = E2EViewFrames.frame("agent.marker.\(part)\(id)", in: w) { return f } }
        return nil
      }
      try await ctx.waitUntil("its page loaded", timeout: 10) { peek.handle.state.url?.path == "/agent/popup-peek.html" && !peek.handle.state.isLoading }

      let text = await dew(["text", "--tab", ref], env)
      ctx.expect(text.status == 0 && ((text.json as? [String: Any])?["text"] as? String)?.contains("Orders ship in two days") == true,
                 "its own page is read", text.stderr)
      try await ctx.waitUntil("the marker shows on the Peek", timeout: 3) { peekMarker() != nil }
      let card = peek.handle.view.convert(peek.handle.view.bounds, to: nil)
      let marker = try ctx.unwrap(peekMarker(), "the marker")
      // On its top edge, as on a pop-up's card, the window's title-bar strip or not.
      ctx.expect(abs(marker.midY - card.maxY) <= 2 && marker.minX >= card.minX + 10, "centered on the Peek's top edge, from its left",
                 "marker \(marker) card \(card)")
      // Past its fade-in, and the page drawn; then dark.
      await ctx.sleep(0.8)
      ctx.capture(w, "agent-peek-marker-light")
      app.colorScheme = .dark
      _ = await dew(["text", "--tab", ref], env)
      await ctx.sleep(0.8)
      ctx.capture(w, "agent-peek-marker-dark")
      app.colorScheme = .light

      // Navigate goes in the Peek; the pinned page stays where it was.
      let other = try ctx.fixture("/agent/popup-signin.html")
      let moved = await dew(["navigate", other.absoluteString, "--tab", ref, "--wait", "--timeout", "10"], env)
      ctx.expect(moved.status == 0, "navigate in the Peek", moved.stderr)
      ctx.expectEqual(peek.handle.state.url?.path, "/agent/popup-signin.html", "the Peek went there")
      ctx.expectEqual(page.tab.url, pageURL, "its page stayed")

      // Close closes the Peek, not the page.
      let closed = await dew(["close", ref], env)
      ctx.expect(closed.status == 0, "close the Peek", closed.stderr)
      try await ctx.waitUntil("the Peek is gone", timeout: 4) { app.runtime.agentPopups(of: page.tab).isEmpty }
      ctx.expect(app.tab(page.tab.id) != nil && app.library.tab(withID: page.tab.id)?.liveState.pendingDeletion != true, "its page is open")
    }

    // In front: a real click (HID events the window server routes), so the title-bar strip's own press handling is in it.
    s.test("agent popups: a Peek's agent marker on its card's top edge in the window's title-bar strip takes a real click on Stop",
           timeout: 120, requires: [.shellDriver, .foreground, .fixtures, .realEngine, .captures]) { [self] ctx in
      let page = try await cursorPage(ctx, "E2E peek strip", fixture: "/agent/popup-opener.html")
      let (w, id, dew, env, app) = (page.window, page.id, page.dew, page.env, page.app)
      let scheme = app.colorScheme, pinnedOn = app.preferences.peekPinnedPageLinks
      app.colorScheme = .light
      app.preferences.peekPinnedPageLinks = true
      page.tab.pinned = true
      page.tab.pinnedURL = page.tab.url
      ctx.onCleanup { @MainActor in
        app.colorScheme = scheme
        app.preferences.peekPinnedPageLinks = pinnedOn
        page.tab.pinned = false
        AgentPresence.shared.resume(page.key)
        for popup in app.runtime.agentPopups(of: page.tab) { _ = app.effects.withdrawPopup(popup.handle); app.runtime.closePeek(popup.handle) }
      }
      let clicked = await dew(["click", "#other-site", "--tab", id], env)
      try ctx.require(clicked.status == 0, "the agent clicks the link", clicked.stderr)
      let ref = try ctx.unwrap(((clicked.json as? [String: Any])?["openedPopups"] as? [String])?.first, "the Peek")
      let peek = try ctx.unwrap(app.runtime.agentPopups(of: page.tab).first, "its handle")
      @MainActor func peekMarker(_ part: String = "") -> NSRect? {
        for id in [ref, "popup-\(peek.handle.id.rawValue)"] { if let f = E2EViewFrames.frame("agent.marker.\(part)\(id)", in: w) { return f } }
        return nil
      }
      try await ctx.waitUntil("its page loaded", timeout: 10) { peek.handle.state.url?.path == "/agent/popup-peek.html" && !peek.handle.state.isLoading }
      _ = await dew(["text", "--tab", ref], env)
      try await ctx.waitUntil("its Stop shows", timeout: 3) { peekMarker("stop.") != nil }
      let card = peek.handle.view.convert(peek.handle.view.bounds, to: nil)
      let marker = try ctx.unwrap(peekMarker(), "the marker")
      let stop = try ctx.unwrap(peekMarker("stop."), "its Stop")
      ctx.expect(abs(marker.midY - card.maxY) <= 2, "on the Peek's top edge", "marker \(marker) card \(card)")
      // The window's title-bar strip: above its content layout rect (window coordinates).
      try ctx.require(stop.midY > w.contentLayoutRect.maxY, "its Stop sits in the title-bar strip",
                      "stop \(stop) strip starts at \(w.contentLayoutRect.maxY)")
      await ctx.sleep(0.8)
      ctx.capture(w, "agent-peek-marker-edge-light")
      let frameBefore = w.frame
      await RealPointer.click(at: NSPoint(x: stop.midX, y: stop.midY), in: w)
      try await ctx.waitUntil("Stop took the real click: the marker goes", timeout: 3) { peekMarker() == nil }
      ctx.expectEqual(w.frame, frameBefore, "the window didn't move or zoom")
      let refused = await dew(["text", "--tab", ref], env)
      ctx.expect(refused.status == DewCommands.AgentExit.stopped, "stopped: its next command is refused", refused.stderr)
    }

    s.test("agent popups: a pop-up needs its own site, its opener's and a Peek's it opened from, each asked for in turn; a blank one goes by its origin",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine]) { [self] ctx in
      let (d, _) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let permissions = try ctx.unwrap(delegate.agentPermissions, "agent permissions")
      let store = permissions.store
      let dew = try await agentDew(ctx, delegate)
      let key = UISuites.ownAppKey()
      let asked = permissions.asks, attention = permissions.drawsAttention, limit = AgentPermissions.waitLimit
      permissions.asks = true
      permissions.drawsAttention = false
      AgentPermissions.waitLimit = 1
      ctx.onCleanup {
        permissions.asks = asked
        permissions.drawsAttention = attention
        AgentPermissions.waitLimit = limit
        for question in permissions.questions { permissions.dismissed(question) }
        store.removeAll(agentKey: key)
      }
      let ws = await d.e2eCreateWorkspace(title: "Popup sites")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
      await d.e2eSelectWorkspace(id: ws)
      let url = try ctx.fixture("/agent/popup-opener.html")
      let pageSite = try ctx.unwrap(AgentSite.site(of: url), "the page's site")
      store.removeAll(agentKey: key)
      @MainActor func allow(_ site: String) {
        store.record(AgentGrant(agentKey: key, agentName: "Dew", site: site, scope: .always, allowed: true),
                     session: UISuites.thisProcess())
      }
      allow(pageSite)

      let opened = await dew(["open", url.absoluteString, "--wait", "--timeout", "15"], [:])
      let id = try ctx.unwrap((opened.json as? [String: Any])?["id"] as? String, "the page")
      let tab = try ctx.unwrap(app.library.tab(withID: UUID(uuidString: id)!), "its tab")
      ctx.onCleanup { @MainActor in
        for popup in app.runtime.agentPopups(of: tab) { app.runtime.closePopup(popup.handle); _ = app.effects.withdrawPopup(popup.handle) }
      }
      let clicked = await dew(["click", "#signin", "--tab", id], [:])
      try ctx.require(clicked.status == 0, "the page's own site is allowed: the click goes", clicked.stderr)
      let ref = try ctx.unwrap(((clicked.json as? [String: Any])?["openedPopups"] as? [String])?.first, "the pop-up")
      let popup = try ctx.unwrap(app.runtime.agentPopups(of: tab).first, "its handle")
      try await ctx.waitUntil("its page loaded", timeout: 10) { popup.handle.state.url != nil && !popup.handle.state.isLoading }
      let popupSite = try ctx.unwrap(AgentSite.site(of: popup.handle.state.url), "the pop-up's site")
      try ctx.require(popupSite != pageSite, "the pop-up is another site", "\(popupSite)")

      // Its own site, not allowed: asked about, and nothing read meanwhile.
      let first = await dew(["snapshot", "--tab", ref], [:])
      ctx.expectEqual(first.status, DewCommands.unansweredCode, "the pop-up's site is asked about")
      ctx.expect(permissions.questions.contains { $0.site == popupSite }, "the question is about the pop-up's site",
                 permissions.questions.map(\.site).joined(separator: ", "))
      for question in permissions.questions { permissions.dismissed(question) }

      // Its own site allowed, its opener's not: asked about the opener's.
      store.removeAll(agentKey: key)
      allow(popupSite)
      let second = await dew(["snapshot", "--tab", ref], [:])
      ctx.expectEqual(second.status, DewCommands.unansweredCode, "a pop-up of a page nobody allowed isn't reached")
      ctx.expect(permissions.questions.contains { $0.site == pageSite }, "the question is about its opener's site",
                 permissions.questions.map(\.site).joined(separator: ", "))
      for question in permissions.questions { permissions.dismissed(question) }

      // Both: read.
      allow(pageSite)
      let both = await dew(["snapshot", "--tab", ref], [:])
      ctx.expect(both.status == 0, "both allowed: read", both.stderr)

      // A blank pop-up the page filled: its origin is the page's, allowed.
      store.removeAll(agentKey: key)
      allow(pageSite)
      let blankClick = await dew(["click", "#blank", "--tab", id], [:])
      let blank = try ctx.unwrap(((blankClick.json as? [String: Any])?["openedPopups"] as? [String])?.first, "the blank pop-up")
      let receipt = await dew(["text", "--tab", blank], [:])
      ctx.expect(receipt.status == 0 && ((receipt.json as? [String: Any])?["text"] as? String)?.contains("Receipt 1042") == true,
                 "a blank pop-up is read as its page's origin, allowed", receipt.stderr)
      ctx.expect(!permissions.questions.contains { $0.site == popupSite }, "nothing asked about another site for it")
      for popup in app.runtime.agentPopups(of: tab) { app.runtime.closePopup(popup.handle); _ = app.effects.withdrawPopup(popup.handle) }

      // A pop-up a Peek's page opened acts for that page too: with the page's site and the pop-up's (here the same)
      // allowed, the Peek's site is still asked about.
      let pinnedOn = app.preferences.peekPinnedPageLinks
      app.preferences.peekPinnedPageLinks = true
      tab.pinned = true
      tab.pinnedURL = tab.url
      ctx.onCleanup { @MainActor in
        app.preferences.peekPinnedPageLinks = pinnedOn
        tab.pinned = false
        for popup in app.runtime.agentPopups(of: tab) { _ = app.effects.withdrawPopup(popup.handle); app.runtime.closePopup(popup.handle) }
      }
      let toPeek = await dew(["click", "#other-site", "--tab", id], [:])
      try ctx.require(toPeek.status == 0, "the Peek opens", toPeek.stderr)
      let peek = try ctx.unwrap(app.runtime.agentPopups(of: tab).first { $0.isPeek }, "the Peek")
      try await ctx.waitUntil("its page loaded", timeout: 10) { peek.handle.state.url?.path == "/agent/popup-peek.html" && !peek.handle.state.isLoading }
      // The person's click in the Peek (not the agent's: its site isn't allowed).
      _ = try await ctx.js(peek.handle, "(document.getElementById('signin').click(), true)", userGesture: true)
      try await ctx.waitUntil("its pop-up opened", timeout: 8) { app.runtime.agentPopups(of: tab).contains { !$0.isPeek } }
      let chained = try ctx.unwrap(app.runtime.agentPopups(of: tab).first { !$0.isPeek }, "the Peek's pop-up")
      ctx.expect(chained.openedVia.contains { $0 === peek.handle }, "opened via the Peek")
      try await ctx.waitUntil("its page loaded", timeout: 10) { chained.handle.state.url != nil && !chained.handle.state.isLoading }
      allow(try ctx.unwrap(AgentSite.site(of: chained.handle.state.url), "its site"))
      let throughPeek = await dew(["snapshot", "--tab", "popup-\(chained.id.rawValue)"], [:])
      ctx.expectEqual(throughPeek.status, DewCommands.unansweredCode, "the Peek's site is asked about")
      ctx.expect(permissions.questions.contains { $0.site == popupSite }, "the question is about the Peek's site",
                 permissions.questions.map(\.site).joined(separator: ", "))
    }
  }
}
