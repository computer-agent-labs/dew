
#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import WebKit

/// The error card over a page whose load failed (`ErrorPageView`, from `TabLiveState.loadState`), in the main window and
/// in a mini-window alike. The card takes the page's view out of its window, so Chromium sees its own error page under it
/// hidden and doesn't retry it (its auto-reload runs only while the page is visible): the card's own retries
/// (`ErrorAutoRetry`, Chrome's 1 s, 5 s, 30 s…) are the only ones, and the one that loads the page must not leave the
/// error behind, or the page comes back to the main window under a card.
extension UISuites {
  func addErrorCardTests(_ s: E2ESuite) {
    s.test("error card: a page that failed in a mini-window shows Dew's card there and retries by itself as in a pane, Chromium's page under it not retrying as well; one that loads on a retry comes back with no card",
           timeout: 90, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let f = try ctx.unwrap(ctx.fixtures, "fixtures")
      let origin = try ctx.unwrap(f.comebackOrigin, "comeback origin")
      let retry = app.runtime.errorRetry
      await f.setComeback(up: false)
      ctx.onCleanup {
        await f.setComeback(up: false)
        _ = await f.setStarting(ms: 0)
        if !retry.online { retry.setOnline(true) }
      }
      let tree = try await ctx.workspace(d, "Error card mini", tree: [("page", [])], urls: [try ctx.fixture("/nav/a.html")])
      let id = tree["page"]
      try await ctx.clickRow(d, w, id)
      _ = try await ctx.readyBrowser(d, w, id)
      let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "page tab")
      let live = tab.liveState
      await d.e2eOpenMiniWindow(tabID: id)
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: id) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: id), "mini-window")
      ctx.env.registerOwnWindow(mini)
      ctx.onCleanup { if tab.liveState.miniWindowID != nil { app.effects.returnFromMiniWindow(tab) } }
      mini.makeKeyAndOrderFront(nil)
      @MainActor func cardShows() -> Bool { E2EViewFrames.frame("content.errorPage", in: mini) != nil }

      // A host that doesn't resolve (-105): Dew's card in the mini-window, as in a pane.
      app.runtime.navigate(tab, to: try ctx.unwrap(URL(string: "http://dew-e2e-mini-window.invalid/"), "unresolvable address"))
      try await ctx.waitUntil("the load failed (no such host)", timeout: 15) { live.loadState.error != nil }
      ctx.expectEqual(live.loadState.error?.code, ErrorPageContent.NetError.nameNotResolved, "the host doesn't resolve")
      try await ctx.waitUntil("Dew's card in the mini-window", timeout: 3) { cardShows() }
      await ctx.sleep(0.8)  // its appearance
      ctx.capture(mini, "mini-window-error-card-105")

      // A server refusing its handshakes (-113): Dew's card retries at Chrome's 1 s and 5 s, as in a pane.
      if let starting = f.startingOrigin {
        ctx.expect(await f.setStarting(ms: 60_000), "the server refuses handshakes")
        app.runtime.navigate(tab, to: starting.appending(path: "nav/b.html"))
        let refused = ErrorPageContent.NetError.sslVersionOrCipherMismatch
        try await ctx.waitUntil("the SSL card (handshake refused)", timeout: 15) { live.loadState.error?.code == refused }
        try await ctx.waitUntil("Dew's card in the mini-window", timeout: 3) { cardShows() }
        let triesBefore = retry.triesStarted
        let browser = try ctx.unwrap(app.runtime.browser(for: tab), "the page's browser")
        let failuresBefore = browser.state.loadFailureCount
        let refusedBefore = await f.startingRefused()
        await ctx.sleep(0.8)  // its appearance
        ctx.capture(mini, "mini-window-error-card-113")
        try await ctx.waitUntil("Dew's 1 s and 5 s tries went out and were refused", timeout: 10) {
          retry.triesStarted == triesBefore + 2 && live.navigationPendingSince == nil && retry.isScheduled(tab.id)
        }
        let failed = browser.state.loadFailureCount - failuresBefore
        let seen = await f.startingRefused() - refusedBefore
        ctx.log("Dew's 2 tries: \(failed) failed loads, \(seen) refused connections")
        ctx.expectEqual(failed, 2, "each Dew try failed")
        ctx.expectEqual(live.loadState.error?.code, refused, "still the card")
        ctx.expect(cardShows(), "Dew's card still shows")
        _ = await f.setStarting(ms: 0)
      } else {
        ctx.log("no starting server (openssl made no certificate): the -113 part skipped")
      }

      // A server that's down (-102), then back while Dew's retries are paused (offline, as the connection monitor says):
      // nothing under the card loads it (Chromium's own page would have, at 1 s and 5 s); the connection back, Dew's
      // retry loads it at once.
      retry.setOnline(false)
      app.runtime.navigate(tab, to: origin.appending(path: "nav/b.html"))
      try await ctx.waitUntil("the load failed (server down)", timeout: 15) { live.loadState.error?.code == -102 }
      try await ctx.waitUntil("Dew's card in the mini-window", timeout: 3) { cardShows() }
      await ctx.sleep(0.8)  // its appearance
      ctx.capture(mini, "mini-window-error-card-102")
      let triesBefore = retry.triesStarted
      let up = await f.setComeback(up: true)
      ctx.expect(up, "the server is back")
      await ctx.sleep(7)
      ctx.expectEqual(live.loadState.error?.code, -102, "nothing under the card retried: Chromium's page didn't load it")
      ctx.expectEqual(retry.triesStarted, triesBefore, "offline: no timed retry")
      let start = Date()
      retry.setOnline(true)
      try await ctx.waitUntil("Dew's retry loaded the page in the mini-window", timeout: 5) {
        live.loadState == .loaded(nil) && tab.title == "Nav B"
      }
      ctx.metric("ui.error_card.mini_window_loaded_after_server_back", Date().timeIntervalSince(start) * 1000)
      ctx.expectEqual(retry.triesStarted, triesBefore + 1, "Dew's retry, at once, loaded it")
      try await ctx.waitUntil("the card went", timeout: 3) { !cardShows() }
      // Its page is back in the mini-window (`pageCovered` gave it back), not only once it returns to the main window.
      try await ctx.waitUntil("the loaded page is back in the mini-window", timeout: 3) {
        app.runtime.browser(for: tab)?.view.window === mini
      }

      app.effects.returnFromMiniWindow(tab)
      try await ctx.waitUntil("back in the main window", timeout: 5) { tab.liveState.miniWindowID == nil && d.e2eActiveTabID() == id }
      await ctx.sleep(0.5)
      ctx.expect(tab.liveState.loadState.error == nil, "no error card over the loaded page")
      ctx.expect(app.runtime.browser(for: tab)?.state.lastError == nil, "no error behind it")
    }

    s.test("error card: in the main window the card stays while the server is down; Try again loads the page; an agent gets the card, its Try Again dew reload; dew back on a first load opened from another page goes back to it",
           timeout: 60, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let f = try ctx.unwrap(ctx.fixtures, "fixtures")
      let origin = try ctx.unwrap(f.comebackOrigin, "comeback origin")
      await f.setComeback(up: false)
      ctx.onCleanup { await f.setComeback(up: false) }
      let tree = try await ctx.workspace(d, "Error card", tree: [("page", [])], urls: [origin.appending(path: "nav/b.html")])
      let id = tree["page"]
      try await ctx.clickRow(d, w, id)
      let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "page tab")
      try await ctx.waitUntil("the error card shows (server down)", timeout: 15) { tab.liveState.loadState.error?.code == -102 }
      await ctx.sleep(1.5)
      ctx.expect(tab.liveState.loadState.error?.code == -102, "the card stays while the server is down")
      // An agent gets the card (Chromium's own error page is under it), its Try Again as dew reload; scripts refused.
      await WebKitRoutingE2ESuites.agentsGetTheErrorCard(ctx, tab, hidden: "Nav B", openInChromium: false)
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let (dew, _) = try await UISuites().dewTool(ctx, delegate, json: false)
      // Its logs are still the agent's (not under a certificate warning): dew console goes on.
      let logs = await dew(["console", "--tab", tab.id.uuidString])
      ctx.log("dew console under the card: exit \(logs.status), \(logs.stdout.prefix(300)) \(logs.stderr)")
      ctx.expect(logs.status == 0, "dew console under Dew's error card", logs.stderr)
      let up = await f.setComeback(up: true)
      ctx.expect(up, "the server is back")
      // The card's Try Again, as an agent's dew reload.
      let reloaded = await dew(["reload", "--tab", tab.id.uuidString])
      ctx.expect(reloaded.status == 0, "dew reload: the card's Try Again", reloaded.stderr)
      try await ctx.waitUntil("Try again loaded the page and the card went", timeout: 10) {
        tab.liveState.loadState == .loaded(nil) && tab.title == "Nav B"
      }
      // A page opened from it whose first load fails: the card's Back closes it for its opener (no history of its own),
      // and so does an agent's dew back.
      await f.setComeback(up: false)
      let child = try ctx.unwrap(app.actions.createTab(in: tab.workspace, url: origin.appending(path: "nav/c.html"), switchToTab: true,
                                                       parent: tab), "a page opened from it")
      child.liveState.opener = tab  // as a link opened in a new page sets it (`TabRuntime`)
      try await ctx.waitUntil("its first load's error card", timeout: 15) { child.liveState.loadState.error?.code == -102 }
      // With --wait, as agents ask: it waits on the opener, the page now, and names it (the closed page has nothing to wait for).
      let back = await dew(["back", "--wait", "--tab", child.id.uuidString])
      ctx.log("dew back on a first load's card: exit \(back.status), \(back.stdout) \(back.stderr)")
      ctx.expect(back.status == 0, "dew back --wait on the card of a page opened from another: the card's Back", back.stdout + back.stderr)
      ctx.expect(back.stdout.contains("went back to") && back.stdout.contains(DewCommands.shortID(tab.id)),
                 "it names the opener, the page now", back.stdout)
      try await ctx.waitUntil("dew back closed it for its opener", timeout: 5) {
        app.library.tab(withID: child.id) == nil || child.liveState.pendingDeletion
      }
      ctx.expectEqual(app.mainPaneTab?.id, tab.id, "its opener is the page in front again")
    }
    s.test("error card: with no internet it offers Find the Raccoon, which opens on its own page over Main's whole page area; real keys and clicks play it offline, and it keeps only its best score and sound",
           timeout: 180, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let page = try ctx.fixture("/nav/a.html")
      let tree = try await ctx.workspace(d, "Raccoon card", tree: [("page", []), ("other", [])], urls: [page, try ctx.fixture("/nav/b.html")])
      let id = tree["page"], otherID = tree["other"]
      // Both pages loaded, so each has a title of its own (the game's tabs are named after them).
      try await ctx.clickRow(d, w, otherID)
      _ = try await ctx.readyBrowser(d, w, otherID)
      let other = try ctx.unwrap(UUID(uuidString: otherID).flatMap { app.library.tab(withID: $0) }, "other tab")
      try await ctx.waitUntil("the other page has its title", timeout: 10) { other.title == "Nav B" }
      try await ctx.clickRow(d, w, id)
      _ = try await ctx.readyBrowser(d, w, id)
      let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "page tab")
      try await ctx.waitUntil("the page has its title", timeout: 10) { tab.title == "Nav A" }
      let workspace = try ctx.unwrap(tab.workspace, "the page's workspace")
      let defaults = app.defaults
      let kept = (defaults.object(forKey: RaccoonGame.bestKey), defaults.object(forKey: RaccoonGame.soundKey))
      defaults.removeObject(forKey: RaccoonGame.bestKey)
      defaults.removeObject(forKey: RaccoonGame.soundKey)
      ctx.onCleanup {
        RaccoonE2E.closeModal(app)
        tab.liveState.loadState = .loaded(nil)
        await RaccoonE2E.closeGamePages(d, workspace)
        defaults.set(kept.0, forKey: RaccoonGame.bestKey)
        defaults.set(kept.1, forKey: RaccoonGame.soundKey)
      }
      let play = RaccoonE2E.play
      let themeBefore = app.preferences.colorScheme
      // Another error: no game. No failed address, so the card's auto-retry (http and https only) leaves these alone.
      tab.liveState.loadState = .loaded(LoadError(code: -105, description: "ERR_NAME_NOT_RESOLVED", failedURL: nil))
      try await ctx.waitUntil("the card shows", timeout: 5) { E2EViewFrames.frame("content.errorPage", in: w) != nil }
      await ctx.sleep(0.5)
      ctx.expect(E2EViewFrames.frame(play, in: w) == nil, "a name that didn't resolve offers no game")

      let offline = LoadError(code: -106, description: "ERR_INTERNET_DISCONNECTED", failedURL: nil)
      tab.liveState.loadState = .loaded(offline)
      _ = try await ctx.visibleControl(play, in: w, "Play Find the Raccoon", timeout: 5)
      await ctx.sleep(0.8)  // the card springs in
      let action = try ctx.unwrap(E2EViewFrames.frame("content.errorPage.action", in: w), "Try Again")
      let offer = try ctx.unwrap(E2EViewFrames.frame(play, in: w), "Play")
      ctx.expect(offer.maxY <= action.minY || offer.minY >= action.maxY, "Play is its own row, apart from the card's button (\(offer) vs \(action))")
      let pageArea = try ctx.unwrap(E2EViewFrames.frame("content.errorPage", in: w), "the card's area (the page area)")
      ctx.capture(w, "raccoon-main-card")
      let web = try await RaccoonE2E.open(ctx, w)
      let gamePage = try ctx.unwrap(RaccoonE2E.gamePage(workspace), "the game's page")
      try await ctx.waitUntil("the game's page is Main's page", timeout: 5) {
        workspace.primaryTab === gamePage && app.displayedPrimaryTab === gamePage && !gamePage.displayInSideView
      }
      ctx.expect(tab.liveState.loadState.error?.code == -106 && workspace.tabs.contains { $0 === tab },
                 "the page with no internet stays as it was, behind the game's page")
      ctx.expect(await RaccoonE2E.js(web, "String(window.__dew.best) + ',' + String(window.__dew.sound)") == "0,false",
                 "it starts from no best score, sound off")
      // Its tabs are named after the workspace's own pages (not the game's page): the raccoons steal Dew's tabs.
      let named = await RaccoonE2E.js(web, "JSON.stringify(Array.from(window.__dew.tabs || []).sort())")
      ctx.expect(named == "[\"Nav A\",\"Nav B\"]", "the game's tabs carry the two pages' names (\(named ?? "nil"))")
      // Their rows are on screen in the sidebar: the rows are the tabs (the game draws none of its own).
      ctx.expect(await RaccoonE2E.js(web, "String(window.__dew.rows) + ',' + String(window.__raccoonState().tabs)") == "true,2",
                 "the sidebar's rows are the game's tabs: two of them")
      // The rest of the window goes dark while the game is on screen, and the game is told both rows are on screen.
      try await ctx.waitUntil("the window is in the Dark theme and darker still around the game, and the game knows its two rows are on screen", timeout: 5) {
        app.raccoonLayer?.isDark == true && app.raccoonLayer?.rowsOnScreen == 3 && app.palette.setting == .dark
          && app.palette.resolvedColorScheme == .dark
      }
      ctx.expect(app.preferences.colorScheme == themeBefore, "the theme setting itself is not touched")
      // The rows are found the same with Classic sidebar on or off (the other sidebar layout).
      let pinnedBefore = app.preferences.pinnedSectionForTests
      ctx.onCleanup { app.preferences.pinnedSectionForTests = pinnedBefore }
      let pinnedNow = PinnedSection.isEnabled
      app.preferences.pinnedSectionForTests = !pinnedNow
      ctx.expect(PinnedSection.isEnabled != pinnedNow, "the sidebar's layout switched")
      await ctx.sleep(0.6)
      ctx.expect(app.raccoonLayer?.rowsOnScreenNow() == 3, "with the other sidebar layout both rows are still found on screen")
      app.preferences.pinnedSectionForTests = pinnedBefore
      await ctx.sleep(0.6)
      ctx.expect(app.raccoonLayer?.rowsOnScreenNow() == 3, "and back again")
      // The whole page area under the top bar, as the card had it.
      let board = try ctx.unwrap(E2EViewFrames.frame("content.raccoonGame", in: w), "the game's frame")
      ctx.expect(abs(board.width - pageArea.width) < 2 && abs(board.height - pageArea.height) < 2 && abs(board.minX - pageArea.minX) < 2,
                 "the game fills the page area (\(board) vs \(pageArea))")

      // Real keys, through Dew's key monitor: the game has the keyboard, Space starts it (not Lazy Search), → moves the
      // flashlight.
      try await ctx.waitUntil("the title screen", timeout: 5) { await RaccoonE2E.state(web, "mode") == "title" }
      try await ctx.waitUntil("the game took the keyboard", timeout: 5) { RaccoonE2E.hasKeyboard(w, web) }
      await E2EInput.press(.space, in: w)
      try await ctx.waitUntil("Space started the game", timeout: 3) { await RaccoonE2E.state(web, "mode") == "play" }
      ctx.expect(app.commandSystem?.env.modals.modal == nil, "no Dew shortcut took Space (Lazy Search on a page)")
      let x0 = Double(await RaccoonE2E.state(web, "beam.x") ?? "") ?? -1
      await E2EInput.press(.rightArrow, in: w, hold: 0.6)
      let x1 = Double(await RaccoonE2E.state(web, "beam.x") ?? "") ?? -1
      ctx.expect(x0 >= 0 && x1 > x0 + 20, "→ moved the flashlight right (\(x0) → \(x1))")
      ctx.expect(app.commandSystem?.env.modals.modal == nil, "no Dew shortcut took →")
      // The light out of the raccoons' way (the top of the board), so the thief isn't caught by a light left on its path.
      await E2EInput.press(.upArrow, in: w, hold: 1.2)
      // A raccoon takes a tab in the game (night 1 always sends one for the second tab): the page it is named after
      // shows as stolen in the sidebar. A look only: the page is still there, loaded, with its own name.
      // First a raccoon leaves the game for the sidebar: Dew draws it at the row (not with Reduce Motion or animations off).
      let moves = !Motion.reduceMotion && Motion.animationsAllowed
      var sawRaccoon = false
      try await ctx.waitUntil("a raccoon went to the sidebar, or already has a tab", timeout: 90) {
        if (app.raccoonLayer?.runnerCount ?? 0) > 0 { sawRaccoon = true }
        return sawRaccoon || tab.liveState.takenByRaccoon || other.liveState.takenByRaccoon
      }
      if sawRaccoon {
        await ctx.sleep(0.6)  // it runs over and tugs
        ctx.capture(w, "raccoon-at-sidebar")
      }
      try await ctx.waitUntil("a raccoon took a tab: its page's row shows it", timeout: 30) {
        if (app.raccoonLayer?.runnerCount ?? 0) > 0 { sawRaccoon = true }
        return tab.liveState.takenByRaccoon || other.liveState.takenByRaccoon
      }
      ctx.expect(sawRaccoon == moves, "Dew's own raccoon was out at the row (\(sawRaccoon), animations \(moves))")
      await ctx.sleep(0.12)  // on its way back with the tab
      ctx.capture(w, "raccoon-carries-row")
      // It is back in the game about a second after it had the tab (the page's `raidBack`).
      try await ctx.waitUntil("the raccoon is back in the game", timeout: 4) { (app.raccoonLayer?.runnerCount ?? 0) == 0 }
      await ctx.sleep(0.2)   // the row and the game's next frames
      ctx.capture(w, "raccoon-stolen-row")
      ctx.expect(workspace.tabs.contains { $0 === tab } && workspace.tabs.contains { $0 === other } && tab.title == "Nav A" && other.title == "Nav B",
                 "both pages are still there under their own names")
      // Dew's own ⌘ keys still work while the game has the keyboard: ⌘L opens the address bar.
      await E2EInput.press("l", modifiers: .command, in: w)
      try await ctx.waitUntil("⌘L opened the address bar over the game", timeout: 5) { app.commandSystem?.env.modals.modal != nil }
      RaccoonE2E.closeModal(app)
      try await ctx.waitUntil("the address bar closed", timeout: 5) { app.commandSystem?.env.modals.modal == nil }
      // The keyboard comes back to the game: Space resumes it, no click needed.
      try await ctx.waitUntil("the game has the keyboard again after the address bar", timeout: 5) { RaccoonE2E.hasKeyboard(w, web) }
      ctx.expect(await RaccoonE2E.state(web, "mode") == "paused", "the address bar paused the game")
      // While it is paused (it says nothing itself): the tabs it says a raccoon has are the rows marked, the rest are
      // not; anything but a whole number from 0 to 31 changes nothing.
      let stolen = { [tab.liveState.takenByRaccoon, other.liveState.takenByRaccoon] }
      _ = await RaccoonE2E.js(web, "window.webkit.messageHandlers.raccoon.postMessage({ taken: 0 }); 'sent'")
      try await ctx.waitUntil("no tab taken: no row marked", timeout: 5) { stolen() == [false, false] }
      _ = await RaccoonE2E.js(web, "const r = window.webkit.messageHandlers.raccoon; r.postMessage({ taken: 32 }); r.postMessage({ taken: 1.5 }); r.postMessage({ taken: true }); r.postMessage({ taken: 3, best: 1 }); r.postMessage({ raid: 32768 }); 'sent'")
      await ctx.sleep(0.6)
      ctx.expect(stolen() == [false, false], "a number out of range, a fraction, a bool or two fields at once mark nothing")
      _ = await RaccoonE2E.js(web, "window.webkit.messageHandlers.raccoon.postMessage({ taken: 31 }); 'sent'")
      try await ctx.waitUntil("every tab taken: both pages' rows marked (and nothing else)", timeout: 5) { stolen() == [true, true] }
      ctx.expect(gamePage.liveState.takenByRaccoon == false, "the game's own page is never one of its tabs")
      await E2EInput.press(.space, in: w)
      try await ctx.waitUntil("Space resumed the game", timeout: 3) { await RaccoonE2E.state(web, "mode") == "play" }
      // Esc pauses the game and hands the keyboard back to Dew.
      // A click on the game takes it back and goes on: the first of the catches' clicks below.
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("Esc paused the game and the keyboard went back to the window", timeout: 3) {
        await RaccoonE2E.state(web, "mode") == "paused" && !RaccoonE2E.keyboardInsideGame(w)
      }
      ctx.expect(app.commandSystem?.env.modals.modal == nil && RaccoonE2E.gamePage(workspace) === gamePage, "Esc did nothing else")
      // It stays Dew's when a modal closes (the address bar gave it back to the game above, when the game had it).
      await E2EInput.press("l", modifiers: .command, in: w)
      try await ctx.waitUntil("⌘L opened the address bar after Esc", timeout: 5) { app.commandSystem?.env.modals.modal != nil }
      RaccoonE2E.closeModal(app)
      try await ctx.waitUntil("the address bar closed", timeout: 5) { app.commandSystem?.env.modals.modal == nil }
      await ctx.sleep(0.3)
      ctx.expect(!RaccoonE2E.keyboardInsideGame(w), "after Esc the keyboard is still Dew's when the address bar closes")

      // Offline whatever the Mac's network: Dew's own fixture server is out of its reach.
      let reached = try? await web.callAsyncJavaScript(
        "try { await fetch(u, { mode: 'no-cors' }); return 'reached'; } catch (e) { return 'blocked'; }",
        arguments: ["u": page.absoluteString], in: nil, contentWorld: .page) as? String
      ctx.expect(reached == "blocked", "the game can't reach the network (got \(reached ?? "nil"))")

      // Real catches (a click on a raccoon's sprite is an instant catch). The record they set is kept at once.
      var record = 0
      for catchNumber in 1...2 {
        let caught = try await RaccoonE2E.catchOne(ctx, web, in: w)
        ctx.expect(caught == catchNumber, "catch \(catchNumber) by a real click (caught \(caught))")
        record = Int(await RaccoonE2E.state(web, "score") ?? "") ?? 0
      }
      ctx.expect(record > 0, "a score from real catches (\(record))")
      ctx.expect(RaccoonE2E.hasKeyboard(w, web), "the click on the paused game took the keyboard back")
      await ctx.sleep(0.5)
      ctx.capture(w, "raccoon-main-game")
      // After Esc Dew's single keys work again: D marks the game's page done, as any page. The game goes, the keyboard
      // isn't left on it, the record is kept.
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("Esc paused the game and gave the keyboard back to the window", timeout: 3) {
        await RaccoonE2E.state(web, "mode") == "paused" && !RaccoonE2E.keyboardInsideGame(w)
      }
      // The score as the game stopped (it went on for a moment after the catches: a raccoon may have walked into the light).
      record = Int(await RaccoonE2E.state(web, "score") ?? "") ?? record
      await E2EInput.press("d", in: w)
      try await ctx.waitUntil("D marked its page done: the game ended", timeout: 5) {
        RaccoonGameWebView.live == nil && RaccoonE2E.gamePage(workspace) == nil
      }
      ctx.expect(!RaccoonE2E.keyboardInsideGame(w), "the keyboard went back to the window")
      ctx.expect(!tab.liveState.takenByRaccoon && !other.liveState.takenByRaccoon && (app.raccoonLayer?.runnerCount ?? 0) == 0
                   && app.raccoonLayer?.isDark == false && app.palette.setting == themeBefore,
                 "with the game gone no page's row is marked as stolen, no raccoon is out and the window is in its own theme again")
      ctx.expect(defaults.integer(forKey: RaccoonGame.bestKey) == record,
                 "the record was kept (\(defaults.integer(forKey: RaccoonGame.bestKey)) vs \(record))")
      try await ctx.clickRow(d, w, id)
      _ = try await ctx.visibleControl(play, in: w, "the card again, on its page", timeout: 5)
      let reopened = try await RaccoonE2E.open(ctx, w)
      ctx.expect(await RaccoonE2E.js(reopened, "String(window.__dew.best)") == String(record), "it opens again from that best")
      try await ctx.waitUntil("the game shows (hidden until its page is in)", timeout: 5) { reopened.alphaValue == 1 }

      // Sound: M, a real key. Where WebKit gives the page no Web Audio (Lockdown Mode may not), the switch is hidden and M
      // does nothing.
      try await ctx.waitUntil("the game took the keyboard again", timeout: 5) { RaccoonE2E.hasKeyboard(w, reopened) }
      let audio = await RaccoonE2E.state(reopened, "soundAvailable") == "true"
      ctx.metric("ui.error_card.raccoon_sound_available", audio ? 1 : 0)
      await E2EInput.press("m", in: w)
      await ctx.sleep(0.5)
      ctx.expect(defaults.bool(forKey: RaccoonGame.soundKey) == audio, audio ? "M turned sound on and it's kept" : "no Web Audio: M did nothing")
      ctx.expect(app.commandSystem?.env.modals.modal == nil, "no Dew shortcut took M")

      // Nothing but a whole score in range, or a sound switch, is taken; the best never goes down.
      let higher = record + 1000
      ctx.expect(await RaccoonE2E.js(reopened, "window.webkit.messageHandlers.raccoon.postMessage({ best: \(higher) }); 'sent'") == "sent", "posted")
      try await ctx.waitUntil("a higher best is kept", timeout: 5) { defaults.integer(forKey: RaccoonGame.bestKey) == higher }
      let soundNow = defaults.bool(forKey: RaccoonGame.soundKey)
      ctx.expect(await RaccoonE2E.js(reopened, "const r = window.webkit.messageHandlers.raccoon; r.postMessage({ best: 99999999 }); r.postMessage({ best: \(higher + 7), sound: \(!soundNow) }); r.postMessage({ sound: 1 }); r.postMessage({ tabs: ['Inbox'] }); 'sent'") == "sent", "bogus messages posted")
      await ctx.sleep(0.6)
      ctx.expect(defaults.integer(forKey: RaccoonGame.bestKey) == higher && defaults.bool(forKey: RaccoonGame.soundKey) == soundNow,
                 "a score out of range, two fields at once, a number for sound or another key change nothing")

      // Play again from the card goes to the page that is open: there is one game page.
      try await ctx.clickRow(d, w, id)
      _ = try await ctx.visibleControl(play, in: w, "the card, with the game's page open behind", timeout: 5)
      _ = try await RaccoonE2E.open(ctx, w)
      ctx.expect(workspace.tabs.filter { $0.dewPage == .findTheRaccoon }.count == 1 && workspace.primaryTab?.dewPage == .findTheRaccoon,
                 "Play goes to the game page that is open: one game page")

      // Away to another workspace and back: the game's page shows a new game, and it has
      // the sidebar's rows as its tabs again and the window dimmed again. The sidebar lays the workspace's rows out a
      // moment after the page area: the game's tabs are dealt once they can be read, not before.
      let elsewhere = try await ctx.workspace(d, "Raccoon elsewhere", tree: [("x", [])], urls: [page])
      let away = try ctx.unwrap(app.library.workspaces.first { $0.tabs.contains { $0.id.uuidString == elsewhere["x"] } }, "the other workspace")
      app.actions.goToWorkspace(away)
      try await ctx.waitUntil("away from the game: no game, no veil, the window's own theme", timeout: 5) {
        app.currentWorkspace === away && RaccoonGameWebView.live == nil && app.raccoonLayer?.isDark == false && app.palette.setting == themeBefore
      }
      app.actions.goToWorkspace(workspace)
      var returned: LockedWebView?
      try await ctx.waitUntil("back on the game's page: a game again", timeout: 10) { returned = RaccoonGameWebView.live; return returned != nil }
      let again = try ctx.unwrap(returned, "the game, back from the other workspace")
      try await ctx.waitUntil("it drew", timeout: 10) {
        await RaccoonE2E.js(again, "String(typeof window.__raccoonState === 'function' && typeof window.__dew === 'object')") == "true"
      }
      ctx.expect(await RaccoonE2E.js(again, "String(window.__dew.rows) + ',' + String(window.__raccoonState().tabs)") == "true,2",
                 "back from another workspace the sidebar's rows are the game's tabs again: no strip of its own")
      try await ctx.waitUntil("and the window is dimmed again, the game told both rows are on screen", timeout: 5) {
        app.raccoonLayer?.isDark == true && app.raccoonLayer?.rowsOnScreen == 3 && app.palette.setting == .dark
      }
      // With the sidebar hidden there are no rows to play for: the game draws its own strip at once, and nothing is dimmed.
      await RaccoonE2E.closeGamePages(d, workspace)
      try await ctx.waitUntil("the game's page closed", timeout: 5) { RaccoonGameWebView.live == nil }
      let sidebarBefore = (app.layout.showLeftPanel, app.layout.leftPanelFloatingEnabled)
      ctx.onCleanup { app.setLeftPanel(showing: sidebarBefore.0, floating: sidebarBefore.1) }
      app.setLeftPanel(showing: false, floating: true)
      await ctx.sleep(0.6)
      _ = app.actions.createTab(in: workspace, url: DewPage.findTheRaccoon.url, switchToTab: true)
      var hiddenGame: LockedWebView?
      // (Sooner than `RaccoonGame.dealWait`: it does not wait for rows that are not coming.)
      try await ctx.waitUntil("with the sidebar hidden the game opens at once", timeout: 0.8) { hiddenGame = RaccoonGameWebView.live; return hiddenGame != nil }
      let strip = try ctx.unwrap(hiddenGame, "the game with the sidebar hidden")
      try await ctx.waitUntil("it drew", timeout: 10) {
        await RaccoonE2E.js(strip, "String(typeof window.__raccoonState === 'function' && typeof window.__dew === 'object')") == "true"
      }
      ctx.expect(await RaccoonE2E.js(strip, "String(window.__dew.rows) + ',' + String(window.__raccoonState().tabs)") == "undefined,5"
                   && app.raccoonLayer?.isDark == false,
                 "with the sidebar hidden the game plays for its own strip of five tabs, and the window isn't dimmed")
      app.setLeftPanel(showing: sidebarBefore.0, floating: sidebarBefore.1)
      await ctx.sleep(0.6)

      // A private page: the game starts from nothing and keeps nothing.
      await RaccoonE2E.closeGamePages(d, workspace)
      try await ctx.waitUntil("the game's page closed", timeout: 5) { RaccoonGameWebView.live == nil }
      try await ctx.clickRow(d, w, id)
      let before = (defaults.integer(forKey: RaccoonGame.bestKey), defaults.bool(forKey: RaccoonGame.soundKey))
      app.actions.editWorkspace(workspace, isPrivate: true)
      ctx.onCleanup { if workspace.isPrivate { app.actions.editWorkspace(workspace, isPrivate: false) } }
      ctx.expect(app.runtime.isPrivate(tab), "the page is private")
      // Turning private makes the page's browser again: let it settle before the error goes on it.
      _ = try await ctx.readyBrowser(d, w, id)
      await ctx.sleep(1)
      tab.liveState.loadState = .loaded(offline)
      let secret = try await RaccoonE2E.open(ctx, w)
      ctx.expect(await RaccoonE2E.js(secret, "String(window.__dew.best) + ',' + String(window.__dew.sound) + ',' + String(window.__dew.tabs)") == "0,false,undefined",
                 "a private page's game doesn't see the kept best or sound, or any page's name")
      ctx.expect(await RaccoonE2E.js(secret, "const r = window.webkit.messageHandlers.raccoon; r.postMessage({ best: \(before.0 + 5000) }); r.postMessage({ sound: \(!before.1) }); 'sent'") == "sent",
                 "the private game's messages were sent")
      await ctx.sleep(0.6)
      ctx.expect(defaults.integer(forKey: RaccoonGame.bestKey) == before.0 && defaults.bool(forKey: RaccoonGame.soundKey) == before.1,
                 "a private page's game keeps nothing")

      // ⌘T, a reserved browser key, still works while the game has the keyboard (last: it leaves the page).
      try await ctx.waitUntil("the private game has the keyboard", timeout: 5) { RaccoonE2E.hasKeyboard(w, secret) }
      let gameID = d.e2eActiveTabID()
      await E2EInput.press("t", modifiers: .command, in: w)
      try await ctx.waitUntil("⌘T opened a new page", timeout: 5) {
        app.commandSystem?.env.modals.modal != nil || d.e2eActiveTabID() != gameID
      }
    }

    s.test("error card: the light on the sidebar finds a raccoon out at a row; when the page that offered Find the Raccoon loads again (the internet is back), the game closes and that page shows",
           timeout: 300, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let f = try ctx.unwrap(ctx.fixtures, "fixtures")
      let origin = try ctx.unwrap(f.comebackOrigin, "comeback origin")
      await f.setComeback(up: false)
      ctx.onCleanup { await f.setComeback(up: false); RaccoonE2E.closeModal(app) }
      let tree = try await ctx.workspace(d, "Raccoon retry", tree: [("page", [])], urls: [try ctx.fixture("/nav/a.html")])
      let id = tree["page"]
      try await ctx.clickRow(d, w, id)
      _ = try await ctx.readyBrowser(d, w, id)
      let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "page tab")
      let workspace = try ctx.unwrap(tab.workspace, "the page's workspace")
      ctx.onCleanup { await RaccoonE2E.closeGamePages(d, workspace) }
      let browser = try ctx.unwrap(app.runtime.browser(for: tab), "the page's browser")
      // A real failed load (the engine's error, so the card's timed retries run), then its first retry (1 s) failing too:
      // the next is 5 s later.
      app.runtime.navigate(tab, to: origin.appending(path: "nav/b.html"))
      try await ctx.waitUntil("the load failed (server down)", timeout: 15) { tab.liveState.loadState.error?.code == -102 }
      let failures = browser.state.loadFailureCount
      try await ctx.waitUntil("the first retry failed", timeout: 6) { browser.state.loadFailureCount > failures }
      let failed = try ctx.unwrap(tab.liveState.loadState.error?.failedURL, "the failed address")
      // As offline: the same failed load, as no internet (a test machine can't take its own network away). The engine's
      // report of the failed retry can land just after: put −106 back until the card offers the game.
      for _ in 0..<5 {
        tab.liveState.loadState = .loaded(LoadError(code: -106, description: "ERR_INTERNET_DISCONNECTED", failedURL: failed))
        var offered = false
        for _ in 0..<20 {
          if tab.liveState.loadState.error?.code != -106 { break }
          if E2EViewFrames.frame(RaccoonE2E.play, in: w) != nil { offered = true; break }
          await ctx.sleep(0.1)
        }
        if offered, tab.liveState.loadState.error?.code == -106 { break }
        await ctx.sleep(0.3)
      }
      let web = try await RaccoonE2E.open(ctx, w)
      let gamePage = try ctx.unwrap(RaccoonE2E.gamePage(workspace), "the game's page")
      ctx.expect(gamePage.liveState.raccoonOfferedBy == tab.id && workspace.primaryTab === gamePage, "the game knows the page that offered it")
      await ctx.sleep(1.5)
      ctx.expect(RaccoonE2E.gamePage(workspace) != nil && tab.liveState.loadState.error != nil, "while that page can't load, the game stays")

      // The light works over the sidebar: held on the raccoon that is out at the page's row, it finds it (the game
      // counts it and the tab is never taken). Not with Reduce Motion or animations off: no raccoon runs then.
      if !Motion.reduceMotion && Motion.animationsAllowed {
        try await ctx.waitUntil("the game took the keyboard", timeout: 5) { RaccoonE2E.hasKeyboard(w, web) }
        await E2EInput.press(.space, in: w)
        try await ctx.waitUntil("Space started the game", timeout: 3) { await RaccoonE2E.state(web, "mode") == "play" }
        await E2EInput.press(.upArrow, in: w, hold: 1.2)   // the game's own light out of the thief's way
        try await ctx.waitUntil("a raccoon is out at the page's row", timeout: 60) { (app.raccoonLayer?.runnerCount ?? 0) > 0 }
        app.raccoonLayer?.e2eLightOn = tab.id
        try await ctx.waitUntil("the light on the sidebar found it", timeout: 5) { await RaccoonE2E.state(web, "caught") == "1" }
        ctx.capture(w, "raccoon-found-at-sidebar")
        await ctx.sleep(1)
        let tabsLeft = await RaccoonE2E.state(web, "tabs")
        ctx.expect(!tab.liveState.takenByRaccoon && (app.raccoonLayer?.runnerCount ?? 0) == 0 && tabsLeft == "1",
                   "the tab was never taken, and the raccoon is gone from the sidebar")
        app.raccoonLayer?.e2eLightOn = nil
      }
      let up = await f.setComeback(up: true)
      ctx.expect(up, "the server is back")
      // The page retries behind the game (it counts as shown while its game is), loads, and the game goes. Its retries
      // come 1 s, 5 s, 30 s and 60 s apart, so this can take over a minute.
      try await ctx.waitUntil("the page loaded again, the game closed and the page shows", timeout: 150) {
        tab.liveState.loadState == .loaded(nil) && tab.title == "Nav B" && RaccoonE2E.gamePage(workspace) == nil
          && workspace.primaryTab === tab && RaccoonGameWebView.live == nil
      }
      ctx.expect(!RaccoonE2E.keyboardInsideGame(w) && !tab.liveState.takenByRaccoon, "the keyboard isn't left on the game, and the page's row is its own")
      // A real Dew shortcut works again: ⌘L opens the address bar over the page.
      await E2EInput.press("l", modifiers: .command, in: w)
      try await ctx.waitUntil("⌘L opened the address bar", timeout: 5) { app.commandSystem?.env.modals.modal != nil }
    }


    s.test("error card: Find the Raccoon plays only for rows the sidebar shows: with more pages than fit, scrolled, its tabs are rows on screen, and still are after another workspace and back",
           timeout: 120, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      // Forty pages with names of their own (more than the sidebar shows), the list scrolled to its end.
      let names = (1...40).map { String(format: "p%02d", $0) }
      let tree = try await ctx.workspace(d, "Raccoon many", tree: names.map { ($0, []) })
      let pages = try names.map { name in try ctx.unwrap(UUID(uuidString: tree[name]).flatMap { app.library.tab(withID: $0) }, name) }
      for (page, name) in zip(pages, names) { app.actions.renameTab(page, as: "Page \(name)") }
      let workspace = try ctx.unwrap(pages[0].workspace, "the workspace")
      ctx.onCleanup { await RaccoonE2E.closeGamePages(d, workspace) }
      var found: NSTableView?
      try await ctx.waitUntil("the sidebar's list, with the first page's row", timeout: 5) {
        var view = UIAnchors.tagged("tabRow.row.\(pages[0].id.uuidString)", in: w)?.view
        while let v = view, !(v is NSTableView) { view = v.superview }
        found = view as? NSTableView
        return found != nil
      }
      let table = try ctx.unwrap(found, "the sidebar's list")
      table.scrollRowToVisible(table.numberOfRows - 1)
      await ctx.sleep(0.6)
      let onScreen = { pages.filter { UIAnchors.visibleFrame("tabRow.row.\($0.id.uuidString)", in: w) != nil } }
      let shownAtFirst = onScreen()
      try ctx.require(shownAtFirst.count >= 5 && shownAtFirst.count < pages.count, "some of the pages' rows are on screen, not all",
                      "\(shownAtFirst.count) of \(pages.count)")
      // What a game plays for: every tab named after a page whose row is on screen now, and the game told so.
      @MainActor func checkTabs(_ web: LockedWebView, _ when: String) async throws {
        try await ctx.waitUntil("the game drew (\(when))", timeout: 10) {
          await RaccoonE2E.js(web, "String(typeof window.__raccoonState === 'function' && typeof window.__dew === 'object')") == "true"
        }
        let dealt = await RaccoonE2E.js(web, "String(window.__dew.rows) + ' ' + Array.from(window.__dew.tabs || []).join(',')") ?? "nil"
        await ctx.sleep(1.2)   // the sidebar at rest, the game told its rows
        let shown = Set(onScreen().compactMap { $0.overriddenTitle })
        let tabs = dealt.split(separator: " ", maxSplits: 1).last.map { $0.split(separator: ",").map(String.init) } ?? []
        ctx.expect(dealt.hasPrefix("true ") && tabs.count == RaccoonGame.tabCount && tabs.allSatisfy { shown.contains($0) },
                   "\(when): the game's five tabs are rows the sidebar shows (\(dealt); \(shown.count) rows on screen)")
        ctx.expect(app.raccoonLayer?.rowsOnScreenNow() == (1 << RaccoonGame.tabCount) - 1 && app.raccoonLayer?.isDark == true,
                   "\(when): each of them is on screen for the raccoons, and the window is dimmed (mask \(app.raccoonLayer?.rowsOnScreenNow() ?? -1))")
      }
      _ = app.actions.createTab(in: workspace, url: DewPage.findTheRaccoon.url, switchToTab: true)
      var first: LockedWebView?
      try await ctx.waitUntil("the game", timeout: 10) { first = RaccoonGameWebView.live; return first != nil }
      try await checkTabs(try ctx.unwrap(first, "the game"), "first open")
      // Away to another workspace and back: a new game, dealt again. The sidebar brings the workspace's rows back a moment
      // after the page area, and scrolls: the tabs are dealt from the list at rest, never from one on its way.
      let elsewhere = try await ctx.workspace(d, "Raccoon elsewhere", tree: [("x", [])])
      let away = try ctx.unwrap(app.library.workspaces.first { $0.tabs.contains { $0.id.uuidString == elsewhere["x"] } }, "the other workspace")
      if app.currentWorkspace !== away { app.actions.goToWorkspace(away) }
      try await ctx.waitUntil("away: no game", timeout: 5) { app.currentWorkspace === away && RaccoonGameWebView.live == nil }
      await ctx.sleep(0.5)
      app.actions.goToWorkspace(workspace)
      var second: LockedWebView?
      try await ctx.waitUntil("back: a game again", timeout: 10) { second = RaccoonGameWebView.live; return second != nil }
      try await checkTabs(try ctx.unwrap(second, "the game, back"), "back from another workspace")
    }

    s.test("error card: a side page with no internet offers Find the Raccoon (not below 240 pt) and Play opens it in Main; the game's page in the side pane only offers it",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let panel = app.rightPanel
      let (wasType, wasShowing, wasWidth) = (panel.sideViewType, panel.showing, panel.savedWidth)
      let ids = try await ctx.workspace(d, "Raccoon side", tree: [("main", [])], urls: [try ctx.fixture("/nav/a.html")])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ids.ws }, "workspace")
      await d.e2eSelectWorkspace(id: ids.ws)
      let mainID = try ctx.unwrap(ids["main"], "main page")
      _ = try await ctx.readyBrowser(d, w, mainID)
      let mainTab = try ctx.unwrap(UUID(uuidString: mainID).flatMap { app.library.tab(withID: $0) }, "main tab")
      let side = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/nav/c.html"), switchToTab: true,
                                                      displayInSideView: true), "side page")
      ctx.onCleanup {
        RaccoonE2E.closeModal(app)
        side.liveState.loadState = .loaded(nil)
        await RaccoonE2E.closeGamePages(d, workspace)
        workspace.liveState.focusedOn = .primary
        panel.width = wasWidth
        if panel.isShowingOrOpening { app.toggleSplitScreen() }
        panel.sideViewType = wasType
        if wasShowing { panel.showing = true }
      }
      try await ctx.waitUntil("the split screen shows the side page", timeout: 10) {
        panel.showing && d.e2eBrowser(tabID: side.id.uuidString)?.view.window === w
      }
      let browser = try ctx.unwrap(d.e2eBrowser(tabID: side.id.uuidString), "the side page's browser")
      // Loaded first: a load that ends later would take the error (and the card) away.
      try await ctx.waitUntil("the side page loaded", timeout: 20) { !browser.state.isLoading && browser.state.url != nil }
      ctx.expect(app.commandSystem?.env.modals.modal == nil, "nothing over the window")
      side.liveState.loadState = .loaded(LoadError(code: -106, description: "ERR_INTERNET_DISCONNECTED", failedURL: nil))
      let play = RaccoonE2E.play

      // The narrowest side pane (200 pt) is below the card's 240: it offers no game there.
      panel.width = 200
      try await ctx.waitUntil("the card in a 200 pt side pane", timeout: 5) {
        (E2EViewFrames.frame("content.errorPage", in: w)?.width ?? 999) < 240
      }
      await ctx.sleep(0.5)
      ctx.expect(E2EViewFrames.frame(play, in: w) == nil, "no game below 240 pt")
      await ctx.sleep(0.8)  // the card springs in
      ctx.capture(w, "raccoon-side-card-narrow")

      panel.width = 300
      _ = try await ctx.visibleControl(play, in: w, "Play in the side card", timeout: 5)
      await ctx.sleep(0.8)  // the pane widens and the card springs in
      let card = try ctx.unwrap(E2EViewFrames.frame(play, in: w), "Play in the side card")
      let tryAgain = try ctx.unwrap(E2EViewFrames.frame("content.errorPage.action", in: w), "Try Again in the side card")
      let whole = try ctx.unwrap(E2EViewFrames.frame("content.errorPage", in: w), "the side card")
      ctx.expect(whole.contains(card) && whole.contains(tryAgain) && !card.intersects(tryAgain), "both buttons fit in the compact card (\(whole.size))")
      ctx.capture(w, "raccoon-side-card")

      // Play on the side card, by mouse: the game opens on its own page in Main, with the keyboard. Nothing plays in the
      // side pane, and its page stays there with its card.
      let web = try await RaccoonE2E.open(ctx, w)
      let offered = try ctx.unwrap(RaccoonE2E.gamePage(workspace), "the game's page")
      try await ctx.waitUntil("the game is Main's page, with the keyboard, and Main is the focused pane", timeout: 5) {
        workspace.primaryTab === offered && !offered.displayInSideView && RaccoonE2E.hasKeyboard(w, web)
          && workspace.liveState.focusedOn == .primary
      }
      await ctx.sleep(1)
      ctx.capture(w, "raccoon-side-play-opens-main")
      ctx.expect(workspace.secondaryTab === side && side.displayInSideView && side.liveState.loadState.error?.code == -106 && panel.showing,
                 "the side page stays in the side pane, with its card")
      ctx.expect(workspace.tabs.contains { $0 === mainTab } && !mainTab.displayInSideView && mainTab.liveState.loadState.error == nil,
                 "the page that was in Main is still in Main's list, untouched")
      let board = try ctx.unwrap(E2EViewFrames.frame("content.raccoonGame", in: w), "the game's frame")
      let sideCard = try ctx.unwrap(E2EViewFrames.frame("content.errorPage", in: w), "the side card")
      ctx.expect(board.width > sideCard.width && !board.intersects(sideCard), "the game is in the main area, not the side pane (\(board) vs \(sideCard))")
      await E2EInput.press(.space, in: w)
      try await ctx.waitUntil("Space started the game", timeout: 3) { await RaccoonE2E.state(web, "mode") == "play" }
      // ⌘L over the game, closed: the keyboard comes back to the game; Space resumes it.
      let env = try ctx.unwrap(app.commandSystem?.env, "commands")
      await E2EInput.press("l", modifiers: .command, in: w)
      try await ctx.waitUntil("⌘L opened the address bar over the game", timeout: 5) { env.modals.modal != nil }
      RaccoonE2E.closeModal(app)
      try await ctx.waitUntil("the game has the keyboard back", timeout: 5) { env.modals.modal == nil && RaccoonE2E.hasKeyboard(w, web) }
      ctx.expect(await RaccoonE2E.state(web, "mode") == "paused", "the address bar paused the game")
      await E2EInput.press(.space, in: w)
      try await ctx.waitUntil("Space resumed the game (not Lazy Search)", timeout: 3) {
        await RaccoonE2E.state(web, "mode") == "play" && env.modals.modal == nil
      }

      // The side card's Try Again loads its page (the fixture is up): the card goes, the game goes on in Main.
      try await E2EWindowHelpers.click(ctx, "content.errorPage.action", in: w)
      try await ctx.waitUntil("Try Again loaded the side page", timeout: 15) {
        side.liveState.loadState == .loaded(nil) && E2EViewFrames.frame("content.errorPage", in: w) == nil
      }
      // That was the page that offered the game: with it loaded (the internet is back) the game closes by itself.
      try await ctx.waitUntil("the game closed when the page that offered it loaded", timeout: 5) {
        RaccoonGameWebView.live == nil && RaccoonE2E.gamePage(workspace) == nil
      }
      ctx.expect(workspace.secondaryTab === side && workspace.primaryTab === mainTab, "the side page is in its pane, and Main shows its own page again")

      // The game opened without a page that offered it, then its page sent to the side pane (⇧→): no game there, only the
      // offer; its button brings it back to Main.
      app.playFindTheRaccoon()
      var opened: LockedWebView?
      try await ctx.waitUntil("the game opened again", timeout: 10) { opened = RaccoonGameWebView.live; return opened != nil }
      let gamePage = try ctx.unwrap(RaccoonE2E.gamePage(workspace), "the game's page, opened by itself")
      ctx.expect(gamePage.liveState.raccoonOfferedBy == nil, "no page offered this game")
      app.actions.toggleTabInSideView(gamePage)
      app.refreshDisplayedTabs(immediately: true)
      try await ctx.waitUntil("in the side pane the game's page only offers the game", timeout: 5) {
        RaccoonGameWebView.live == nil && E2EViewFrames.frame("content.raccoonGame.offer", in: w) != nil
          && E2EViewFrames.frame(play, in: w) != nil
      }
      ctx.expect(gamePage.displayInSideView && !RaccoonE2E.keyboardInsideGame(w), "no game, and no keyboard on one, in the side pane")
      let sideOffer = try ctx.unwrap(E2EViewFrames.frame("content.raccoonGame.offer", in: w), "the offer")
      let offerButton = try ctx.unwrap(E2EViewFrames.frame(play, in: w), "the offer's button")
      ctx.expect(sideOffer.contains(offerButton), "the offer's button fits in the side pane (\(offerButton) in \(sideOffer))")
      await ctx.sleep(0.5)
      ctx.capture(w, "raccoon-side-offer")
      let again = try await RaccoonE2E.open(ctx, w)
      try await ctx.waitUntil("the offer's button brought the game back to Main, with the keyboard", timeout: 5) {
        workspace.primaryTab === gamePage && !gamePage.displayInSideView && RaccoonE2E.hasKeyboard(w, again)
      }
      ctx.expect(workspace.tabs.filter { $0.dewPage == .findTheRaccoon }.count == 1, "still one game page")
    }

    s.test("error card: at 240×200 pt, the smallest card that offers Find the Raccoon, the text and both buttons fit",
           timeout: 60, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tree = try await ctx.workspace(d, "Raccoon small", tree: [("page", [])], urls: [try ctx.fixture("/nav/a.html")])
      let id = tree["page"]
      try await ctx.clickRow(d, w, id)
      _ = try await ctx.readyBrowser(d, w, id)
      let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "page tab")
      @MainActor func card(_ size: CGSize) async throws -> NSWindow {
        let small = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        small.isReleasedWhenClosed = false
        ctx.env.registerOwnWindow(small)
        ctx.onCleanup { small.orderOut(nil) }
        // The card alone at `size` (the app's `ErrorPage`).
        small.contentView = RaccoonE2E.smallCard(app: app, tab: tab, error: LoadError(code: -106, description: "ERR_INTERNET_DISCONNECTED", failedURL: nil),
                                                 size: size)
        small.orderFront(nil)
        try await ctx.waitUntil("the card", timeout: 5) { E2EViewFrames.frame("content.errorPage.action", in: small) != nil }
        await ctx.sleep(0.8)  // the card springs in
        return small
      }
      let small = try await card(CGSize(width: 240, height: 200))
      let bounds = NSRect(x: 0, y: 0, width: 240, height: 200)
      let play = try ctx.unwrap(E2EViewFrames.frame(RaccoonE2E.play, in: small), "Play at 240×200")
      let action = try ctx.unwrap(E2EViewFrames.frame("content.errorPage.action", in: small), "Try Again at 240×200")
      ctx.expect(bounds.contains(play) && bounds.contains(action) && !play.intersects(action),
                 "both buttons inside 240×200 and apart (Play \(play), Try Again \(action))")
      ctx.capture(small, "raccoon-card-240x200")
      small.orderOut(nil)
      let smaller = try await card(CGSize(width: 239, height: 200))
      ctx.expect(E2EViewFrames.frame(RaccoonE2E.play, in: smaller) == nil, "no game at 239 pt")
      smaller.orderOut(nil)
    }

    s.test("error card: a mini-window with no internet offers Find the Raccoon; Play brings its page back to the main window and opens the game over it there; when that page loads again, the game closes and the page shows in Main; a favorite's mini-window too",
           timeout: 420, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let f = try ctx.unwrap(ctx.fixtures, "fixtures")
      let origin = try ctx.unwrap(f.comebackOrigin, "comeback origin")
      await f.setComeback(up: false)
      ctx.onCleanup { await f.setComeback(up: false); RaccoonE2E.closeModal(app) }
      let tree = try await ctx.workspace(d, "Raccoon mini", tree: [("page", [])], urls: [try ctx.fixture("/nav/a.html")])
      let id = tree["page"]
      try await ctx.clickRow(d, w, id)
      _ = try await ctx.readyBrowser(d, w, id)
      let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "page tab")
      let workspace = try ctx.unwrap(tab.workspace, "the page's workspace")
      ctx.onCleanup { await RaccoonE2E.closeGamePages(d, workspace) }
      await d.e2eOpenMiniWindow(tabID: id)
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: id) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: id), "mini-window")
      ctx.env.registerOwnWindow(mini)
      ctx.onCleanup {
        tab.liveState.loadState = .loaded(nil)
        if tab.liveState.miniWindowID != nil { app.effects.returnFromMiniWindow(tab) }
      }
      mini.makeKeyAndOrderFront(nil)
      // A real failed load (the engine's error, so the card's retries run), shown as no internet (a test machine can't
      // take its own network away). The engine's report of a failed retry can land just after: −106 goes back until the
      // card offers the game.
      app.runtime.navigate(tab, to: origin.appending(path: "nav/b.html"))
      try await ctx.waitUntil("the load failed (server down)", timeout: 15) { tab.liveState.loadState.error?.code == -102 }
      let failed = try ctx.unwrap(tab.liveState.loadState.error?.failedURL, "the failed address")
      for _ in 0..<5 {
        tab.liveState.loadState = .loaded(LoadError(code: -106, description: "ERR_INTERNET_DISCONNECTED", failedURL: failed))
        var offered = false
        for _ in 0..<20 {
          if tab.liveState.loadState.error?.code != -106 { break }
          if E2EViewFrames.frame(RaccoonE2E.play, in: mini) != nil { offered = true; break }
          await ctx.sleep(0.1)
        }
        if offered, tab.liveState.loadState.error?.code == -106 { break }
        await ctx.sleep(0.3)
      }
      let card = try ctx.unwrap(E2EViewFrames.frame("content.errorPage", in: mini), "Dew's card in the mini-window")
      let play = try ctx.unwrap(E2EViewFrames.frame(RaccoonE2E.play, in: mini), "Play on the mini-window's card")
      ctx.expect(card.contains(play), "Play fits in the mini-window's card (\(card.size))")
      await ctx.sleep(0.8)  // the card springs in
      ctx.capture(mini, "mini-window-raccoon-card")

      // Play, by mouse: the mini-window closes, its page is Main's again, and the game opens over it there.
      let web = try await RaccoonE2E.open(ctx, mini)
      let gamePage = try ctx.unwrap(RaccoonE2E.gamePage(workspace), "the game's page")
      try await ctx.waitUntil("the page is back in the main window, the game over it in Main", timeout: 5) {
        tab.liveState.miniWindowID == nil && d.e2eMiniWindow(tabID: id) == nil && workspace.primaryTab === gamePage
          && gamePage.liveState.raccoonOfferedBy == tab.id && web.window === w
      }
      await ctx.sleep(1)
      ctx.capture(w, "mini-window-raccoon-played-in-main")

      // The internet is back: the page retries behind the game (1 s, 5 s, 30 s and 60 s apart), loads, and the game
      // closes on it, in Main.
      let up = await f.setComeback(up: true)
      ctx.expect(up, "the server is back")
      try await ctx.waitUntil("the page loaded again, the game closed and the page shows in Main", timeout: 150) {
        tab.liveState.loadState == .loaded(nil) && tab.title == "Nav B" && RaccoonE2E.gamePage(workspace) == nil
          && workspace.primaryTab === tab && RaccoonGameWebView.live == nil && tab.liveState.miniWindowID == nil
      }
      try await ctx.waitUntil("its page is in the main window", timeout: 3) { app.runtime.browser(for: tab)?.view.window === w }

      // A favorite (in no workspace) in a mini-window: Play brings it back to the window in front, the game opens over it
      // there, and the game ending lands on the favorite.
      await f.setComeback(up: false)
      let favorites = Set(app.library.allFavorites.map(\.id))
      ctx.onCleanup { UISuites.removeFavorites(app, except: favorites) }
      let fav = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/nav/c.html"), switchToTab: true), "a page to pin")
      try await ctx.waitUntil("the page to pin loaded", timeout: 15) {
        app.runtime.browser(for: fav).map { !$0.state.isLoading && $0.state.url != nil } ?? false
      }
      try ctx.require(app.actions.makeFavorite(fav), "made a favorite")
      ctx.expect(fav.workspace == nil, "a favorite is in no workspace")
      app.effects.openMiniWindows(for: [fav])
      try await ctx.waitUntil("the favorite's mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: fav.id.uuidString) != nil }
      let favMini = try ctx.unwrap(d.e2eMiniWindow(tabID: fav.id.uuidString), "the favorite's mini-window")
      ctx.env.registerOwnWindow(favMini)
      ctx.onCleanup {
        fav.liveState.loadState = .loaded(nil)
        if fav.liveState.miniWindowID != nil { app.effects.returnFromMiniWindow(fav) }
      }
      favMini.makeKeyAndOrderFront(nil)
      app.runtime.navigate(fav, to: origin.appending(path: "nav/b.html"))
      try await ctx.waitUntil("the favorite's load failed (server down)", timeout: 15) { fav.liveState.loadState.error?.code == -102 }
      let favFailed = try ctx.unwrap(fav.liveState.loadState.error?.failedURL, "the favorite's failed address")
      for _ in 0..<5 {
        fav.liveState.loadState = .loaded(LoadError(code: -106, description: "ERR_INTERNET_DISCONNECTED", failedURL: favFailed))
        var offered = false
        for _ in 0..<20 {
          if fav.liveState.loadState.error?.code != -106 { break }
          if E2EViewFrames.frame(RaccoonE2E.play, in: favMini) != nil { offered = true; break }
          await ctx.sleep(0.1)
        }
        if offered, fav.liveState.loadState.error?.code == -106 { break }
        await ctx.sleep(0.3)
      }
      let favWeb = try await RaccoonE2E.open(ctx, favMini)
      try await ctx.waitUntil("the favorite is back in the main window, the game over it in Main", timeout: 5) {
        guard let game = app.currentWorkspace?.primaryTab else { return false }
        return fav.liveState.miniWindowID == nil && d.e2eMiniWindow(tabID: fav.id.uuidString) == nil
          && game.dewPage == .findTheRaccoon && game.liveState.raccoonOfferedBy == fav.id && favWeb.window === w
      }
      let favUp = await f.setComeback(up: true)
      ctx.expect(favUp, "the server is back")
      try await ctx.waitUntil("the favorite loaded again, the game closed and the favorite shows in Main", timeout: 150) {
        fav.liveState.loadState == .loaded(nil) && fav.title == "Nav B" && RaccoonGameWebView.live == nil
          && app.library.activeFavorite === fav && fav.liveState.miniWindowID == nil
      }
    }
  }
}

/// Find the Raccoon (the error card's button and the game's page), for the E2E above.
@MainActor
enum RaccoonE2E {
  static let play = RaccoonGame.playButtonID

  /// A script's result in the page's own world, as text (nil on an error).
  static func js(_ web: WKWebView, _ script: String) async -> String? {
    await withCheckedContinuation { done in
      web.evaluateJavaScript(script) { value, error in done.resume(returning: error == nil ? value.map { "\($0)" } : nil) }
    }
  }

  /// A field of `window.__raccoonState()` (a dotted path), as text.
  static func state(_ web: WKWebView, _ field: String) async -> String? { await js(web, "String(window.__raccoonState().\(field))") }

  static func game(_ web: WKWebView) async -> [String: Any]? {
    guard let json = await js(web, "JSON.stringify(window.__raccoonState())") else { return nil }
    return (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
  }

  /// The first responder is the game's web view or inside it.
  static func hasKeyboard(_ w: NSWindow, _ web: WKWebView) -> Bool {
    (w.firstResponder as? NSView).map { $0 === web || $0.isDescendant(of: web) } ?? false
  }

  /// The first responder is inside some game web view (one still in the window, or one taken out of it).
  static func keyboardInsideGame(_ w: NSWindow) -> Bool {
    guard let view = w.firstResponder as? NSView else { return false }
    return KeyboardFocusResolver.takesKeys(view)
  }

  /// The workspace's Find the Raccoon page, if it has one.
  static func gamePage(_ workspace: Workspace) -> BrowserTab? { workspace.tabs.first { $0.dewPage == .findTheRaccoon } }

  /// Closes the workspace's game pages (a test's cleanup).
  static func closeGamePages(_ d: any E2EShellDriving, _ workspace: Workspace) async {
    await d.e2eCloseTabs(ids: workspace.tabs.filter { $0.dewPage == .findTheRaccoon }.map(\.id.uuidString))
  }

  static func closeModal(_ app: AppState) {
    if let modals = app.commandSystem?.env.modals, modals.modal != nil { modals.clickOut(keyboardShortcut: true) }
  }

  /// Clicks Play and waits for the game's page to draw.
  static func open(_ ctx: E2EContext, _ w: NSWindow) async throws -> LockedWebView {
    // The card springs in from a dot: click Play once it has its size.
    var last = NSRect.zero
    try await ctx.waitUntil("Play settled", timeout: 5) {
      let frame = E2EViewFrames.frame(play, in: w) ?? .zero
      defer { last = frame }
      return frame.width > 60 && frame == last
    }
    try await E2EWindowHelpers.click(ctx, play, in: w)
    var found: LockedWebView?
    try await ctx.waitUntil("the game's web view", timeout: 10) { found = RaccoonGameWebView.live; return found != nil }
    let web = try ctx.unwrap(found, "the game")
    try await ctx.waitUntil("the game drew", timeout: 10) {
      await js(web, "String(!!document.querySelector('canvas') && typeof window.__raccoonState === 'function' && typeof window.__dew === 'object')") == "true"
    }
    return web
  }

  /// Clicks a raccoon on the board that can be caught (a real click on its sprite is an instant catch), until `caught`
  /// goes up by one. Returns the new count.
  static func catchOne(_ ctx: E2EContext, _ web: WKWebView, in w: NSWindow) async throws -> Int {
    let start = Int(await state(web, "caught") ?? "") ?? -1
    for _ in 0..<40 {
      // Paused (it lost the keyboard, e.g. to ⌘L's address bar): a click on the board resumes it.
      if await state(web, "mode") == "paused" {
        await E2EInput.click(at: web.convert(NSPoint(x: web.bounds.midX, y: web.bounds.midY), to: nil), in: w)
        await ctx.sleep(0.3)
        continue
      }
      if let g = await game(web), let box = g["view"] as? [String: Any], let raccoons = g["raccoons"] as? [[String: Any]],
         let r = raccoons.first(where: { ($0["onBoard"] as? Bool) == true && ($0["catchable"] as? Bool) == true }),
         let left = box["left"] as? Double, let top = box["top"] as? Double, let scale = box["scale"] as? Double,
         let x = r["x"] as? Double, let y = r["y"] as? Double {
        let point = web.convert(NSPoint(x: left + x * scale, y: top + y * scale), to: nil)
        await E2EInput.click(at: point, in: w)
        for _ in 0..<5 {
          let now = Int(await state(web, "caught") ?? "") ?? -1
          if now > start { return now }
          await ctx.sleep(0.1)
        }
      }
      // A miss dims the beam 0.4 s: let it pass before the next try.
      await ctx.sleep(0.45)
    }
    return Int(await state(web, "caught") ?? "") ?? -1
  }
}

#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

extension RaccoonE2E {
  /// The error card alone at `size`, for "at 240×200 pt, the smallest card that offers Find the Raccoon"
  /// (UIErrorCardTests.swift): the app's `ErrorPage`, with no band over it.
  static func smallCard(app: AppState, tab: BrowserTab, error: LoadError, size: CGSize) -> NSView {
    let card = ErrorPage(app: app, tab: tab, error: error)
    card.frame = NSRect(origin: .zero, size: size)
    card.autoresizingMask = [.width, .height]
    return card
  }
}
