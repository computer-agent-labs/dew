#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A video the person clicked gets the plain keys, as a page's field does: Space and ↑ ↓ (play / pause, volume) as in
/// Chrome and Safari, and a player's own letters: a `<video controls>` and a player like YouTube's (a focusable box
/// holding the video, with its own key handler). Before, Dew took them first: Space opened Lazy Search, ↓ ↑ went to the
/// next and previous page and D marked the page done, while ← → (no plain key of Dew's) reached the video. Only once the person clicked in that page (a player YouTube focuses as it loads doesn't take them),
/// and an Esc, or a click off the video, gives them back; in the video's full screen Esc only ends the full screen. Real key
/// presses into the page, so the app is in front.
extension UISuites {
  func addVideoKeysTests(_ s: E2ESuite) {
    let req: Set<E2ERequirement> = [.shellDriver, .commandDriver, .foreground, .fixtures, .realEngine]
    /// A Space Dew took (on main: Lazy Search over the video) doesn't stay up for the next test.
    @MainActor func closeLazySearchAfter(_ ctx: E2EContext) {
      ctx.onCleanup { E2ECommandDriver.system?.env.modals.dismiss() }
    }

    s.test("video keys: a clicked video or player gets Space, ↑ ↓ and the other plain keys; off it they're Dew's", timeout: 120, requires: req) { ctx in
      let (d, w) = try await ctx.shell()
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      closeLazySearchAfter(ctx)
      let t = try await ctx.workspace(d, "VideoKeys", tree: [("video", []), ("next", [])],
                                      urls: [try ctx.fixture("/focus/video-keys.html"), try ctx.fixture("/tab", ["n": "next"])])
      try await ctx.clickRow(d, w, t["video"])
      let br = try await ctx.readyBrowser(d, w, t["video"])
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let saved = app.preferences.enableAutoHideTopBar
      app.preferences.enableAutoHideTopBar = false  // the top bar's focus slot in the captures
      ctx.onCleanup { app.preferences.enableAutoHideTopBar = saved }
      let tab = try ctx.unwrap(UUID(uuidString: t["video"]).flatMap { app.library.tab(withID: $0) }, "the video's tab")
      // The player holds far more nodes after its video than Dew looks through (YouTube's menus and overlays): found only
      // when the search goes in document order.
      let playerNodes = try await ctx.js(br, "document.getElementById('player').getElementsByTagName('*').length")
      ctx.expect((playerNodes.double ?? 0) > 4000, "the player holds more nodes after its video than the search's budget", "\(playerNodes.brief())")
      @MainActor func state() async throws -> JSONValue { try await ctx.js(br, "window.__state()") }
      @MainActor func clickAt(_ id: String) async throws {
        // Near the video's top left: not on the controls' bar or the play button over its middle.
        try await clickInPage(ctx, br, w, point: """
          (function(){ var r = document.getElementById('\(id)').getBoundingClientRect(); return {x: r.left + 24, y: r.top + 24}; })()
          """)
      }
      @MainActor func stillOnVideoPage(_ what: String) {
        ctx.expect(!c.e2eIsCommandBarOpen, "\(what): Lazy Search didn't open")
        ctx.expectEqual(d.e2eActiveTabID(), t["video"], "\(what): still on the video's page")
      }

      for (target, label, paused, volume) in [("native", "a <video controls>", "nativePaused", "nativeVolume"),
                                              ("player", "a player holding its video", "innerPaused", "innerVolume")] {
        try await ctx.step("\(label): clicked, then Space ↓ ↑ D pressed for real") {
          try await clickAt(target)
          let focused = target == "native" ? "native" : "player"
          try await ctx.waitForJS(br, "document.activeElement && document.activeElement.id === '\(focused)'", timeout: 4)
          // The focus reaching the app (the renderer says so after the click).
          _ = await ctx.poll(timeout: 1.0) { tab.liveState.videoHasKeys }
          // "Currently on a video" in the title pill, the typing look on the card (captured before any key: on main
          // neither shows).
          try await self.windowAtRest(ctx, "\(label): the window settled before its capture", in: w)
          ctx.capture(w, "video-keys-\(target)-clicked")
          ctx.expect(tab.liveState.videoHasKeys, "\(label): the page shows the video has the keys")
          _ = try await ctx.js(br, "(window.__keys = [], true)")
          let before = try await state()

          await E2EInput.press(.space, in: w)
          try await ctx.waitForJS(br, "window.__keys.indexOf(' ') >= 0", timeout: 3)
          _ = await ctx.poll(timeout: 0.3) { c.e2eIsCommandBarOpen || d.e2eActiveTabID() != t["video"] }
          let afterSpace = try await state()
          ctx.expect(afterSpace[paused].bool != before[paused].bool, "\(label): Space played / paused the video",
                     "before \(before.brief()), after \(afterSpace.brief())")
          stillOnVideoPage("\(label), Space")

          await E2EInput.press(.downArrow, in: w)
          try await ctx.waitForJS(br, "window.__keys.indexOf('ArrowDown') >= 0", timeout: 3)
          _ = await ctx.poll(timeout: 0.3) { c.e2eIsCommandBarOpen || d.e2eActiveTabID() != t["video"] }
          let afterDown = try await state()
          stillOnVideoPage("\(label), ↓")

          await E2EInput.press(.upArrow, in: w)
          try await ctx.waitForJS(br, "window.__keys.indexOf('ArrowUp') >= 0", timeout: 3)
          _ = await ctx.poll(timeout: 0.3) { c.e2eIsCommandBarOpen || d.e2eActiveTabID() != t["video"] }
          let afterUp = try await state()
          stillOnVideoPage("\(label), ↑")

          // Dew's D (Done) is the player's too while it has the keys: the page stays.
          await E2EInput.type("d", in: w)
          try await ctx.waitForJS(br, "window.__keys.indexOf('d') >= 0", timeout: 3)
          _ = await ctx.poll(timeout: 0.3) { c.e2eIsCommandBarOpen || d.e2eActiveTabID() != t["video"] }
          stillOnVideoPage("\(label), D")
          ctx.log("\(label): volume \(before[volume].double ?? -1) → ↓ \(afterDown[volume].double ?? -1) → ↑ \(afterUp[volume].double ?? -1)")
          if target == "player" {
            ctx.expect((afterDown[volume].double ?? 1) < (before[volume].double ?? 0), "the player's ↓ turned it down")
            ctx.expect((afterUp[volume].double ?? 0) > (afterDown[volume].double ?? 1), "the player's ↑ turned it up")
          }
        }
      }

      // The player has the keys (the loop's last click). In its full screen Esc only ends the full screen: the video keeps
      // Space and ↑ ↓ after it.
      try await ctx.step("the player in full screen: Esc ends the full screen and it keeps Space") {
        ctx.onCleanup { _ = try? await ctx.js(br, "document.fullscreenElement && document.exitFullscreen(); true") }
        _ = try await ctx.js(br, "(document.getElementById('player').requestFullscreen(), 1)", userGesture: true)
        try await ctx.waitUntil("the page reports full screen", timeout: 5) { br.state.isFullscreen }
        try await ctx.waitUntil("the page in its video window", timeout: 5) { d.e2eHTMLFullscreenWindow(tabID: t["video"]).map { br.view.window === $0 } ?? false }
        let fw = try ctx.unwrap(d.e2eHTMLFullscreenWindow(tabID: t["video"]), "video window")
        await ctx.sleep(1.5)  // real time: macOS's move into full screen has no end the app can read here
        await E2EInput.press(.escape, in: fw)
        try await ctx.waitUntil("Esc ended the full screen", timeout: 8) { !br.state.isFullscreen && br.view.window === w }
        try await ctx.waitUntil("the page has the keyboard back", timeout: 5) { (w.firstResponder as? NSView)?.isDescendant(of: br.view) == true }
        try await self.windowAtRest(ctx, "the window settled after the full screen", in: w, timeout: 5)
        _ = try await ctx.js(br, "(window.__keys = [], true)")
        let before = try await state()
        ctx.log("after the full screen: focus \(before["active"].string ?? "-")")
        await E2EInput.press(.space, in: w)
        try await ctx.waitForJS(br, "window.__keys.indexOf(' ') >= 0", timeout: 3)
        _ = await ctx.poll(timeout: 0.3) { c.e2eIsCommandBarOpen || d.e2eActiveTabID() != t["video"] }
        let after = try await state()
        ctx.expect(after["innerPaused"].bool != before["innerPaused"].bool, "Space still plays / pauses the player",
                   "\(before.brief()) → \(after.brief())")
        stillOnVideoPage("after the full screen, Space")
      }

      // A control drawn over the player's video (its play button) keeps the keys: the page gets Space and ↑ ↓, as
      // YouTube's play button or progress bar does once clicked.
      try await ctx.step("the player's own button, clicked: Space still goes to the player") {
        try await clickInPage(ctx, br, w, "document.getElementById('playerbtn')")
        try await ctx.waitForJS(br, "document.activeElement && document.activeElement.id === 'playerbtn'", timeout: 4)
        _ = await ctx.poll(timeout: 0.6) { tab.liveState.videoHasKeys }
        ctx.expect(tab.liveState.videoHasKeys, "on the player's button: the video has the keys")
        _ = try await ctx.js(br, "(window.__keys = [], true)")
        let before = try await state()
        await E2EInput.press(.space, in: w)
        try await ctx.waitForJS(br, "window.__keys.indexOf(' ') >= 0", timeout: 3)
        _ = await ctx.poll(timeout: 0.3) { c.e2eIsCommandBarOpen || d.e2eActiveTabID() != t["video"] }
        let after = try await state()
        ctx.expect(after["innerPaused"].bool != before["innerPaused"].bool, "Space played / paused the player", "\(before.brief()) → \(after.brief())")
        stillOnVideoPage("the player's button, Space")
      }

      // The browser's own controls: their play button, clicked (a focus in the video's shadow root). Space pressed there
      // doesn't reach the page in this engine, so Dew keeps it, as before: Lazy Search.
      try await ctx.step("the <video controls>' own play button, clicked: Space stays Dew's (Lazy Search)") {
        try await clickInPage(ctx, br, w, point: """
          (function(){ var r = document.getElementById('native').getBoundingClientRect(); return {x: r.left + 20, y: r.bottom - 20}; })()
          """)
        _ = await ctx.poll(timeout: 0.8) { !tab.liveState.videoHasKeys }
        ctx.log("after the controls' play button: focus \((try? await state())?["active"].string ?? "-"), media focus \(br.state.isMediaFocused)")
        ctx.expect(!tab.liveState.videoHasKeys, "on the built-in controls: no \"Currently on a video\"")
        await E2EInput.press(.space, in: w)
        try await ctx.waitUntil("Space opened Lazy Search", timeout: 3) { c.e2eIsCommandBarOpen }
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("Esc closed it", timeout: 3) { !c.e2eIsCommandBarOpen }
        try await self.windowAtRest(ctx, "the window settled after Lazy Search closed", in: w)
      }

      // A reload keeps the same frame: the video clicked again reports its focus again.
      try await ctx.step("after ⌘R, the player clicked again has Space") {
        _ = try await ctx.js(br, "(window.__beforeReload = true)")
        await E2EInput.press("r", modifiers: .command, in: w)
        try await ctx.waitForJS(br, "!window.__beforeReload && window.__ready === true", timeout: 15)
        try await clickAt("player")
        try await ctx.waitForJS(br, "document.activeElement && document.activeElement.id === 'player'", timeout: 4)
        _ = await ctx.poll(timeout: 0.6) { tab.liveState.videoHasKeys }
        _ = try await ctx.js(br, "(window.__keys = [], true)")
        let before = try await state()
        await E2EInput.press(.space, in: w)
        try await ctx.waitForJS(br, "window.__keys.indexOf(' ') >= 0", timeout: 3)
        _ = await ctx.poll(timeout: 0.3) { c.e2eIsCommandBarOpen || d.e2eActiveTabID() != t["video"] }
        let after = try await state()
        ctx.expect(after["innerPaused"].bool != before["innerPaused"].bool, "after the reload, Space played / paused the player",
                   "\(before.brief()) → \(after.brief())")
        stillOnVideoPage("after the reload, Space")
      }

      // A box the page focuses on any click in it (Gatsby's wrapper, a skip link's <main tabindex="-1">) holding a small
      // muted video and a hidden <audio>: a click in its text leaves ↓ Dew's.
      try await ctx.step("a click in a focusable wrapper holding a small video: ↓ is still Dew's") {
        try await clickInPage(ctx, br, w, "document.getElementById('wraptext')")
        try await ctx.waitForJS(br, "document.activeElement && document.activeElement.id === 'wrapper'", timeout: 4)
        _ = await ctx.poll(timeout: 0.6) { !tab.liveState.videoHasKeys }
        ctx.expect(!tab.liveState.videoHasKeys, "the wrapper isn't a video")
        await E2EInput.press(.downArrow, in: w)
        try await ctx.waitUntil("↓ went to the next page", timeout: 4) { d.e2eActiveTabID() == t["next"] }
        await E2EInput.press(.upArrow, in: w)
        try await ctx.waitUntil("↑ came back", timeout: 4) { d.e2eActiveTabID() == t["video"] }
        try await ctx.waitUntil("the video's page on screen again", timeout: 4) { ctx.isDisplayed(d, w, t["video"]) }
        try await self.windowAtRest(ctx, "the video's page settled", in: w)
      }

      try await ctx.step("a click on the page's text: ↓ is Dew's next page again") {
        try await clickInPage(ctx, br, w, "document.getElementById('plain')")
        try await ctx.waitForJS(br, "document.activeElement === document.body", timeout: 4)
        _ = await ctx.poll(timeout: 0.4) { tab.liveState.videoHasKeys }
        ctx.expect(!tab.liveState.videoHasKeys, "off the video, the indicator went")
        ctx.capture(w, "video-keys-off-the-video")
        await E2EInput.press(.downArrow, in: w)
        try await ctx.waitUntil("↓ went to the next page", timeout: 4) { d.e2eActiveTabID() == t["next"] }
      }
    }

    // A page that focuses its player by itself as it loads (YouTube's watch page) doesn't stop someone walking their pages
    // with ↓: the player gets the keys only once the person clicks in that page.
    s.test("video keys: ↓ walks past a page whose player took the focus by itself, until it's clicked", timeout: 120, requires: req) { ctx in
      let (d, w) = try await ctx.shell()
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      closeLazySearchAfter(ctx)
      let t = try await ctx.workspace(d, "VideoKeysWalk", tree: [("start", []), ("player", []), ("next", [])],
                                      urls: [try ctx.fixture("/tab", ["n": "start"]), try ctx.fixture("/focus/video-keys.html", ["autofocus": "1"]),
                                             try ctx.fixture("/tab", ["n": "next"])])
      try await ctx.clickRow(d, w, t["player"])
      let player = try await ctx.readyBrowser(d, w, t["player"])
      try await ctx.waitForJS(player, "document.activeElement && document.activeElement.id === 'player'", timeout: 4)
      try await ctx.clickRow(d, w, t["start"])
      let start = try await ctx.readyBrowser(d, w, t["start"])
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let playerTab = try ctx.unwrap(UUID(uuidString: t["player"]).flatMap { app.library.tab(withID: $0) }, "the player's tab")

      try await ctx.step("from the first page's text, ↓ ↓ walk past the player's page to the next") {
        try await clickInPage(ctx, start, w, point: "({x: 40, y: 40})")
        _ = await ctx.poll(timeout: 0.3) { (w.firstResponder as? NSView)?.isDescendant(of: start.view) == true }
        await E2EInput.press(.downArrow, in: w)
        try await ctx.waitUntil("↓ went to the player's page", timeout: 4) { d.e2eActiveTabID() == t["player"] }
        // Its player has the page's focus; whether the page has the keyboard is logged (either way ↓ is Dew's here).
        _ = await ctx.poll(timeout: 0.6) { playerTab.liveState.videoHasKeys }
        let state = try await ctx.js(player, "window.__state()")
        ctx.log("on the player's page: focus \(state["active"].string ?? "-"), keyboard in the page \((w.firstResponder as? NSView)?.isDescendant(of: player.view) == true)")
        ctx.expect(playerTab.liveState.videoHasKeys == false, "no click there: no \"Currently on a video\"")
        _ = try await ctx.js(player, "(window.__keys = [], true)")
        await E2EInput.press(.downArrow, in: w)
        try await ctx.waitUntil("the next ↓ went on to the next page", timeout: 4) { d.e2eActiveTabID() == t["next"] }
        let keys = try await ctx.js(player, "window.__keys.join(',')")
        ctx.expectEqual(keys.string, "", "the player's page didn't get that ↓")
      }

      try await ctx.step("back on it and clicked: the player has Space and ↓") {
        await E2EInput.press(.upArrow, in: w)
        try await ctx.waitUntil("↑ went back to the player's page", timeout: 4) { d.e2eActiveTabID() == t["player"] }
        try await ctx.waitUntil("the player's page on screen again", timeout: 4) { ctx.isDisplayed(d, w, t["player"]) }
        try await self.windowAtRest(ctx, "the player's page settled", in: w)
        try await clickInPage(ctx, player, w, point: """
          (function(){ var r = document.getElementById('player').getBoundingClientRect(); return {x: r.left + 24, y: r.top + 24}; })()
          """)
        try await ctx.waitForJS(player, "document.activeElement && document.activeElement.id === 'player'", timeout: 4)
        _ = await ctx.poll(timeout: 0.4) { playerTab.liveState.videoHasKeys }
        _ = try await ctx.js(player, "(window.__keys = [], true)")
        let before = try await ctx.js(player, "window.__state()")
        await E2EInput.press(.space, in: w)
        await E2EInput.press(.downArrow, in: w)
        try await ctx.waitForJS(player, "window.__keys.indexOf('ArrowDown') >= 0", timeout: 3)
        _ = await ctx.poll(timeout: 0.3) { c.e2eIsCommandBarOpen || d.e2eActiveTabID() != t["player"] }
        let after = try await ctx.js(player, "window.__state()")
        ctx.expect(after["innerPaused"].bool != before["innerPaused"].bool, "Space played / paused it", "\(before.brief()) → \(after.brief())")
        ctx.expect((after["innerVolume"].double ?? 1) < (before["innerVolume"].double ?? 0), "↓ turned it down")
        ctx.expect(!c.e2eIsCommandBarOpen, "Lazy Search didn't open")
        ctx.expectEqual(d.e2eActiveTabID(), t["player"], "still on the player's page")
      }

      try await ctx.step("Esc gives them back: the page gets the Esc, and ↓ goes to the next page") {
        _ = try await ctx.js(player, "(window.__keys = [], true)")
        ctx.expect(playerTab.liveState.videoHasKeys, "clicked: \"Currently on a video\"")
        await E2EInput.press(.escape, in: w)
        try await ctx.waitForJS(player, "window.__keys.indexOf('Escape') >= 0", timeout: 3)
        _ = await ctx.poll(timeout: 0.3) { !playerTab.liveState.videoHasKeys }
        ctx.expect(!playerTab.liveState.videoHasKeys, "Esc: the indicator went")
        await E2EInput.press(.downArrow, in: w)
        try await ctx.waitUntil("↓ after Esc went to the next page", timeout: 4) { d.e2eActiveTabID() == t["next"] }
        let keys = try await ctx.js(player, "window.__keys.join(',')")
        ctx.expectEqual(keys.string, "Escape", "the player's page got the Esc but not the ↓")
      }
    }

    // A player in a cross-origin frame: clicked, it has the keys; a click back in the page's own text gives them back.
    s.test("video keys: a player in another site's frame has Space until a click in the page", timeout: 120, requires: req.subtracting([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      closeLazySearchAfter(ctx)
      let t = try await ctx.workspace(d, "VideoKeysFrame", tree: [("framed", []), ("next", [])],
                                      urls: [try ctx.fixture("/focus/video-keys.html", ["frame": "1"]), try ctx.fixture("/tab", ["n": "next"])])
      try await ctx.clickRow(d, w, t["framed"])
      let br = try await ctx.readyBrowser(d, w, t["framed"])
      try await ctx.waitForJS(br, "window.__frameReady === true", timeout: 15)
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tab = try ctx.unwrap(UUID(uuidString: t["framed"]).flatMap { app.library.tab(withID: $0) }, "the framed page's tab")

      try await ctx.step("the frame's player, clicked: Space goes to it") {
        try await clickInPage(ctx, br, w, point: """
          (function(){ var r = document.getElementById('xframe').getBoundingClientRect(); return {x: r.left + 40, y: r.top + 40}; })()
          """)
        _ = await ctx.poll(timeout: 0.8) { tab.liveState.videoHasKeys }
        ctx.expect(tab.liveState.videoHasKeys, "the frame's player has the keys")
        _ = try await ctx.js(br, "(window.__frameKeys = [], true)")
        await E2EInput.press(.space, in: w)
        try await ctx.waitForJS(br, "window.__frameKeys.indexOf(' ') >= 0", timeout: 3)
        ctx.expect(!c.e2eIsCommandBarOpen, "Lazy Search didn't open")
        ctx.expectEqual(d.e2eActiveTabID(), t["framed"], "still on the framed page")
      }

      try await ctx.step("a click on the page's own text: ↓ is Dew's again") {
        try await clickInPage(ctx, br, w, "document.getElementById('plain')")
        _ = await ctx.poll(timeout: 0.8) { !tab.liveState.videoHasKeys }
        ctx.log("after the page's text: media focus \(br.state.isMediaFocused)")
        ctx.expect(!tab.liveState.videoHasKeys, "the indicator went")
        _ = try await ctx.js(br, "(window.__frameKeys = [], true)")
        await E2EInput.press(.downArrow, in: w)
        try await ctx.waitUntil("↓ went to the next page", timeout: 4) { d.e2eActiveTabID() == t["next"] }
      }
    }
  }
}
