
#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import ApplicationServices
import DewCore
import DewEngine

/// The player card at the bottom of the sidebar (`NowPlayingCard`): a page left playing gets it, one
/// row of controls at rest that grows with the pointer on it to say what plays; it stays through a pause, goes when
/// the page is on screen again, when its media ends and when the page closes; ✕ stops the page's media and hides it. Real pages (`/media/session.html`): the card's
/// buttons are checked by what the page itself says happened.
extension UISuites {
  func addNowPlayingTests(_ s: E2ESuite) {
    let web: Set<E2ERequirement> = [.shellDriver, .fixtures, .realEngine]

    s.test("now playing: a page left playing gets the player card with its title and artist; pause, play, next and the speaker act on the page; its first row goes back to the page",
           requires: web) { ctx in
      let p = try await NowPlayingScene(ctx, query: ["own": "1"])
      try await p.play()
      ctx.expect(p.cardFrame() == nil && p.app.nowPlaying.card == nil, "no card while the page is on screen")
      try await p.leave()
      let card = try await p.waitForCard()
      let session = try ctx.unwrap(p.app.nowPlaying.card?.session, "the card's session")
      ctx.expect(session.isPlaying, "the card says it plays")
      ctx.expect(session.title.hasPrefix("Track 1 of"), "the title the page told the media session", session.title)
      ctx.expectEqual(session.artist, "The Fixtures", "the artist")
      ctx.expect(session.canGoNext && session.canGoPrevious, "the page took next and previous handlers")
      let sidebar = try ctx.unwrap(p.frame("sidebar"), "sidebar")
      ctx.expect(card.minX >= sidebar.minX && card.maxX <= sidebar.maxX + 0.5, "the card is in the sidebar", "\(card) in \(sidebar)")
      // At rest: one row, the page's icon first, play / pause in the card's middle.
      ctx.expect(abs(card.height - NowPlayingCard.restHeight) < 0.5, "one row at rest", "\(card.height) pt")
      for id in ["restIcon", "previous", "play", "next", "mute"] {
        let part = try ctx.unwrap(p.frame("sidebar.nowPlaying.\(id)"), "the card's \(id)")
        ctx.expect(card.insetBy(dx: -0.5, dy: -0.5).contains(part), "\(id) is inside the card", "\(part) in \(card)")
      }
      ctx.expect(p.frame("sidebar.nowPlaying.open") == nil && p.frame("sidebar.nowPlaying.close") == nil, "no title and no ✕ at rest")
      let restPlay = try ctx.unwrap(p.frame("sidebar.nowPlaying.play"), "play")
      ctx.expect(abs(restPlay.midX - card.midX) < 1, "play / pause in the card's middle", "play \(restPlay.midX), card \(card.midX)")
      _ = ctx.capture(p.w, "now-playing-rest")

      // The pointer on it: it grows upward (its row stays where it was) to say who plays what, with ✕.
      await E2EInput.hover(to: NSPoint(x: card.midX, y: card.midY), in: p.w)
      try await ctx.waitUntil("the card grows with the pointer on it", timeout: 3) {
        p.frame("sidebar.nowPlaying.open") != nil && p.cardFrame().map { abs($0.height - NowPlayingCard.height) < 0.5 } == true
      }
      try await p.cardAtRest("grown card settled")
      let grown = try ctx.unwrap(p.cardFrame(), "the grown card")
      ctx.expect(abs(grown.minY - card.minY) < 0.5, "it grows upward: its bottom edge stays", "\(grown) from \(card)")
      ctx.expect(abs((p.frame("sidebar.nowPlaying.play")?.midY ?? 0) - restPlay.midY) < 0.5, "the controls stay under the pointer")
      // Who plays it stands above the title, from the same left edge; the icon, the title and ✕ share one line.
      let icon = try ctx.unwrap(p.frame("sidebar.nowPlaying.icon"), "icon"), title = try ctx.unwrap(p.frame("sidebar.nowPlaying.title"), "title")
      let subtitle = try ctx.unwrap(p.frame("sidebar.nowPlaying.subtitle"), "who plays it")
      ctx.expect(subtitle.minY >= title.maxY - 0.5, "who plays it is above the title", "\(subtitle) over \(title)")
      ctx.expect(abs(icon.midY - title.midY) < 1, "the icon and the title on one line", "icon \(icon.midY), title \(title.midY)")
      let close = try ctx.unwrap(p.frame("sidebar.nowPlaying.close"), "✕")
      ctx.expect(abs(close.midY - title.midY) < 1, "✕ on the title's line", "✕ \(close.midY), title \(title.midY)")
      // The icon went up to the title: its place in the row is the way to the page (a sound has no picture to pop out).
      ctx.expect(p.frame("sidebar.nowPlaying.page") != nil && p.frame("sidebar.nowPlaying.pip") == nil && p.frame("sidebar.nowPlaying.restIcon") == nil,
                 "the icon's place in the row is the button to the page")
      _ = ctx.capture(p.w, "now-playing-card")
      // The pointer away: one row again.
      await p.pointerAway()
      try await ctx.waitUntil("one row again with the pointer away", timeout: 3) {
        p.cardFrame().map { abs($0.height - NowPlayingCard.restHeight) < 0.5 } == true
      }

      try await p.click("play")
      try await ctx.waitUntil("pause reaches the page", timeout: 5) { await p.result("paused") == .bool(true) }
      try await ctx.waitUntil("the card says paused, and stays", timeout: 5) { p.app.nowPlaying.card?.session.isPlaying == false }
      ctx.expectEqual(await p.result("calls.pause"), .number(1), "the page's own pause handler was called")
      _ = ctx.capture(p.w, "now-playing-paused")
      try await p.click("play")
      try await ctx.waitUntil("play reaches the page", timeout: 5) { await p.result("paused") == .bool(false) }
      try await ctx.waitUntil("the card says playing", timeout: 5) { p.app.nowPlaying.card?.session.isPlaying == true }

      try await p.click("next")
      try await ctx.waitUntil("next calls the page's handler", timeout: 5) { await p.result("calls.next") == .number(1) }
      ctx.expectEqual(await p.result("nextDetails"), .string("nexttrack"), "called as the browser calls it")
      try await ctx.waitUntil("the card shows the new title", timeout: 5) { p.app.nowPlaying.card?.session.title.hasPrefix("Track 2 of") == true }
      try await p.click("previous")
      try await ctx.waitUntil("previous calls the page's handler", timeout: 5) { await p.result("calls.previous") == .number(1) }

      try await p.click("mute")
      try await ctx.waitUntil("the speaker mutes the page", timeout: 5) { p.tab.liveState.isMuted }
      ctx.expect(p.cardFrame() != nil, "a muted page keeps its card")
      try await p.click("mute")
      try await ctx.waitUntil("and unmutes it", timeout: 5) { !p.tab.liveState.isMuted }

      try await p.click("open")
      try await ctx.waitUntil("the first row goes to the page", timeout: 5) { p.d.e2eActiveTabID() == p.id }
      try await ctx.waitUntil("its card goes: the page is on screen", timeout: 5) { p.cardFrame() == nil }
    }

    // In the AppKit app the card slid up whole from the bottom with a fade instead of expanding. Opening and closing,
    // the row stays put and who plays it and the title ride the card's top edge, shown only above the row, with no
    // fade. The motion's frames, every 20 ms on held clocks (`captureMotion`), are the before/after pictures.
    s.test("now playing: opening and closing, the title's lines ride the card's top edge with no fade, shown only above the row",
           requires: web) { ctx in
      let p = try await NowPlayingScene(ctx)
      try await p.play()
      try await p.leave()
      let card = try await p.waitForCard()
      let sidebar = try ctx.unwrap(p.frame("sidebar"), "sidebar")
      // The card and the list's last rows above it, at both sizes.
      let rect = NSRect(x: sidebar.minX, y: card.minY - 8, width: sidebar.width, height: NowPlayingCard.height + 70)
      // Where the title's lines show against the card's top edge, and how faded, at each frame (the card's layers).
      var samples: [(offFromTop: CGFloat, opacity: CGFloat, overRow: CGFloat, showing: CGFloat)] = []
      let sample = { if let s = UISuites.nowPlayingTitleShown(in: p.w) { samples.append(s) } }
      try await ctx.captureMotion(p.w, "now-playing/grow-20ms", appearance: "light", frames: E2EMotionFrames.every(20, through: 220),
                                  rect: rect, before: sample) {
        await E2EInput.hover(to: NSPoint(x: card.midX, y: card.midY), in: p.w)
        // hover entry settle while CoreAnimation clocks are held for captureMotion.
        await ctx.sleep(0.15)
      }
      try await ctx.waitUntil("grown", timeout: 3) { p.cardFrame().map { abs($0.height - NowPlayingCard.height) < 0.5 } == true }
      let growing = samples
      samples = []
      try await ctx.captureMotion(p.w, "now-playing/shrink-20ms", appearance: "light", frames: E2EMotionFrames.every(20, through: 220),
                                  rect: rect, before: sample) {
        await p.pointerAway()
        // hover exit settle while CoreAnimation clocks are held for captureMotion.
        await ctx.sleep(0.15)
      }
      try await ctx.waitUntil("one row again", timeout: 3) {
        p.cardFrame().map { abs($0.height - NowPlayingCard.restHeight) < 0.5 } == true
      }
      if !UISuites.nowPlayingTitleSampled {
        ctx.log("the title row isn't sampled; the frames are the check")
      } else {
        for (what, list) in [("opening", growing), ("closing", samples)] {
          let off = list.map { abs($0.offFromTop) }.max() ?? 0, faded = list.map(\.opacity).min() ?? 1
          let over = list.map(\.overRow).max() ?? 0
          // `captureMotion` calls `before` twice a frame: 12 frames.
          ctx.expect(list.count >= 24, "\(what), the title's lines read at every frame", "\(list.count) samples")
          ctx.expect(off < 1, "\(what), the title's lines ride the card's top edge", String(format: "up to %.1f pt off it", off))
          ctx.expect(faded > 0.99, "\(what), the title's lines don't fade", String(format: "opacity down to %.2f", faded))
          ctx.expect(over < 0.5, "\(what), nothing of them shows over the row", String(format: "up to %.1f pt over it", over))
          // The mask moves: from closed to the lines' whole height opening, back closing, with frames between.
          let showing = list.map(\.showing), full = NowPlayingCard.height - NowPlayingCard.restHeight
          let end = showing.last ?? -1, between = showing.contains { $0 > 1 && $0 < full - 1 }
          ctx.expect(abs(end - (what == "opening" ? full : 0)) < 0.5 && between, "\(what), the card reveals them as it moves",
                     showing.map { String(format: "%.0f", $0) }.joined(separator: " "))
        }
      }
    }

    s.test("now playing: ✕ stops the page and hides its card; a new track doesn't bring it back, playing the page again does; closing the page removes it",
           requires: web) { ctx in
      let p = try await NowPlayingScene(ctx)
      try await p.play()
      try await p.leave()
      let card = try await p.waitForCard()
      // ✕ shows with the pointer on the card.
      await E2EInput.hover(to: NSPoint(x: card.midX, y: card.midY), in: p.w)
      try await ctx.waitUntil("✕ is there", timeout: 3) { p.frame("sidebar.nowPlaying.close") != nil }
      try await p.cardAtRest("hovered card settled")
      _ = ctx.capture(p.w, "now-playing-hovered")
      try await p.click("close")
      try await ctx.waitUntil("the card goes", timeout: 5) { p.cardFrame() == nil }
      try await ctx.waitUntil("✕ stopped the page's media", timeout: 5) { await p.result("paused") == .bool(true) }
      ctx.expect(p.tab.liveState.mediaSession?.isPlaying == false, "its session is paused")

      // Playing again at once, as a stall ending or the next track starting looks: the card stays away.
      _ = try await ctx.js(p.browser, "document.getElementById('next').click(), document.getElementById('play').click(), true", userGesture: true)
      try await ctx.waitUntil("the page plays again, within the 3 s", timeout: 5) { p.tab.liveState.mediaSession?.isPlaying == true }
      _ = await ctx.poll(timeout: 1.5) { p.cardFrame() != nil || !p.tab.liveState.mediaDismissed }
      ctx.expect(p.cardFrame() == nil && p.tab.liveState.mediaDismissed, "a new track playing at once doesn't bring the card back")

      // Paused for a while, then played: a person's play.
      _ = try await ctx.js(p.browser, "document.getElementById('pause').click(), true")
      try await ctx.waitUntil("paused on the page", timeout: 5) { p.tab.liveState.mediaSession?.isPlaying == false }
      // wait past TabRuntime.mediaDismissalPause so the next play counts as user-initiated.
      await ctx.sleep(TabRuntime.mediaDismissalPause + 0.3)
      _ = try await ctx.js(p.browser, "document.getElementById('play').click(), true", userGesture: true)
      _ = try await p.waitForCard("played again after a pause: the card is back")

      await p.d.e2eCloseTab(id: p.id)
      try await ctx.waitUntil("the closed page's card goes", timeout: 5) { p.cardFrame() == nil }
    }

    // YouTube playing an ad and then the video, switched away from, got no player card.
    // YouTube left 7.4 s with nothing playing between two ads, its player loading the next one; the card went 1.5 s
    // in. The player is asked whether it's loading what comes next, not timed: the card stays, paused, until it plays.
    s.test("now playing: a player loading what comes next (an ad's end to the video) keeps its card through the wait, shown paused, and plays on in it",
           requires: web) { ctx in
      let p = try await NowPlayingScene(ctx)
      try await p.play()
      try await p.leave()
      _ = try await p.waitForCard()
      _ = try await ctx.js(p.browser, "document.getElementById('swap').click(), true", userGesture: true)
      try await ctx.waitUntil("the player has stopped for its new source", timeout: 5) { p.tab.liveState.mediaSession?.isPlaying == false }
      // The new source takes 7 s: the card stays the whole time.
      let lost = await ctx.poll(timeout: 6.0, interval: 0.25) { p.app.nowPlaying.card?.id != p.tab.id }
      ctx.expect(!lost, "the card stayed while the player loaded what comes next")
      ctx.expect(p.tab.liveState.mediaSession != nil, "the page still has its session")
      try await ctx.waitUntil("what came next plays, in the same card", timeout: 12) {
        p.tab.liveState.mediaSession?.isPlaying == true && p.app.nowPlaying.card?.id == p.tab.id && p.app.nowPlaying.card?.session.isPlaying == true
      }
    }

    s.test("now playing: a page without handlers shows its own title and site, previous and next dimmed, and still pauses; paused before it's left it gets no card; nor does a sound under 5 s",
           requires: web) { ctx in
      let p = try await NowPlayingScene(ctx, query: ["handlers": "0", "meta": "0"])
      try await p.play()
      try await p.leave()
      _ = try await p.waitForCard()
      let session = try ctx.unwrap(p.app.nowPlaying.card?.session, "the card's session")
      ctx.expect(session.title.isEmpty && session.artist.isEmpty, "the page told the media session nothing", "\(session)")
      ctx.expect(!session.canGoNext && !session.canGoPrevious, "no next, no previous")
      _ = ctx.capture(p.w, "now-playing-plain-page")
      try await p.click("play")
      try await ctx.waitUntil("pause reaches the element", timeout: 5) { await p.result("paused") == .bool(true) }
      try await ctx.waitUntil("the card says paused", timeout: 5) { p.app.nowPlaying.card?.session.isPlaying == false }

      // Back on the page, still paused, then away: no card for a page that isn't playing when it's left.
      await p.d.e2eSelectTab(id: p.id)
      try await ctx.waitUntil("on the page, no card", timeout: 5) { p.d.e2eActiveTabID() == p.id && p.cardFrame() == nil }
      try await p.leave()
      _ = await ctx.poll(timeout: 1.2) { p.cardFrame() != nil }
      ctx.expect(p.cardFrame() == nil, "paused before it was left: no card")
      ctx.expect(p.tab.liveState.mediaSession?.isPlaying == false, "though its session is still there, paused")

      // A 3 s sound, heard: the page's row has its speaker, the sidebar no player.
      let short = try await NowPlayingScene(ctx, query: ["mode": "short"], workspace: p.tree.ws, other: p.other)
      _ = try await ctx.js(short.browser, "document.getElementById('play').click(), true", userGesture: true)
      try await ctx.waitUntil("the short sound is heard", timeout: 8) { short.tab.liveState.isAudible }
      ctx.expect(short.tab.liveState.mediaSession == nil, "a sound under 5 s is no media session")
      try await short.leave()
      _ = await ctx.poll(timeout: 1.0) { short.cardFrame() != nil }
      ctx.expect(short.cardFrame() == nil, "no card for it")
    }

    s.test("now playing: a player made in script, one in a shadow root and one in another site's frame get the card, and its pause reaches that player alone",
           requires: web) { ctx in
      var scene: NowPlayingScene?
      for mode in ["detached", "shadow"] {
        let p = try await NowPlayingScene(ctx, query: ["mode": mode], workspace: scene?.tree.ws, other: scene?.other)
        scene = scene ?? p
        try await p.play()
        ctx.expect(p.tab.liveState.isAudible, "\(mode): the page is heard (its row's speaker)")
        try await p.leave()
        _ = try await p.waitForCard("\(mode): the card")
        try await p.click("play")
        try await ctx.waitUntil("\(mode): pause reaches the player", timeout: 5) { await p.result("paused") == .bool(true) }
        await p.d.e2eCloseTab(id: p.id)
        try await ctx.waitUntil("\(mode): the card goes with the page", timeout: 5) { p.cardFrame() == nil }
      }

      // The page plays its own tone; then the frame's player starts: the later one has the session.
      let framed = try await NowPlayingScene(ctx, path: "/media/session-frame.html", workspace: scene?.tree.ws, other: scene?.other)
      _ = try await ctx.js(framed.browser, "document.getElementById('own').click(), true", userGesture: true)
      try await ctx.waitUntil("the page's own tone plays", timeout: 8) { await framed.result("ownPaused") == .bool(false) }
      // Its session first (the element heard), so the frame's is the later one whatever the Mac's load.
      try await ctx.waitUntil("the page's own tone is its session", timeout: 8) { framed.tab.liveState.mediaSession?.isPlaying == true }
      try await ctx.waitUntil("the frame's page is ready", timeout: 8) { await framed.result("frame.paused") == .bool(true) }
      let frames = framed.browser.runScript("document.getElementById('play').click()", inFramesWhere: { $0.path == "/media/session.html" })
      ctx.expectEqual(frames, 1, "play asked of the frame alone")
      try await ctx.waitUntil("the frame's player plays", timeout: 8) { await framed.result("frame.paused") == .bool(false) }
      try await ctx.waitUntil("the frame's session is the page's", timeout: 8) {
        framed.tab.liveState.mediaSession?.title.hasPrefix("Track 1 of") == true
      }
      try await framed.leave()
      _ = try await framed.waitForCard()
      try await framed.click("next")
      try await ctx.waitUntil("next reaches the frame's handler", timeout: 5) { await framed.result("frame.calls.next") == .number(1) }
      try await framed.click("play")
      try await ctx.waitUntil("pause reaches the frame's player", timeout: 5) { await framed.result("frame.paused") == .bool(true) }
      ctx.expectEqual(await framed.result("ownPaused"), .bool(false), "the page's own tone wasn't paused: the button went to one frame")
    }

    // Spotify sometimes got no player card: a favorite popped out plays in a mini-window, which hid the card even
    // behind the browser window or in the Dock.
    s.test("now playing: a page playing in a mini-window gets no card while that window shows; in the Dock it does, and the card's page button brings the mini-window back",
           requires: web) { ctx in
      let p = try await NowPlayingScene(ctx)
      try await p.play()
      await p.d.e2eOpenMiniWindow(tabID: p.id)
      try await ctx.waitUntil("the page is in a mini-window", timeout: 5) { p.d.e2eMiniWindow(tabID: p.id) != nil && p.tab.liveState.miniWindowID != nil }
      let mini = try ctx.unwrap(p.d.e2eMiniWindow(tabID: p.id), "the mini-window")
      let tabID = p.tab.id, app = p.app
      ctx.onCleanup {
        if mini.isMiniaturized { mini.deminiaturize(nil) }
        app.effects.miniWindows.close(tabID: tabID)
      }
      try await ctx.waitUntil("its mini-window shows", timeout: 3) { p.tab.liveState.miniWindowOnScreen }
      _ = await ctx.poll(timeout: 1.0) { !p.tab.liveState.miniWindowOnScreen || p.cardFrame() != nil }
      ctx.expect(p.tab.liveState.miniWindowOnScreen && p.cardFrame() == nil, "no card while its mini-window shows")
      if !E2EBackground.enabled {
        // On a real screen: wholly behind the browser window, it plays unseen; brought back over it, it shows.
        let main = p.w.frame, size = mini.frame.size
        if size.width < main.width - 40, size.height < main.height - 40 {
          mini.setFrameOrigin(NSPoint(x: main.midX - size.width / 2, y: main.midY - size.height / 2))
          p.w.makeKeyAndOrderFront(nil)
          try await ctx.waitUntil("covered by the browser window, it's unseen", timeout: 5) { !p.tab.liveState.miniWindowOnScreen }
          _ = try await p.waitForCard("playing unseen behind the browser window: the card")
          mini.makeKeyAndOrderFront(nil)
          try await ctx.waitUntil("in front again: seen, no card", timeout: 6) { p.tab.liveState.miniWindowOnScreen && p.cardFrame() == nil }
        } else {
          ctx.log("the mini-window is as big as the browser window here: not covered")
        }
      }
      mini.miniaturize(nil)
      try await ctx.waitUntil("the mini-window is in the Dock", timeout: 5) { mini.isMiniaturized && !p.tab.liveState.miniWindowOnScreen }
      _ = try await p.waitForCard("playing unseen in the Dock: the card")
      try await p.click("play")
      try await ctx.waitUntil("pause reaches the page in the mini-window", timeout: 5) { await p.result("paused") == .bool(true) }
      try await p.click("open")
      try await ctx.waitUntil("the card's page button brings the mini-window back", timeout: 6) { !mini.isMiniaturized && mini.isVisible }
      try await ctx.waitUntil("and its card goes", timeout: 6) { p.cardFrame() == nil }
      ctx.expect(p.tab.liveState.miniWindowID != nil, "the page stays in its mini-window")
    }

    s.test("now playing: notes lift from the card's icon while the page plays music; none through a pause, from a muted page or from a video",
           requires: web) { ctx in
      let p = try await NowPlayingScene(ctx, query: ["own": "1"])
      try await p.play()
      try await p.leave()
      try await p.waitForCard()
      let notes = try ctx.unwrap(p.notes(), "the notes' view")
      try await ctx.waitUntil("notes lift while it plays", timeout: 3) { notes.isRising && notes.isLooping }
      // From the icon's top edge, in the row at rest.
      let rest = try ctx.unwrap(p.frame("sidebar.nowPlaying.restIcon"), "the icon at rest")
      var start = p.notesStart(notes)
      ctx.expect(abs(start.x - rest.midX) < 0.6 && abs(start.y - (rest.midY + NowPlayingCard.iconSize / 2)) < 0.6,
                 "they start at the icon's top edge", "\(start) for the icon in \(rest)")
      // mid-flight animation capture: let each kind of note rise into the air.
      await ctx.sleep(1.6)
      _ = ctx.capture(p.w, "now-playing-notes")

      // Grown: the icon is up on the title's line, and the notes with it.
      let card = try ctx.unwrap(p.cardFrame(), "the card")
      await E2EInput.hover(to: NSPoint(x: card.midX, y: card.midY), in: p.w)
      try await ctx.waitUntil("the card grows with the pointer on it", timeout: 3) { p.frame("sidebar.nowPlaying.icon") != nil }
      try await p.cardAtRest("grown card for notes settled")
      let icon = try ctx.unwrap(p.frame("sidebar.nowPlaying.icon"), "the grown card's icon")
      start = p.notesStart(notes)
      ctx.expect(abs(start.x - icon.midX) < 0.6 && abs(start.y - (icon.midY + NowPlayingCard.iconSize / 2)) < 0.6,
                 "grown, they start at the icon on the title's line", "\(start) for the icon in \(icon)")
      ctx.expect(notes.isRising && notes.isLooping, "and still lift")
      // mid-flight animation capture for notes rising from the grown card's icon.
      await ctx.sleep(1)
      _ = ctx.capture(p.w, "now-playing-notes-grown")

      // A pause: no sound, no notes; they come back with it.
      try await p.click("play")
      try await ctx.waitUntil("the card says paused", timeout: 5) { p.app.nowPlaying.card?.session.isPlaying == false }
      // The ones in the air fade (0.3 s), then their loops go.
      try await ctx.waitUntil("no notes through a pause", timeout: 3) { !notes.isRising && notes.isStill }
      try await p.click("play")
      try await ctx.waitUntil("the card says playing", timeout: 5) { p.app.nowPlaying.card?.session.isPlaying == true }
      try await ctx.waitUntil("notes again as it plays", timeout: 3) { notes.isRising && notes.isLooping }
      // A muted page plays on, unheard.
      try await p.click("mute")
      try await ctx.waitUntil("the page is muted", timeout: 5) { p.tab.liveState.isMuted }
      try await ctx.waitUntil("no notes from a muted page", timeout: 3) { !notes.isRising && notes.isStill }
      ctx.expect(p.app.nowPlaying.card?.session.isPlaying == true, "it still plays")
      try await p.click("mute")
      try await ctx.waitUntil("notes again once it's heard", timeout: 5) { !p.tab.liveState.isMuted && notes.isRising && notes.isLooping }

      // A video is no music: its card has no notes.
      let video = try await NowPlayingScene(ctx, query: ["mode": "video"], workspace: p.tree.ws, other: p.other)
      try await video.play()
      try await ctx.waitUntil("the session is a video's", timeout: 5) { video.tab.liveState.mediaSession?.hasVideo == true }
      try await video.leave()
      try await video.waitForCard("the card is the video's")
      // Let any notes still fading out from the audio page clear before verifying the video raises none.
      try await ctx.waitUntil("previous notes finished fading", timeout: 2) {
        !(video.notes()?.isRising ?? true) && (video.notes()?.isStill ?? false)
      }
      _ = await ctx.poll(timeout: 0.5) {
        (video.notes()?.isRising ?? false) || !(video.notes()?.isStill ?? true)
      }
      let still = try ctx.unwrap(video.notes(), "the video card's notes' view")
      ctx.expect(video.app.nowPlaying.card?.session.isPlaying == true && !video.tab.liveState.isMuted, "the video plays, heard")
      ctx.expect(!still.isRising && still.isStill, "no notes from a video")
    }

    // The grown card's title line lies under its mask at rest, its last points on and past the card's bottom edge: the mask
    // shows its top, so none of it is drawn there. The card's last row and the row under it are each even from end to end
    // (the card's fill and its shadow are the same all along); a sliver of the title line's icon or text stands out.
    s.test("now playing: nothing of the card's title line shows under the card at rest, before and after it grows, for a page in the Dock and for one another app covers; grown, the title line shows",
           requires: web.union([.foreground])) { ctx in
      let p = try await NowPlayingScene(ctx, query: ["mode": "video"])
      try await p.play()
      try await p.leave()
      _ = try await p.waitForCard()
      let card = try ctx.unwrap(p.cardView(), "the card's view")
      @MainActor func underEdge(_ what: String) { p.expectPlainBottomEdge(ctx, what) }
      underEdge("at rest")
      _ = ctx.capture(p.w, "now-playing-card-rest")

      // Grown: the title line shows, its text against the card.
      let frame = try ctx.unwrap(p.cardFrame(), "the card")
      await E2EInput.hover(to: NSPoint(x: frame.midX, y: frame.midY), in: p.w)
      try await ctx.waitUntil("the card grows", timeout: 3) { p.frame("sidebar.nowPlaying.open") != nil }
      try await p.cardAtRest("grown card settled")
      let title = card.convert(try ctx.unwrap(p.frame("sidebar.nowPlaying.open"), "the title line"), from: nil)
      // Its caption and title are lines of their own: a row through each sixth of its height.
      if let image = E2ECapture.windowImage(p.w) {
        let rows = (1...5).map { title.minY + title.height * CGFloat($0) / 6 }
        let shows = rows.contains { y in
          let row = stride(from: title.minX + 30, through: title.maxX - 30, by: 1).compactMap {
            E2ECapture.pixel(in: card, at: NSPoint(x: $0, y: y), image: image)
          }
          guard !row.isEmpty else { return false }
          let middle = row.sorted { ($0.r + $0.g + $0.b) < ($1.r + $1.g + $1.b) }[row.count / 2]
          return row.contains { !$0.close(to: middle, tolerance: 40) }
        }
        ctx.expect(shows, "grown, the title line's text shows")
      }
      _ = ctx.capture(p.w, "now-playing-card-grown")

      // At rest again.
      await p.pointerAway()
      try await ctx.waitUntil("the card is one row again", timeout: 3) {
        p.frame("sidebar.nowPlaying.open") == nil && abs((p.cardFrame()?.height ?? 0) - NowPlayingCard.restHeight) < 0.5
      }
      try await p.cardAtRest("card back at rest")
      underEdge("at rest again")
      _ = ctx.capture(p.w, "now-playing-card-rest-again")

      // The card for a page in a mini-window put in the Dock: made again for it, the same at rest.
      try await p.back()
      try await ctx.waitUntil("no card while the page shows", timeout: 6) { p.cardFrame() == nil }
      p.app.effects.openInMiniWindow(p.tab)
      ctx.onCleanup { if p.app.effects.miniWindows.window(for: p.tab.id) != nil { p.app.effects.closeMiniWindow(p.tab) } }
      try await ctx.waitUntil("its mini-window", timeout: 6) { p.app.effects.miniWindows.window(for: p.tab.id) != nil }
      let mini = try ctx.unwrap(p.app.effects.miniWindows.window(for: p.tab.id), "the mini-window")
      mini.miniaturize(nil)
      _ = try await p.waitForCard("the card shows for the page in the Dock")
      p.expectPlainBottomEdge(ctx, "for a page in the Dock")
      _ = ctx.capture(p.w, "now-playing-card-mini-window")

      // Out of the Dock, then another app's window over it: the card shows while Dew is in the back.
      mini.deminiaturize(nil)
      try await ctx.waitUntil("no card while the mini-window shows", timeout: 6) { p.cardFrame() == nil }
      let other = try await E2EOtherAppWindow(ctx, mini.frame.insetBy(dx: -30, dy: -30))
      _ = try await p.waitForCard("the card shows for the covered mini-window")
      p.expectPlainBottomEdge(ctx, "with Dew in the back")
      _ = ctx.capture(p.w, "now-playing-card-in-the-back")
      other.close()
      NSApp.activate(ignoringOtherApps: true)
      p.w.makeKeyAndOrderFront(nil)
    }

    // Over another app's full screen, as the system's own floating video is: joining every Space isn't enough there.
    s.test("now playing: the floating video stays on screen over another app's full-screen Space, where its play / pause works without leaving that Space",
           timeout: 90, requires: web.union([.foreground])) { ctx in
      let p = try await NowPlayingScene(ctx, query: ["mode": "video"])
      ctx.onCleanup { if p.tab.liveState.isInPictureInPicture { p.browser.exitPictureInPicture() } }
      @MainActor func float() -> NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.level == .floating && NSStringFromClass(type(of: $0)).contains("NativeWidgetMac") }
      }
      /// On screen as the window server has it now, not just ordered in.
      @MainActor func floatOnScreen() -> Bool {
        guard let number = float()?.windowNumber else { return false }
        let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
        return list.contains { ($0[kCGWindowNumber as String] as? Int) == number }
      }
      @MainActor func paused() async -> Bool { (try? await ctx.js(p.browser, "document.getElementById('a').paused")) == .bool(true) }
      /// The whole screen, the other app's window included (a run with screen captures on: `--screen-capture`).
      @MainActor func screenShot(_ name: String) { if let screen = NSScreen.main { ctx.captureScreen(screen, name) } }
      try await p.play()
      try await ctx.waitUntil("the session is a video's", timeout: 5) { p.tab.liveState.mediaSession?.hasVideo == true }
      try await p.leave()
      _ = try await p.waitForCard()
      try await p.click("pip")
      try await ctx.waitUntil("the video floats", timeout: 8) { p.tab.liveState.isInPictureInPicture && floatOnScreen() }
      try await p.cardAtRest("media card with float settled")
      if let fw = float() { try await self.windowAtRest(ctx, "floating video settled", in: fw) }
      _ = ctx.capture(p.w, "media-card-with-the-video-floating")
      if let w = float() { _ = ctx.capture(w, "floating-video") }

      let other = try await E2EOtherAppFullScreen(ctx, on: p.w)
      try await other.waitForFullScreen(ctx, away: p.w)
      // macOS Space-switch animation settle after the other app enters full screen.
      await ctx.sleep(1.5)
      ctx.expect(floatOnScreen(), "the float is on screen over the other app's full screen",
                 "float ordered in \(float() != nil), on the active Space \(float()?.isOnActiveSpace ?? false)")
      screenShot("floating-video-over-another-apps-full-screen")

      // Its play / pause from there: the video pauses, and macOS stays on that Space (Dew isn't brought forward
      // with its browser window).
      if floatOnScreen(), let frame = float()?.frame {
        let before = await paused()
        let middle = NSPoint(x: frame.midX, y: frame.midY)
        await FloatMouse.move(to: middle)
        // Chromium PiP hover-controls reveal
        await ctx.sleep(0.6)
        await FloatMouse.click(at: middle)
        let toggled = await ctx.poll(timeout: 3, interval: 0.1) { await paused() != before }
        ctx.expect(toggled, "play / pause on the float reaches the page")
        _ = await ctx.poll(timeout: 1.0) { p.w.isOnActiveSpace || !floatOnScreen() }
        ctx.expect(!p.w.isOnActiveSpace && floatOnScreen(), "still on the other app's full-screen Space, the float on screen")
      }
      // Closed and opened again from there (Chromium shows the same window again): on screen over that full screen still.
      p.browser.exitPictureInPicture()
      try await ctx.waitUntil("the float closes", timeout: 8) { !p.tab.liveState.isInPictureInPicture && !floatOnScreen() }
      p.app.togglePictureInPicture(of: p.tab)
      try await ctx.waitUntil("floating again", timeout: 8) { p.tab.liveState.isInPictureInPicture && floatOnScreen() }
      _ = await ctx.poll(timeout: 1.0) { p.w.isOnActiveSpace || !floatOnScreen() }
      ctx.expect(!p.w.isOnActiveSpace && floatOnScreen(), "opened again over the other app's full screen, the float is on screen there")
      other.close()
      try await ctx.waitUntil("back on the browser window's desktop", timeout: 10) { p.w.isOnActiveSpace }
      ctx.expect(floatOnScreen(), "the float is on screen back on the desktop")
      NSApp.activate(ignoringOtherApps: true)
      p.w.makeKeyAndOrderFront(nil)
    }

    // Automatic: the page left by going to another app's full screen floats there. Run it in a launch of its own
    // (`;;`) for the process's first float window, which Chromium makes then and shows on that Space.
    s.test("auto picture in picture: a video playing in Dew floats on its own over another app's window going full screen in front of it",
           timeout: 90, requires: web.union([.foreground])) { ctx in
      let p = try await NowPlayingScene(ctx, query: ["mode": "video"])
      let pips = AutoPictureInPictureScene(ctx, p.app)
      ctx.onCleanup { if p.tab.liveState.isInPictureInPicture { p.browser.exitPictureInPicture() } }
      /// On screen as the window server has it now, not just ordered in.
      @MainActor func floatOnScreen() -> Bool {
        let numbers = Set(pips.windows().map(\.windowNumber))
        let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
        return list.contains { numbers.contains($0[kCGWindowNumber as String] as? Int ?? 0) }
      }
      try await p.play()
      try await ctx.waitUntil("the session is a video's", timeout: 5) { p.tab.liveState.mediaSession?.hasVideo == true }
      ctx.expect(pips.windows().isEmpty, "nothing floats while the page is in sight")
      let other = try await E2EOtherAppFullScreen(ctx, on: p.w)
      try await other.waitForFullScreen(ctx, away: p.w)
      try await ctx.waitUntil("the video floats on its own", timeout: 8) { p.tab.liveState.isInPictureInPicture && !pips.windows().isEmpty }
      // macOS Space-switch animation settle before asserting on-screen visibility and capturing.
      await ctx.sleep(1.0)
      ctx.expect(!p.w.isOnActiveSpace && floatOnScreen(), "the float is on screen over the other app's full screen",
                 "float windows \(pips.windows().count), on screen \(floatOnScreen())")
      if let screen = NSScreen.main { ctx.captureScreen(screen, "automatic-float-over-another-apps-full-screen") }
      other.close()
      try await ctx.waitUntil("back on the browser window's desktop", timeout: 10) { p.w.isOnActiveSpace }
      NSApp.activate(ignoringOtherApps: true)
      p.w.makeKeyAndOrderFront(nil)
    }

    // Picture in Picture shows a window on every desktop: only with the app in front.
    s.test("now playing: a page's video offers Picture in Picture in the grown card's row, out and back; ✕ closes it with the card",
           requires: web.union([.foreground])) { ctx in
      let p = try await NowPlayingScene(ctx, query: ["mode": "video"])
      try await p.play()
      ctx.onCleanup { if p.tab.liveState.isInPictureInPicture { p.browser.togglePictureInPicture() } }
      try await ctx.waitUntil("the session is a video's", timeout: 5) { p.tab.liveState.mediaSession?.hasVideo == true }
      try await p.leave()
      let card = try await p.waitForCard()
      await E2EInput.hover(to: NSPoint(x: card.midX, y: card.midY), in: p.w)
      try await ctx.waitUntil("the grown card offers Picture in Picture where the icon was", timeout: 3) {
        p.frame("sidebar.nowPlaying.pip") != nil && p.frame("sidebar.nowPlaying.page") == nil
      }
      try await p.cardAtRest("grown video card settled")
      _ = ctx.capture(p.w, "now-playing-video")
      try await p.click("pip")
      try await ctx.waitUntil("the video goes to Picture in Picture", timeout: 8) { p.tab.liveState.isInPictureInPicture }
      ctx.expect(p.cardFrame() != nil, "the card stays: its controls still reach the video")
      try await ctx.waitUntil("the button now brings it back", timeout: 3) {
        p.frame("sidebar.nowPlaying.pipExit") != nil && p.frame("sidebar.nowPlaying.pip") == nil
      }
      try await p.click("pipExit")
      try await ctx.waitUntil("and comes back from it", timeout: 8) { !p.tab.liveState.isInPictureInPicture }

      // Out again, then ✕: the video stops, its Picture in
      // Picture closes, the card goes; nothing opens it again.
      try await p.click("pip")
      try await ctx.waitUntil("in Picture in Picture again", timeout: 8) { p.tab.liveState.isInPictureInPicture }
      try await p.click("close")
      try await ctx.waitUntil("✕ closes Picture in Picture", timeout: 8) { !p.tab.liveState.isInPictureInPicture }
      try await ctx.waitUntil("the card goes", timeout: 5) { p.cardFrame() == nil }
      try await ctx.waitUntil("and the video stops", timeout: 5) { await p.result("paused") == .bool(true) }
      _ = await ctx.poll(timeout: 1.5) { p.tab.liveState.isInPictureInPicture }
      ctx.expect(!p.tab.liveState.isInPictureInPicture, "nothing opened it again")
    }

    // Picture in Picture from favorites and from full screen. The command (its
    // shortcut) from a page's full-screen video window, then from a mini-window (a favorite popped out), whose page isn't
    // the main pane's.
    s.test("now playing: Picture in Picture from a page's full screen leaves it and floats over every Space; from a mini-window it's for the mini-window's page",
           requires: web.union([.foreground])) { ctx in
      let p = try await NowPlayingScene(ctx, path: "/media/fullscreen.html")
      let app = p.app, tab = p.tab, tabID = p.tab.id
      @MainActor func pipWindows() -> [NSWindow] {
        NSApp.windows.filter { $0.isVisible && $0.level == .floating && NSStringFromClass(type(of: $0)).contains("NativeWidgetMac") }
      }
      ctx.onCleanup {
        if tab.liveState.isInPictureInPicture { app.runtime.browser(for: tab)?.exitPictureInPicture() }
        if tab.liveState.isFullscreen { app.runtime.browser(for: tab)?.exitFullscreen() }
        app.effects.miniWindows.close(tabID: tabID)
      }
      try await ctx.waitUntil("the video plays", timeout: 8) { tab.liveState.hasVideo }
      _ = try await ctx.js(p.browser, "document.getElementById('video-fs').click(), true", userGesture: true)
      try await ctx.waitUntil("the video in its full-screen window", timeout: 10) {
        tab.liveState.inFullscreenWindow && AppState.pageIsInFullScreenWindow(tab)
      }
      let fullScreen = try ctx.unwrap(NSApp.windows.first { $0.isVisible && ($0 as? HTMLFullscreenWindow)?.tabID == tabID }, "the video's full-screen window")
      try await self.windowAtRest(ctx, "fullscreen video window settled", in: fullScreen)
      app.commandSystem?.env.run(.togglePipInMainPage, keyboardShortcut: true)
      try await ctx.waitUntil("Picture in Picture opens, out of full screen", timeout: 12) {
        tab.liveState.isInPictureInPicture && !tab.liveState.isFullscreen && !AppState.pageIsInFullScreenWindow(tab)
      }
      try await ctx.waitUntil("its window floats", timeout: 3) { !pipWindows().isEmpty }
      let floating = pipWindows()
      ctx.expect(floating.allSatisfy { $0.collectionBehavior.contains(.fullScreenAuxiliary) && $0.collectionBehavior.contains(.canJoinAllSpaces) },
                 "over full-screen Spaces too", floating.map { "\($0.collectionBehavior.rawValue)" }.joined(separator: " "))
      app.commandSystem?.env.run(.togglePipInMainPage, keyboardShortcut: true)
      try await ctx.waitUntil("and back", timeout: 8) { !tab.liveState.isInPictureInPicture }

      // In a mini-window, with the main pane on another page: the command is for the mini-window's page.
      try await p.leave()
      await p.d.e2eOpenMiniWindow(tabID: p.id)
      try await ctx.waitUntil("in a mini-window", timeout: 5) { p.d.e2eMiniWindow(tabID: p.id) != nil }
      let mini = try ctx.unwrap(p.d.e2eMiniWindow(tabID: p.id), "the mini-window")
      try await ctx.env.ensureForeground(mini)
      try await ctx.waitUntil("the mini-window is key", timeout: 5) { mini.isKeyWindow && app.miniWindowTabID == tabID }
      app.commandSystem?.env.run(.togglePipInMainPage, keyboardShortcut: true)
      try await ctx.waitUntil("the mini-window's video goes to Picture in Picture", timeout: 8) { tab.liveState.isInPictureInPicture }
      app.commandSystem?.env.run(.togglePipInMainPage, keyboardShortcut: true)
      try await ctx.waitUntil("and back", timeout: 8) { !tab.liveState.isInPictureInPicture }
    }

    s.test("now playing: ⌘T in a video's full screen leaves it as leaving full screen and then switching pages does: it floats",
           timeout: 120, requires: web.union([.foreground])) { ctx in
      let p = try await NowPlayingScene(ctx, query: ["mode": "video"])
      _ = AutoPictureInPictureScene(ctx, p.app)
      ctx.onCleanup {
        p.app.commandSystem?.env.modals.dismiss()
        if p.tab.liveState.isInPictureInPicture { p.browser.exitPictureInPicture() }
        if p.browser.state.isFullscreen { p.browser.exitFullscreen(); await ctx.sleep(1) }
      }
      try await p.play()
      try await ctx.waitUntil("the video plays", timeout: 5) { p.tab.liveState.mediaSession?.hasVideo == true }
      _ = try await ctx.js(p.browser, "document.querySelector('video').requestFullscreen(), true", userGesture: true)
      try await ctx.waitUntil("the video in its full-screen window", timeout: 10) { p.d.e2eHTMLFullscreenWindow(tabID: p.id) != nil }
      let video = try ctx.unwrap(p.d.e2eHTMLFullscreenWindow(tabID: p.id), "video window")
      try await ctx.waitUntil("in full screen", timeout: 8) { video.styleMask.contains(.fullScreen) && video.isKeyWindow }
      await ctx.sleep(1)
      try await FullscreenNewPage.expectNewPage(ctx, p.app, p.w, leaving: p.tab, from: video)
      try await ctx.waitUntil("the video floats", timeout: 8) { p.tab.liveState.isInPictureInPicture }
    }

    s.test("now playing: the player is the sidebar's last card, under the update card, level with the workspace column's last tile, whole at the narrowest and the widest sidebar; hidden with the sidebar it comes back out with it",
           requires: web) { ctx in
      let p = try await NowPlayingScene(ctx)
      let app = p.app
      let previousUpdate = app.readyUpdateVersion, previousNote = app.crashNote, sidebarLayout = E2ESidebarLayout(app.layout)
      app.readyUpdateVersion = nil
      app.crashNote = nil
      ctx.onCleanup {
        app.readyUpdateVersion = previousUpdate
        app.crashNote = previousNote
        sidebarLayout.restore(app.layout)
      }
      try await p.play()
      try await p.leave()
      _ = try await p.waitForCard()
      // The workspace column's last tile: All workspaces, under Dew's own (the Workspaces sheet's).
      @MainActor func tile() -> NSRect? { p.frame("sidebar.allWorkspaces") }
      for width in [LayoutState.minLeftPanelWidth, LayoutState.maxLeftPanelWidth] {
        app.layout.leftPanelWidth = width
        try await ctx.waitUntil("the sidebar is \(Int(width)) pt", timeout: 3) { p.frame("sidebar").map { abs($0.maxX - width) < 0.5 } == true }
        try await p.cardAtRest("sidebar \(Int(width)) pt settled")
        let card = try ctx.unwrap(p.cardFrame(), "the card at \(Int(width)) pt")
        let sidebar = try ctx.unwrap(p.frame("sidebar"), "sidebar")
        ctx.expect(card.maxX <= sidebar.maxX - 7.5, "\(Int(width)) pt: the card ends inside the sidebar", "\(card) in \(sidebar)")
        var last: CGFloat = card.minX
        for id in ["previous", "play", "next", "mute"] {
          let part = try ctx.unwrap(p.frame("sidebar.nowPlaying.\(id)"), "\(id) at \(Int(width)) pt")
          ctx.expect(card.insetBy(dx: -0.5, dy: -0.5).contains(part) && part.minX >= last - 0.5, "\(Int(width)) pt: \(id) whole and in order",
                     "\(part) in \(card)")
          last = part.maxX
        }
        // Previous, play / pause and next stand together in the card's middle wherever the sidebar is wide enough for
        // that beside the speaker; narrower, in the middle of the room beside it.
        let play = try ctx.unwrap(p.frame("sidebar.nowPlaying.play"), "play"), mute = try ctx.unwrap(p.frame("sidebar.nowPlaying.mute"), "mute")
        ctx.expect(abs(play.midX - card.midX) < 1, "\(Int(width)) pt: play / pause is in the card's middle", "play \(play.midX), card \(card.midX)")
        ctx.expect(abs(mute.maxX - (card.maxX - NowPlayingCard.sideInset)) < 1, "\(Int(width)) pt: the speaker is at the row's end", "\(mute) in \(card)")
        ctx.expect(abs(card.height - NowPlayingCard.restHeight) < 0.5, "\(Int(width)) pt: one row at rest", "\(card.height) pt")
        // With the workspace row there's no tile to be level with.
        if !app.workspaceRow.isOn, let tile = tile() {
          ctx.expect(abs(card.minY - tile.minY) < 0.5, "\(Int(width)) pt: the card ends level with the tile", "card \(card.minY), tile \(tile.minY)")
        }
        _ = ctx.capture(p.w, "now-playing-\(Int(width))pt")
      }

      app.readyUpdateVersion = "9.9.9"
      try await ctx.waitUntil("the update card shows", timeout: 3) { p.frame("sidebar.updateReady") != nil }
      try await p.cardAtRest("update card above player settled")
      let card = try ctx.unwrap(p.cardFrame(), "the player"), update = try ctx.unwrap(p.frame("sidebar.updateReady"), "the update card")
      ctx.expect(abs(update.minY - card.maxY - 8) < 0.5, "the update card sits 8 pt above the player", "update \(update), player \(card)")
      if !app.workspaceRow.isOn, let tile = tile() {
        ctx.expect(abs(card.minY - tile.minY) < 0.5, "the player is last, level with the tile", "card \(card.minY), tile \(tile.minY)")
      }
      _ = ctx.capture(p.w, "now-playing-under-update-card")
      app.readyUpdateVersion = nil

      // Hidden: the card leaves the window with the sidebar, and is in it again when the sidebar comes back.
      let layout = app.layout
      let (floating, shown) = (layout.leftPanelFloatingEnabled, layout.showLeftPanel)
      ctx.onCleanup {
        layout.leftPanelFloatingEnabled = floating
        layout.showLeftPanel = shown
      }
      layout.leftPanelFloatingEnabled = true
      withAppAnimation(.fastSnap) { layout.showLeftPanel = false }
      try await ctx.waitUntil("the sidebar is hidden, the card with it", timeout: 4) { (p.cardFrame()?.maxX ?? 0) <= 0.5 }
      ctx.expect(app.nowPlaying.card != nil, "the page still has its card")
      withAppAnimation(.fastSnap) { layout.showLeftPanel = true }
      try await ctx.waitUntil("back out with the sidebar", timeout: 4) { (p.cardFrame()?.minX ?? -1) >= 0 }
      try await p.cardAtRest("floating panel back out")
      _ = ctx.capture(p.w, "now-playing-floating-panel")
    }

    // Automatic Picture in Picture (`AutoPictureInPictureController`). Its window shows on every desktop: only with the
    // app in front.
    s.test("auto picture in picture: a video playing with sound floats when its page is left and comes back with it; a quick hop, the person's own, the setting off, a muted page and one already floating float nothing more",
           timeout: 120, requires: web.union([.foreground])) { ctx in
      let p = try await NowPlayingScene(ctx, query: ["mode": "video"])
      let pips = AutoPictureInPictureScene(ctx, p.app)
      ctx.onCleanup { if p.tab.liveState.isInPictureInPicture { p.browser.exitPictureInPicture() } }
      try await p.play()
      try await ctx.waitUntil("the session is a video's", timeout: 5) { p.tab.liveState.mediaSession?.hasVideo == true }
      try await p.leave()
      try await ctx.waitUntil("the video floats by itself", timeout: 6) { p.tab.liveState.isInPictureInPicture }
      try await ctx.waitUntil("its window is on screen", timeout: 3) { !pips.onScreen().isEmpty }
      ctx.expectEqual(await p.result("paused"), .bool(false), "and plays on")
      if let fw = pips.windows().first { try await self.windowAtRest(ctx, "auto-pip window settled", in: fw) }
      try await self.windowAtRest(ctx, "main window settled", in: p.w)
      if let screen = p.w.screen { _ = ctx.captureScreen(screen, "auto-pip-chromium") }
      try await p.back()
      try await ctx.waitUntil("coming back closes it", timeout: 6) { !p.tab.liveState.isInPictureInPicture }
      _ = await ctx.poll(timeout: 0.5) { await p.result("paused") != .bool(false) }
      ctx.expectEqual(await p.result("paused"), .bool(false), "the video plays on in the page")

      // Away and back before the delay: nothing floats.
      await p.d.e2eSelectTab(id: p.other)
      // quick-hop dwell shorter than AutoPictureInPicture.delay.
      await ctx.sleep(0.1)
      try await p.back()
      await pips.expectNone(p.tab, "a quick hop floats nothing")

      // The person's own stays when they come back: only Dew's closes.
      p.browser.togglePictureInPicture()
      try await ctx.waitUntil("the person's own Picture in Picture", timeout: 6) { p.tab.liveState.isInPictureInPicture }
      try await p.leave()
      _ = await ctx.poll(timeout: 1) { !p.tab.liveState.isInPictureInPicture }
      try await p.back()
      _ = await ctx.poll(timeout: 1) { !p.tab.liveState.isInPictureInPicture }
      ctx.expect(p.tab.liveState.isInPictureInPicture, "the person's own is still open after coming back")
      p.browser.exitPictureInPicture()
      try await ctx.waitUntil("closed", timeout: 6) { !p.tab.liveState.isInPictureInPicture }

      // The setting off.
      p.app.setBoolPreference(.automaticPictureInPicture, false)
      try await p.leave()
      await pips.expectNone(p.tab, "with the setting off nothing floats")
      try await p.back()
      p.app.setBoolPreference(.automaticPictureInPicture, true)

      // Muted in Dew.
      p.browser.setAudioMuted(true)
      try await ctx.waitUntil("the page is muted", timeout: 5) { p.tab.liveState.isMuted }
      try await p.leave()
      await pips.expectNone(p.tab, "a muted page floats nothing")
      try await p.back()
      p.browser.setAudioMuted(false)
      try await ctx.waitUntil("heard again", timeout: 5) { !p.tab.liveState.isMuted }

      // One already floating stays: a second video left playing floats nothing and doesn't take its place.
      let q = try await NowPlayingScene(ctx, query: ["mode": "video"], workspace: p.tree.ws, other: p.other)
      ctx.onCleanup { if q.tab.liveState.isInPictureInPicture { q.browser.exitPictureInPicture() } }
      try await p.leave()
      try await ctx.waitUntil("the first floats", timeout: 6) { p.tab.liveState.isInPictureInPicture }
      await q.d.e2eSelectTab(id: q.id)
      try await q.play()
      try await ctx.waitUntil("the second's session is a video's", timeout: 5) { q.tab.liveState.mediaSession?.hasVideo == true }
      try await q.leave()
      await pips.expectNone(q.tab, "the second floats nothing")
      ctx.expect(p.tab.liveState.isInPictureInPicture, "the first still floats")
    }

    // The page's block holds for the page's own request, as in Chrome; Dew's command and its automatic float go past it
    // (Chromium patch 0118), as on a WebKit page. Never the page's larger muted loop, nor a frame's video.
    for (name, query, error) in [("its video marked disablePictureInPicture", ["mark": "1", "frame": "1"], "InvalidStateError"),
                                 ("its permissions policy without Picture in Picture", ["pip": "off"], "SecurityError")] {
      s.test("auto picture in picture: a page that blocks it, \(name): Dew's toggle and leaving the page float the video, the page's own request is still refused",
             timeout: 90, requires: web.union([.foreground])) { ctx in
        try ctx.requireChromiumPatch("0118", "0118 (Dew floats a video its page blocks)")
        let p = try await NowPlayingScene(ctx, path: "/media/pip-blocked.html", query: query)
        let pips = AutoPictureInPictureScene(ctx, p.app)
        ctx.onCleanup { if p.tab.liveState.isInPictureInPicture { p.browser.exitPictureInPicture() } }
        try await p.play()
        try await ctx.waitUntil("the page shows a video", timeout: 5) { p.tab.liveState.hasVideo }
        @MainActor func expectOwnRequestRefused(_ when: String) async throws {
          _ = try await ctx.js(p.browser, "document.getElementById('own').click(), true", userGesture: true)
          _ = await ctx.poll(timeout: 3) { await p.result("own") == .string(error) }
          ctx.expectEqual(await p.result("own"), .string(error), "the page's own request is refused \(when)")
        }
        try await expectOwnRequestRefused("before Dew's")

        p.browser.togglePictureInPicture()
        try await ctx.waitUntil("Dew's toggle floats it", timeout: 6) { p.tab.liveState.isInPictureInPicture }
        try await ctx.waitUntil("its window is on screen", timeout: 3) { !pips.onScreen().isEmpty }
        _ = await ctx.poll(timeout: 1) { await p.result("floating") == .string("a") }  // its event comes a moment after
        ctx.expectEqual(await p.result("floating"), .string("a"), "the main video, not the muted loop")
        ctx.expectEqual(await p.result("paused"), .bool(false), "and plays on")
        ctx.expectEqual(try await ctx.js(p.browser, "'__dewFloatVideo' in window"), .bool(false), "nothing of Dew's is left in the page")
        if query["mark"] != nil {
          _ = try await ctx.js(p.browser, "document.getElementById('a').setAttribute('disablepictureinpicture', ''), true")
          let closed = await ctx.poll(timeout: 1) { !p.tab.liveState.isInPictureInPicture }
          ctx.expect(!closed, "marked again by its player, it stays afloat")
        }
        p.browser.togglePictureInPicture()
        try await ctx.waitUntil("and back", timeout: 6) { !p.tab.liveState.isInPictureInPicture }
        try await expectOwnRequestRefused("after Dew's")

        try await p.leave()
        try await ctx.waitUntil("the video floats by itself", timeout: 6) { p.tab.liveState.isInPictureInPicture }
        ctx.expectEqual(await p.result("floating"), .string("a"), "the main video again")
        if let screen = p.w.screen { _ = ctx.captureScreen(screen, "auto-pip-blocked-" + (query["pip"] == nil ? "marked" : "policy")) }
        try await p.back()
        try await ctx.waitUntil("coming back closes it", timeout: 6) { !p.tab.liveState.isInPictureInPicture }
      }
    }

    // A YouTube player in an article: the page's own document has no video, the frame of the other site does.
    s.test("auto picture in picture: a player in another site's frame: Dew's toggle floats it and puts it back, and so does leaving the page and coming back, though the page plays a sound of its own",
           timeout: 90, requires: web.union([.foreground])) { ctx in
      try ctx.requireChromiumPatch("0118", "0118 (Dew floats a video its page blocks)")
      let p = try await NowPlayingScene(ctx, path: "/media/session-frame.html", query: ["mode": "video"])
      let pips = AutoPictureInPictureScene(ctx, p.app)
      ctx.onCleanup { if p.tab.liveState.isInPictureInPicture { p.browser.exitPictureInPicture() } }
      _ = try await ctx.js(p.browser, "document.getElementById('own').click(), true", userGesture: true)
      try await ctx.waitUntil("the page's own tone plays", timeout: 8) { await p.result("ownPaused") == .bool(false) }
      try await ctx.waitUntil("the frame's page is ready", timeout: 8) { await p.result("frame.paused") == .bool(true) }
      ctx.expectEqual(p.browser.runScript("document.getElementById('play').click()", inFramesWhere: { $0.path == "/media/session.html" }), 1,
                      "play asked of the frame alone")
      try await ctx.waitUntil("the frame's video is the page's", timeout: 8) {
        p.tab.liveState.hasVideo && p.tab.liveState.mediaSession?.isPlaying == true
      }

      p.browser.togglePictureInPicture()
      try await ctx.waitUntil("Dew's toggle floats it", timeout: 6) { p.tab.liveState.isInPictureInPicture }
      try await ctx.waitUntil("its window is on screen", timeout: 3) { !pips.onScreen().isEmpty }
      ctx.expectEqual(await p.result("frame.paused"), .bool(false), "and plays on")
      p.browser.togglePictureInPicture()
      try await ctx.waitUntil("and back", timeout: 6) { !p.tab.liveState.isInPictureInPicture }

      try await p.leave()
      try await ctx.waitUntil("the video floats by itself", timeout: 6) { p.tab.liveState.isInPictureInPicture }
      try await p.back()
      try await ctx.waitUntil("coming back closes it", timeout: 6) { !p.tab.liveState.isInPictureInPicture }
    }

    // An article's own video floats and is paused while a player in a frame goes on: the button puts the article's back.
    s.test("auto picture in picture: a player in another site's frame never takes the place of the page's own: out of Picture in Picture stays out, and the paused video goes before it",
           timeout: 60, requires: web.union([.foreground])) { ctx in
      let p = try await NowPlayingScene(ctx, path: "/media/pip-blocked.html", query: ["frame": "1"])
      ctx.onCleanup { if p.tab.liveState.isInPictureInPicture { p.browser.exitPictureInPicture() } }
      try await p.play()
      p.browser.togglePictureInPicture()
      try await ctx.waitUntil("the page's own video floats", timeout: 6) { p.tab.liveState.isInPictureInPicture }
      _ = await ctx.poll(timeout: 1) { await p.result("floating") == .string("a") }
      ctx.expectEqual(await p.result("floating"), .string("a"), "the page's own")
      _ = try await ctx.js(p.browser, "document.getElementById('a').pause(), true")
      try await ctx.waitUntil("paused", timeout: 5) { await p.result("paused") == .bool(true) }
      p.browser.togglePictureInPicture()
      try await ctx.waitUntil("and back", timeout: 6) { !p.tab.liveState.isInPictureInPicture }
      let again = await ctx.poll(timeout: 1.5) { p.tab.liveState.isInPictureInPicture }
      ctx.expect(!again, "nothing else floats")
      // The frame's player muted, as an ad's: the page's own paused video goes.
      _ = p.browser.runScript("document.querySelectorAll('video').forEach(v => { v.muted = true; v.play(); })", inFramesWhere: { $0.path == "/media/session.html" })
      await ctx.sleep(0.5)  // the frame's report of what plays reaches the app
      p.browser.togglePictureInPicture()
      try await ctx.waitUntil("a video floats", timeout: 6) { p.tab.liveState.isInPictureInPicture }
      _ = await ctx.poll(timeout: 1) { await p.result("floating") == .string("a") }
      ctx.expectEqual(await p.result("floating"), .string("a"), "the page's own, though paused")
    }

    s.test("auto picture in picture: with Dew hidden, the floating video closed by its close button or by its page leaves Dew running",
           timeout: 60, requires: web.union([.foreground])) { ctx in
      let p = try await NowPlayingScene(ctx, query: ["mode": "video"])
      let pips = AutoPictureInPictureScene(ctx, p.app)
      ctx.onCleanup { if p.tab.liveState.isInPictureInPicture { p.browser.exitPictureInPicture() } }
      ctx.onCleanup { if NSApp.isHidden { NSApp.unhide(nil) } }
      for way in ["its close button", "its page"] {
        try await p.play()
        try await ctx.waitUntil("the session is a video's", timeout: 5) { p.tab.liveState.mediaSession?.hasVideo == true }
        let other = try await CoverWindow(ctx, NSRect(x: p.w.frame.minX, y: p.w.frame.minY, width: 200, height: 150))
        NSApp.hide(nil)
        try await ctx.waitUntil("\(way): the video floats while Dew is hidden", timeout: 8) {
          NSApp.isHidden && p.tab.liveState.isInPictureInPicture && !pips.onScreen().isEmpty
        }
        let float = try ctx.unwrap(pips.windows().first, "the floating window")
        try await self.windowAtRest(ctx, "\(way): the float settled", in: float)
        if way == "its close button" {
          // At its top right (Chromium 158); the float's controls come up under the pointer.
          let close = NSPoint(x: float.frame.maxX - 17, y: float.frame.maxY - 17)
          await FloatMouse.move(to: close)
          await ctx.sleep(0.6)
          await FloatMouse.click(at: close)
        } else {
          _ = try await ctx.js(p.browser, "document.exitPictureInPicture().then(() => 1)")
        }
        try await ctx.waitUntil("\(way) closes it", timeout: 5) { !p.tab.liveState.isInPictureInPicture && pips.windows().isEmpty }
        // It was the last window on screen: AppKit asks right after whether Dew should quit, and a quit ends the run here.
        await ctx.sleep(1.5)
        ctx.expect(NSApp.isHidden && !p.app.isClosed, "\(way): Dew runs on, hidden, its browser window open")
        other.close()
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
        p.w.makeKeyAndOrderFront(nil)
        try await ctx.waitUntil("\(way): Dew back with its window", timeout: 5) { NSApp.isActive && p.w.isVisible && p.w.isKeyWindow }
      }
    }

    s.test("auto picture in picture: going to another workspace, minimizing the window or the page's mini-window, or hiding Dew floats it on screen, and quit takes it away with Dew; the page closed floats nothing",
           timeout: 120, requires: web.union([.foreground])) { ctx in
      let p = try await NowPlayingScene(ctx, query: ["mode": "video"])
      let pips = AutoPictureInPictureScene(ctx, p.app)
      ctx.onCleanup { if p.tab.liveState.isInPictureInPicture { p.browser.exitPictureInPicture() } }
      try await p.play()
      try await ctx.waitUntil("the session is a video's", timeout: 5) { p.tab.liveState.mediaSession?.hasVideo == true }

      // Another workspace, and back to this one.
      let elsewhere = try await ctx.workspace(p.d, "Elsewhere", tree: [("x", [])], urls: [try ctx.fixture("/tab", ["n": "x"])])
      ctx.onCleanup { await p.d.e2eDeleteWorkspace(id: elsewhere.ws) }
      await p.d.e2eSelectWorkspace(id: elsewhere.ws)
      try await ctx.waitUntil("the video floats from another workspace", timeout: 6) { p.tab.liveState.isInPictureInPicture }
      await p.d.e2eSelectWorkspace(id: p.tree.ws)
      try await p.back()
      try await ctx.waitUntil("back in its workspace it closes", timeout: 6) { !p.tab.liveState.isInPictureInPicture }

      // Minimized, and out of the Dock.
      p.w.miniaturize(nil)
      ctx.onCleanup { if p.w.isMiniaturized { p.w.deminiaturize(nil) } }
      try await ctx.waitUntil("the video floats from the minimized window", timeout: 8) { p.tab.liveState.isInPictureInPicture }
      try await ctx.waitUntil("its window is on screen", timeout: 3) { !pips.onScreen().isEmpty }
      p.w.deminiaturize(nil)
      try await ctx.waitUntil("the window back, it closes", timeout: 8) { !p.tab.liveState.isInPictureInPicture }
      p.w.makeKeyAndOrderFront(nil)

      // Dew hidden (⌘H): the video floats, its window stays on screen while Dew is hidden, and closes when Dew is back.
      NSApp.hide(nil)
      ctx.onCleanup { if NSApp.isHidden { NSApp.unhide(nil) } }
      try await ctx.waitUntil("the video floats while Dew is hidden", timeout: 6) { p.tab.liveState.isInPictureInPicture }
      try await ctx.waitUntil("its window is on screen while Dew is hidden", timeout: 3) { NSApp.isHidden && !pips.onScreen().isEmpty }
      NSApp.unhide(nil)
      NSApp.activate(ignoringOtherApps: true)
      p.w.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("Dew back, it closes", timeout: 6) { !p.tab.liveState.isInPictureInPicture }

      // Quit: the floating window goes with Dew's own hide again (`leaveScreenForQuit`'s first step, then its hide).
      try await p.leave()
      try await ctx.waitUntil("the video floats from another page", timeout: 6) { p.tab.liveState.isInPictureInPicture }
      try await ctx.waitUntil("its window is on screen", timeout: 3) { !pips.onScreen().isEmpty }
      AppDelegate.letFloatingWindowsHideWithDew()
      NSApp.hide(nil)
      try await ctx.waitUntil("at quit's hide the floating window goes with Dew", timeout: 3) { NSApp.isHidden && pips.onScreen().isEmpty }
      NSApp.unhide(nil)
      NSApp.activate(ignoringOtherApps: true)
      p.w.makeKeyAndOrderFront(nil)
      try await p.back()
      try await ctx.waitUntil("back on its page, it closes", timeout: 6) { !p.tab.liveState.isInPictureInPicture }

      // In a mini-window: minimized, it floats; out of the Dock, it closes.
      p.app.effects.openInMiniWindow(p.tab)
      ctx.onCleanup { if p.app.effects.miniWindows.window(for: p.tab.id) != nil { p.app.effects.closeMiniWindow(p.tab) } }
      try await ctx.waitUntil("the page's mini-window", timeout: 6) { p.app.effects.miniWindows.window(for: p.tab.id) != nil }
      let mini = try ctx.unwrap(p.app.effects.miniWindows.window(for: p.tab.id), "the mini-window")
      await pips.expectNone(p.tab, "moving into a mini-window floats nothing: it's still shown")
      mini.miniaturize(nil)
      try await ctx.waitUntil("the video floats from the minimized mini-window", timeout: 8) { p.tab.liveState.isInPictureInPicture }
      try await ctx.waitUntil("its window is on screen", timeout: 3) { !pips.onScreen().isEmpty }
      mini.deminiaturize(nil)
      try await ctx.waitUntil("the mini-window back, it closes", timeout: 8) { !p.tab.liveState.isInPictureInPicture }
      p.app.effects.closeMiniWindow(p.tab)
      try await ctx.waitUntil("the page back in the main window", timeout: 6) { p.app.effects.miniWindows.window(for: p.tab.id) == nil }

      // Closed while playing: nothing floats.
      await p.d.e2eCloseTab(id: p.id)
      _ = await ctx.poll(timeout: 1.5) { !pips.windows().isEmpty }
      ctx.expect(pips.windows().isEmpty, "closing the page floats nothing")
    }

    // Out of sight: another app's window over the video or over the whole window, then back to Dew.
    s.test("auto picture in picture: another app's window over the video (at once or moved there later) or the whole window floats it after half a second and coming back to Dew closes it; a window over a corner, a glance away or Mission Control floats nothing",
           timeout: 150, requires: web.union([.foreground])) { ctx in
      let p = try await NowPlayingScene(ctx, query: ["mode": "video"])
      let pips = AutoPictureInPictureScene(ctx, p.app)
      ctx.onCleanup { if p.tab.liveState.isInPictureInPicture { p.browser.exitPictureInPicture() } }
      try await p.play()
      try await ctx.waitUntil("the session is a video's", timeout: 5) { p.tab.liveState.mediaSession?.hasVideo == true }
      let video = try await pips.videoOnScreen(p.browser, id: "a")
      @MainActor func backToDew() async throws {
        NSApp.activate(ignoringOtherApps: true)
        p.w.makeKeyAndOrderFront(nil)
        try await ctx.waitUntil("Dew in front again", timeout: 5) { NSApp.isActive }
      }

      // Another app's window over the video for a moment, then moved off (that app still in front): a look at the float's
      // due time finds the video in sight again, nothing floats.
      var cover = try await CoverWindow(ctx, video.insetBy(dx: -20, dy: -20))
      // Off as soon as it's found over the video, before the float's due time (half a second after the switch).
      let controller = try ctx.unwrap(p.app.services.autoPictureInPicture, "the Automatic Picture in Picture controller")
      let found = await ctx.poll(timeout: 0.35, interval: 0.02) {
        controller.outOfSight.waiting.contains(p.tab.id) || controller.outOfSight.ids.contains(p.tab.id)
      }
      try ctx.require(found, "the window over the video is found before it moves off")
      cover.move(to: NSPoint(x: p.w.frame.maxX + 40, y: video.minY))
      await pips.expectNone(p.tab, "a window that passed over the video floats nothing", wait: 2.5)
      cover.close()
      try await backToDew()

      // A small window over a corner of the video: it's still seen.
      cover = try await CoverWindow(ctx, NSRect(x: video.maxX - video.width * 0.3, y: video.minY, width: video.width * 0.3 + 40,
                                                    height: video.height * 0.5))
      await pips.expectNone(p.tab, "a window over a corner floats nothing", wait: 2.5)
      cover.close()
      try await backToDew()

      // Over the video, the window around it still seen: it floats.
      cover = try await CoverWindow(ctx, video.insetBy(dx: -20, dy: -20))
      try await ctx.waitUntil("the covered video floats", timeout: 5) { p.tab.liveState.isInPictureInPicture }
      try await ctx.waitUntil("its window is on screen", timeout: 3) { !pips.onScreen().isEmpty }
      ctx.expect(p.w.occlusionState.contains(.visible), "the window itself still shows")
      if let fw = pips.windows().first { try await self.windowAtRest(ctx, "covered float settled", in: fw) }
      pips.systemScreenshot("auto-pip-covered-chromium")
      // The other app's window moved off the video, that app still in front: it floats on until Dew is in front.
      cover.move(to: NSPoint(x: p.w.frame.maxX + 40, y: video.minY))
      _ = await ctx.poll(timeout: 1.5) { NSApp.isActive || !p.tab.liveState.isInPictureInPicture }
      ctx.expect(!NSApp.isActive && p.tab.liveState.isInPictureInPicture, "the other app's window moved off, it floats on")
      try await backToDew()
      try await ctx.waitUntil("back in Dew it closes", timeout: 5) { !p.tab.liveState.isInPictureInPicture }
      cover.close()

      // Over the whole window.
      cover = try await CoverWindow(ctx, p.w.frame.insetBy(dx: -20, dy: -20))
      try await ctx.waitUntil("the hidden window's video floats", timeout: 5) { p.tab.liveState.isInPictureInPicture }
      cover.close()
      try await backToDew()
      try await ctx.waitUntil("back in Dew it closes", timeout: 5) { !p.tab.liveState.isInPictureInPicture }

      // A glance: another app over everything and straight back.
      cover = try await CoverWindow(ctx, p.w.frame.insetBy(dx: -20, dy: -20))
      try await backToDew()
      cover.close()
      await pips.expectNone(p.tab, "a glance away floats nothing", wait: 2)

      // Another app in front with the video uncovered, then its window moved over the video: the read once a second finds
      // it, and the video floats. Where the video is now: the test page's log above it has grown, and the page is asked
      // again when the window over it changes.
      let later = try await pips.videoOnScreen(p.browser, id: "a")
      cover = try await CoverWindow(ctx, NSRect(x: p.w.frame.maxX + 40, y: later.minY - 20, width: later.width + 40,
                                                height: later.height + 40))
      await pips.expectNone(p.tab, "the video still in sight floats nothing", wait: 1.5)
      cover.move(to: NSPoint(x: later.minX - 20, y: later.minY - 20))
      try await ctx.waitUntil("a window moved over the video later floats it", timeout: 5) { p.tab.liveState.isInPictureInPicture }
      try await ctx.waitUntil("its window is on screen", timeout: 3) { !pips.onScreen().isEmpty }
      try await backToDew()
      try await ctx.waitUntil("back in Dew it closes", timeout: 5) { !p.tab.liveState.isInPictureInPicture }
      cover.close()

      // Mission Control shows every window: nothing floats.
      let missionControl = URL(fileURLWithPath: "/System/Applications/Mission Control.app")
      NSWorkspace.shared.open(missionControl)
      _ = await ctx.poll(timeout: 2.5) { p.tab.liveState.isInPictureInPicture }
      ctx.log("Mission Control: active \(NSApp.isActive), window visible \(p.w.occlusionState.contains(.visible))")
      ctx.expect(!p.tab.liveState.isInPictureInPicture, "Mission Control floats nothing")
      NSWorkspace.shared.open(missionControl)
      // macOS Mission Control exit animation settle.
      await ctx.sleep(1.5)
      try await backToDew()
      if p.tab.liveState.isInPictureInPicture { p.browser.exitPictureInPicture() }
    }

    // The card follows the video out of sight, with the float: another app's window over it in the main window, or over
    // its mini-window.
    s.test("now playing: the card comes with the float when another app's window covers the video in the main window or a mini-window, stays with it while that window moves off or a click brings only the browser window forward, and goes when Dew is back; with the setting off a window covered whole shows none, as without it",
           timeout: 120, requires: web.union([.foreground])) { ctx in
      let p = try await NowPlayingScene(ctx, query: ["mode": "video"])
      let pips = AutoPictureInPictureScene(ctx, p.app)
      ctx.onCleanup { if p.tab.liveState.isInPictureInPicture { p.browser.exitPictureInPicture() } }
      try await p.play()
      try await ctx.waitUntil("the session is a video's", timeout: 5) { p.tab.liveState.mediaSession?.hasVideo == true }
      let video = try await pips.videoOnScreen(p.browser, id: "a")
      ctx.expect(p.app.nowPlaying.card?.id != p.tab.id, "no card for the page while its video is seen")
      @MainActor func backToDew() async throws {
        NSApp.activate(ignoringOtherApps: true)
        p.w.makeKeyAndOrderFront(nil)
        try await ctx.waitUntil("Dew in front again", timeout: 5) { NSApp.isActive }
      }

      // The card stays with the float, not with the cover: the other app's window moved off, that app still in front.
      @MainActor func stays(_ cover: CoverWindow, to point: NSPoint, _ what: String) async {
        cover.move(to: point)
        _ = await ctx.poll(timeout: 1.5) {
          NSApp.isActive || !p.tab.liveState.isInPictureInPicture || p.app.nowPlaying.card?.id != p.tab.id
        }
        ctx.expect(!NSApp.isActive && p.tab.liveState.isInPictureInPicture && p.app.nowPlaying.card?.id == p.tab.id,
                   "\(what): the window moved off, the card stays with the float")
      }

      var cover = try await CoverWindow(ctx, video.insetBy(dx: -20, dy: -20))
      pips.expectTogether(await pips.cardAndFloat(p), "another app's window over the video in the main window")
      ctx.expect(p.w.occlusionState.contains(.visible), "the window itself still shows")
      try await p.cardAtRest("covered video card settled")
      _ = ctx.capture(p.w, "now-playing-card-video-covered")
      await stays(cover, to: NSPoint(x: p.w.frame.maxX + 40, y: video.minY), "the main window")
      cover.close()
      try await backToDew()
      try await ctx.waitUntil("back in Dew, the card goes", timeout: 6) { p.app.nowPlaying.card == nil && p.cardFrame() == nil }
      if p.tab.liveState.isInPictureInPicture { p.browser.exitPictureInPicture() }

      // The setting off: the card is as without it, so even the whole window covered brings none.
      p.app.setBoolPreference(.automaticPictureInPicture, false)
      cover = try await CoverWindow(ctx, p.w.frame.insetBy(dx: -20, dy: -20))
      try await ctx.waitUntil("the window is covered whole", timeout: 5) { !p.w.occlusionState.contains(.visible) }
      _ = await ctx.poll(timeout: 2.5) { p.app.nowPlaying.card != nil }
      ctx.expect(p.app.nowPlaying.card == nil, "with the setting off, the window covered whole brings no card")
      cover.close()
      try await backToDew()

      // In a mini-window, the setting on: another app's window over the whole mini-window (its own occlusion says it's
      // unseen at once). The card comes with the float.
      p.app.setBoolPreference(.automaticPictureInPicture, true)
      await p.d.e2eOpenMiniWindow(tabID: p.id)
      try await ctx.waitUntil("the page shows in a mini-window", timeout: 5) {
        p.d.e2eMiniWindow(tabID: p.id) != nil && p.tab.liveState.miniWindowOnScreen
      }
      let mini = try ctx.unwrap(p.d.e2eMiniWindow(tabID: p.id), "the mini-window")
      let tabID = p.tab.id, app = p.app
      ctx.onCleanup { app.effects.miniWindows.close(tabID: tabID) }
      _ = await ctx.poll(timeout: 0.6) { p.app.nowPlaying.card != nil }
      ctx.expect(p.app.nowPlaying.card == nil, "no card while the mini-window shows")
      // The small mini-window's page wraps its text, and its log grows above the video: kept at the top of the page's view,
      // the video stays in sight there.
      _ = try await ctx.js(p.browser, "(() => { const a = document.getElementById('a'); a.style.position = 'fixed'; a.style.top = '0'; a.style.left = '0'; return true; })()")
      cover = try await CoverWindow(ctx, mini.frame.insetBy(dx: -20, dy: -20))
      pips.expectTogether(await pips.cardAndFloat(p), "another app's window over the mini-window")
      await stays(cover, to: NSPoint(x: mini.frame.maxX + 60, y: mini.frame.minY), "the mini-window")

      // Over most of its video again, a sliver of the mini-window still showing (no occlusion change, and nothing reads
      // while it floats), then a click in the browser window: only that window comes forward and the mini-window's page
      // is still out of sight, so the float and the card stay, with no gap.
      // The video sits at the top left of the page's view: the cover goes over all of it, the sliver on the mini-window's
      // right, past the video.
      let miniVideo = try await pips.videoOnScreen(p.browser, id: "a")
      let coverSize = mini.frame.insetBy(dx: -20, dy: -20).size
      let coverOrigin = NSPoint(x: mini.frame.minX - 20 - 60, y: min(mini.frame.minY - 20, miniVideo.minY - 10))
      ctx.expect(NSRect(origin: coverOrigin, size: coverSize).insetBy(dx: 5, dy: 5).contains(miniVideo),
                 "the video lies under the cover, clear of the sliver")
      cover.move(to: coverOrigin)
      try await ctx.waitUntil("the other app's window over the video", timeout: 2, poll: 0.05) {
        let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
        return list.contains { info in
          guard (info[kCGWindowOwnerPID as String] as? Int32) == cover.pid,
                let bounds = info[kCGWindowBounds as String] as? [String: Any],
                let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return false }
          return abs(rect.minX - coverOrigin.x) <= 4
        }
      }
      _ = await ctx.poll(timeout: 0.8) { !mini.occlusionState.contains(.visible) }
      ctx.expect(mini.occlusionState.contains(.visible), "a sliver of the mini-window still shows")
      let covered = NSRect(origin: coverOrigin, size: coverSize).insetBy(dx: -10, dy: -10)
      // In the sidebar, clear of its rows and card: the page's own place shows "Page open in mini-window", whose click
      // brings the page back.
      let w = p.w.frame
      let standIn = p.frame("content.poppedOutPlaceholder.\(p.tab.id.uuidString)").map { p.w.convertToScreen($0) } ?? .zero
      let spot = [NSPoint(x: w.minX + 100, y: w.midY), NSPoint(x: w.minX + 100, y: w.minY + w.height * 0.35)]
        .first { !covered.contains($0) && !mini.frame.insetBy(dx: -10, dy: -10).contains($0) && !standIn.contains($0) }
      await FloatMouse.click(at: try ctx.unwrap(spot, "a spot in the browser window clear of the mini-window and the cover"))
      let gap = await ctx.poll(timeout: 1.5, interval: 0.02) {
        !p.tab.liveState.isInPictureInPicture || p.app.nowPlaying.card?.id != p.tab.id
      }
      ctx.expect(NSApp.isActive, "the click brought Dew forward")
      ctx.expect(!gap, "a click in the browser window, the mini-window still covered: the float and the card stay, with no gap")
      cover.close()
      NSApp.activate(ignoringOtherApps: true)
      mini.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("back with the mini-window, the card goes", timeout: 6) { p.app.nowPlaying.card == nil }
    }

    // A float's buttons and a drag on it work from another app: Dew made active by the click isn't the person coming back,
    // and a float Dew closes waits for the mouse button.
    s.test("auto picture in picture: from another app the float's play / pause, back to tab, close and a drag work without the click counting as coming back, floated out of sight (partly or wholly covered) or on leaving the page; a click in the browser window, the Dock or back to tab is coming back, and a float closed under a drag closes on release",
           timeout: 300, requires: web.union([.foreground])) { ctx in
      let p = try await NowPlayingScene(ctx, query: ["mode": "video"])
      let pips = AutoPictureInPictureScene(ctx, p.app)
      ctx.onCleanup { if p.tab.liveState.isInPictureInPicture { p.browser.exitPictureInPicture() } }
      try await p.play()
      try await ctx.waitUntil("the session is a video's", timeout: 5) { p.tab.liveState.mediaSession?.hasVideo == true }
      @MainActor func paused() async -> Bool { (try? await ctx.js(p.browser, "document.getElementById('a').paused")) == .bool(true) }
      @MainActor func floating(_ what: String) async throws -> NSRect {
        try await ctx.waitUntil(what, timeout: 6) { p.tab.liveState.isInPictureInPicture && pips.windows().first != nil }
        if let fw = pips.windows().first { try await self.windowAtRest(ctx, "\(what) settled", in: fw) }
        return try await ctx.waitUntilSteady("\(what) frame steady", timeout: 2, interval: 0.05, consecutiveReads: 3) {
          pips.windows().first?.frame
        }
      }
      /// The float's frame now (it can settle after it shows).
      @MainActor func float() -> NSRect { pips.windows().first?.frame ?? .zero }
      /// Still floating, the browser window not the one with the keyboard.
      @MainActor func stillAway(_ what: String) {
        ctx.expect(p.tab.liveState.isInPictureInPicture && !pips.windows().isEmpty, "\(what): the video still floats")
        ctx.expect(NSApp.keyWindow !== p.w, "\(what): the browser window doesn't take the keyboard")
      }
      /// The float gone and the page no longer in Picture in Picture: never a page reporting it with no window.
      @MainActor func closed(_ what: String, within seconds: TimeInterval = 5) async {
        let gone = await ctx.poll(timeout: seconds, interval: 0.1) { !p.tab.liveState.isInPictureInPicture && pips.windows().isEmpty }
        ctx.expect(gone, what, "in Picture in Picture \(p.tab.liveState.isInPictureInPicture), float windows \(pips.windows().count)")
      }
      @MainActor func backToDew() async throws {
        NSApp.activate(ignoringOtherApps: true)
        p.w.makeKeyAndOrderFront(nil)
        try await ctx.waitUntil("Dew in front again", timeout: 5) { NSApp.isActive && NSApp.keyWindow === p.w }
      }
      // The float's controls (Chromium 158): back to tab and close at its top right, play / pause in its middle; a clear
      // spot of video a quarter in and a fifth down.
      func backToTab(_ f: NSRect) -> NSPoint { NSPoint(x: f.maxX - 40, y: f.maxY - 17) }
      func closeButton(_ f: NSRect) -> NSPoint { NSPoint(x: f.maxX - 17, y: f.maxY - 17) }
      func middle(_ f: NSRect) -> NSPoint { NSPoint(x: f.midX, y: f.midY) }
      func clear(_ f: NSRect) -> NSPoint { NSPoint(x: f.minX + f.width * 0.25, y: f.maxY - f.height * 0.22) }
      /// The pointer onto the control on the float as it is now (its controls come up under the pointer), the float
      /// captured as it's pressed, then the click and a moment for it to act.
      @MainActor func press(_ at: (NSRect) -> NSPoint, _ name: String) async {
        await FloatMouse.move(to: at(float()))
        await ctx.sleep(0.6)
        let point = at(float())
        await FloatMouse.move(to: point)
        if let w = pips.windows().first { _ = ctx.capture(w, "press-\(name)") }
        FloatMouse.post(.leftMouseDown, point)
        // 80 ms click hold
        try? await Task.sleep(nanoseconds: 80_000_000)
        FloatMouse.post(.leftMouseUp, point)
      }
      @MainActor func playPause(_ what: String) async {
        let before = await paused()
        await press(middle, what)
        let toggled = await ctx.poll(timeout: 3, interval: 0.1) { await paused() != before }
        let after = await paused()
        ctx.expect(toggled, "\(what): play / pause on the float reaches the page", "paused \(before) -> \(after)")
        _ = await ctx.poll(timeout: 0.6) { !p.tab.liveState.isInPictureInPicture || pips.windows().isEmpty || NSApp.keyWindow === p.w }
        stillAway(what)
      }
      /// Back to tab shows the page and brings Dew forward with its window (`BrowserWindows.bringPageForward`).
      @MainActor func backToTabWorks(_ what: String) async {
        await press(backToTab, "\(what) back to tab")
        await closed("\(what): back to tab closes the float")
        ctx.expect(await ctx.poll(timeout: 3, interval: 0.05) { p.d.e2eActiveTabID() == p.id }, "\(what): back to tab shows the page")
        let forward = await ctx.poll(timeout: 3, interval: 0.05) { NSApp.isActive && p.w.isKeyWindow }
        ctx.expect(forward, "\(what): back to tab brings Dew's window forward", "active \(NSApp.isActive), window key \(p.w.isKeyWindow)")
      }
      @MainActor func closeWorks(_ what: String) async {
        await press(closeButton, "\(what) close")
        await closed("\(what): close closes the float")
        _ = await ctx.poll(timeout: 1.5) { p.tab.liveState.isInPictureInPicture }
        ctx.expect(!p.tab.liveState.isInPictureInPicture, "\(what): and it stays closed")
      }
      /// A new float from leaving the page in Dew, then another app in front.
      @MainActor func leftPageFloat(_ what: String) async throws -> CoverWindow {
        try await backToDew()
        if p.d.e2eActiveTabID() == p.other {
          try await p.back()
          try await self.windowAtRest(ctx, "\(what): back on page", in: p.w)
        }
        if await paused() { try await p.play() }
        try await p.leave()
        _ = try await floating("\(what): leaving the page floats it")
        return try await CoverWindow(ctx, NSRect(x: p.w.frame.minX, y: p.w.frame.minY, width: 200, height: 150))
      }
      /// A new float from another app's window over the video (or over the whole window).
      @MainActor func outOfSightFloat(_ what: String, whole: Bool = false) async throws -> CoverWindow {
        try await backToDew()
        if p.d.e2eActiveTabID() == p.other {
          try await p.back()
          try await self.windowAtRest(ctx, "\(what): back on page", in: p.w)
        }
        if await paused() { try await p.play() }
        // Where the video is now (the window can have moved).
        let video = try await pips.videoOnScreen(p.browser, id: "a")
        let cover = try await CoverWindow(ctx, whole ? p.w.frame.insetBy(dx: -20, dy: -20) : video.insetBy(dx: -20, dy: -20))
        _ = try await floating("\(what): covered, it floats")
        return cover
      }
      @MainActor func done(_ cover: CoverWindow) async throws {
        cover.close()
        if p.tab.liveState.isInPictureInPicture { p.browser.exitPictureInPicture() }
        try await ctx.waitUntil("the float gone before the next case", timeout: 5) { !p.tab.liveState.isInPictureInPicture && pips.windows().isEmpty }
      }

      // Partly covered: play / pause and a drag keep it; then a click in the browser window is coming back.
      var cover = try await outOfSightFloat("partly covered")
      await playPause("partly covered, pause")
      let start = float()
      // Up and to the left, away from the Dock: the float starts just above it, and a drag down into the Dock's edge is
      // held there by macOS (the window server stops moving the window, as for any app's).
      await FloatMouse.drag(from: clear(start), by: CGVector(dx: -90, dy: 40))
      _ = await ctx.poll(timeout: 2, interval: 0.05) { abs(float().minX - start.minX) > 40 }
      if let fw = pips.windows().first { try await self.windowAtRest(ctx, "dragged float settled", in: fw) }
      ctx.expect(abs(float().minX - start.minX) > 40, "the drag moves the float", "\(float()) from \(start)")
      stillAway("a drag of the float")
      await playPause("partly covered, play")
      // A float that is a non-activating panel (Chromium patch 0098) kept the keyboard for that click, with the other
      // app in front: the pointer off it hands the keyboard back, the other app stays in front and the video floats on.
      if NSClassFromString("DewNativeWidgetMacFramelessNSPanel") != nil {
        await FloatMouse.move(to: NSPoint(x: float().minX - 40, y: float().midY))
        _ = await ctx.poll(timeout: 2, interval: 0.05) { !(pips.windows().first?.isKeyWindow ?? true) }
        _ = await ctx.poll(timeout: 1) {
          NSWorkspace.shared.frontmostApplication == NSRunningApplication.current
            || !p.tab.liveState.isInPictureInPicture || pips.windows().isEmpty || NSApp.keyWindow === p.w
        }
        ctx.expect(!(pips.windows().first?.isKeyWindow ?? true), "the pointer off the float: it hands the keyboard back")
        ctx.expect(NSWorkspace.shared.frontmostApplication != NSRunningApplication.current,
                   "the pointer off the float: the other app stays in front", NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")
        stillAway("the pointer off the float")
      }
      // A click in the browser window (its page's right side, clear of the other app's window): the person is back.
      await FloatMouse.click(at: NSPoint(x: p.w.frame.maxX - 60, y: p.w.frame.midY))
      try await ctx.waitUntil("a click in the browser window: Dew in front", timeout: 5) { NSApp.isActive }
      await closed("a click in the browser window is coming back: it closes")
      // Back by a click, the keyboard is Dew's: a key lands in the page, ⌘L opens the address bar, ⌘F the find bar, and
      // ⌘C copies the page's selection (through the responder chain, which a window made key without AppKit's key
      // window leaves with nothing to act on).
      _ = try? await ctx.js(p.browser, "(function () { let i = document.getElementById('kb'); if (!i) { i = document.createElement('input'); i.id = 'kb'; document.body.prepend(i); } i.value = ''; i.focus(); return 1; })()")
      _ = await ctx.poll(timeout: 1, interval: 0.05) {
        (try? await ctx.js(p.browser, "document.activeElement && document.activeElement.id === 'kb'")) == .bool(true)
      }
      FloatMouse.key(7)
      let typed = await ctx.poll(timeout: 2, interval: 0.1) { (try? await ctx.js(p.browser, "document.getElementById('kb').value")) == .string("x") }
      ctx.expect(typed, "back by a click: a key lands in the page", "key window \(NSApp.keyWindow.map { NSStringFromClass(type(of: $0)) } ?? "none")")
      ctx.expect(p.w.isKeyWindow && NSApp.keyWindow === p.w, "back by a click: the browser window has the keyboard",
                 "key window \(NSApp.keyWindow.map { NSStringFromClass(type(of: $0)) } ?? "none"), browser key \(p.w.isKeyWindow)")
      FloatMouse.key(37, .maskCommand)
      let opened = await ctx.poll(timeout: 2, interval: 0.05) { p.app.commandSystem?.env.modals.modal != nil }
      ctx.expect(opened, "back by a click: ⌘L opens the address bar")
      if opened { FloatMouse.key(53); _ = await ctx.poll(timeout: 2, interval: 0.05) { p.app.commandSystem?.env.modals.modal == nil } }
      FloatMouse.key(3, .maskCommand)
      let finding = await ctx.poll(timeout: 2, interval: 0.05) { p.tab.liveState.isFinding }
      ctx.expect(finding, "back by a click: ⌘F opens the page's find bar")
      if finding { FloatMouse.key(53); _ = await ctx.poll(timeout: 2, interval: 0.05) { !p.tab.liveState.isFinding } }
      NSPasteboard.general.clearContents()
      _ = try? await ctx.js(p.browser, "(function () { const i = document.getElementById('kb'); i.value = 'copied-float'; i.focus(); i.select(); return 1; })()")
      _ = await ctx.poll(timeout: 1, interval: 0.05) {
        (try? await ctx.js(p.browser, "document.getElementById('kb').selectionEnd === 12")) == .bool(true)
      }
      FloatMouse.key(8, .maskCommand)
      let copied = await ctx.poll(timeout: 2, interval: 0.1) { NSPasteboard.general.string(forType: .string) == "copied-float" }
      ctx.expect(copied, "back by a click: ⌘C copies the page's selection", "pasteboard \(NSPasteboard.general.string(forType: .string) ?? "nil")")
      try await done(cover)

      // Covered whole: a click on the float's video, then the covering window gone: the browser window showing again
      // isn't coming back. Then another app, and back from the Dock: that is (a Dock click brings every window forward, as
      // ⌘-Tab does: the same activation; a posted ⌘-Tab doesn't reach the app switcher on the test hosts).
      cover = try await outOfSightFloat("covered whole", whole: true)
      await press(clear, "covered whole video")
      _ = await ctx.poll(timeout: 0.6, interval: 0.05) { pips.windows().first?.isKeyWindow == true && NSEvent.pressedMouseButtons == 0 }
      // post-click settle so WindowServer delivers mouseUp and Auto-PiP settles before the cover exits.
      await ctx.sleep(0.5)
      stillAway("a click on the float's video")
      cover.close()
      _ = await ctx.poll(timeout: 1.5) {
        !p.tab.liveState.isInPictureInPicture || pips.windows().isEmpty || NSApp.keyWindow === p.w
      }
      stillAway("the covering window gone after a click on the float")
      let next = try await CoverWindow(ctx, NSRect(x: p.w.frame.minX, y: p.w.frame.minY, width: 160, height: 120))
      ctx.expect(p.tab.liveState.isInPictureInPicture, "another app in front: the video still floats")
      // The other app's icon joins the Dock too, and the Dock slides its icons to make room (a full Dock shrinks them all):
      // the Dock's accessibility gives each item's place at once, the icons get there a moment later, and a click on the
      // way lands on a neighbor's. So: its icon listed, Dew's item where it settles, then the slide's time.
      let coverName = NSRunningApplication(processIdentifier: next.pid)?.localizedName
      let coverListed = await ctx.poll(timeout: 5, interval: 0.1) { coverName.flatMap { FloatMouse.dockItem(named: $0) } != nil }
      if !coverListed { ctx.log("the other app's Dock item (\(coverName ?? "?")) never listed") }
      _ = try await ctx.waitUntilSteady("Dew's item in the Dock settled", timeout: 5, interval: 0.1, consecutiveReads: 3) {
        FloatMouse.dockItem()
      }
      await ctx.sleep(0.6)
      let item = try await ctx.waitUntilSteady("Dew's item in the Dock still there", timeout: 5, interval: 0.1, consecutiveReads: 3) {
        FloatMouse.dockItem()
      }
      await FloatMouse.click(at: NSPoint(x: item.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - item.y))
      try await ctx.waitUntil("a click on Dew's Dock item brings Dew forward", timeout: 5) { NSApp.isActive }
      await closed("back from the Dock is coming back: it closes")
      try await done(next)

      // The float left with the keyboard (a click on its video), another app in front, then back by a click in the browser
      // window: that click is coming back, though the float had the keyboard last.
      cover = try await outOfSightFloat("a click on the float, then away")
      await press(clear, "float video before going away")
      _ = await ctx.poll(timeout: 0.6, interval: 0.05) { pips.windows().first?.isKeyWindow == true && NSEvent.pressedMouseButtons == 0 }
      // post-click settle so WindowServer delivers mouseUp before spawning the next cover app.
      await ctx.sleep(0.5)
      stillAway("a click on the float's video")
      let away = try await CoverWindow(ctx, NSRect(x: p.w.frame.minX, y: p.w.frame.minY, width: 160, height: 120))
      ctx.expect(p.tab.liveState.isInPictureInPicture, "another app in front again: the video still floats")
      await FloatMouse.click(at: NSPoint(x: p.w.frame.maxX - 60, y: p.w.frame.midY))
      try await ctx.waitUntil("back by a click in the browser window: Dew in front", timeout: 5) { NSApp.isActive }
      await closed("back by a click in the browser window, the float having had the keyboard: it closes")
      away.close()
      try await done(cover)

      // The float's buttons, each on a float of its own.
      cover = try await outOfSightFloat("out of sight, close")
      await closeWorks("out of sight")
      try await done(cover)
      cover = try await outOfSightFloat("covered whole, close", whole: true)
      await closeWorks("covered whole")
      try await done(cover)
      cover = try await leftPageFloat("left page, close")
      await closeWorks("left page")
      try await done(cover)
      cover = try await outOfSightFloat("out of sight, back to tab")
      await backToTabWorks("out of sight")
      try await done(cover)
      cover = try await leftPageFloat("left page, back to tab")
      await backToTabWorks("left page")
      try await done(cover)
      cover = try await leftPageFloat("left page, play / pause")
      await playPause("left page, pause")
      await playPause("left page, play")
      try await done(cover)

      // Dew closes its float while a drag on it is still held (the page shown again in Dew): it closes on release, and the
      // page doesn't stay in Picture in Picture.
      cover = try await leftPageFloat("closed under a drag")
      let held = float()
      await FloatMouse.move(to: clear(held))
      FloatMouse.post(.leftMouseDown, clear(held))
      for i in 1...8 {
        FloatMouse.post(.leftMouseDragged, NSPoint(x: clear(held).x - CGFloat(i) * 4, y: clear(held).y - CGFloat(i) * 3))
        // 60 Hz real drag cadence while testing close-under-drag.
        try? await Task.sleep(nanoseconds: 16_000_000)
      }
      await p.d.e2eSelectTab(id: p.id)
      _ = await ctx.poll(timeout: 1.0) { !p.tab.liveState.isInPictureInPicture || pips.windows().isEmpty }
      ctx.expect(p.tab.liveState.isInPictureInPicture && !pips.windows().isEmpty, "the page shown again under a drag: the float waits for the release")
      FloatMouse.post(.leftMouseUp, NSPoint(x: clear(held).x - 32, y: clear(held).y - 24))
      await closed("released, it closes", within: 3)
      ctx.expect(await ctx.poll(timeout: 3, interval: 0.1) { !(await paused()) }, "and the video plays on in the page")
      cover.close()
    }

    // The float's own minimize and close, pressed from another app: that app keeps the front, and no window of Dew's comes
    // forward over it, watched from before the press, every few milliseconds (a browser window brought forward and put back
    // shows for tens of milliseconds). The page then doesn't float again on its own until the person has come back to it.
    // Needs the engine's float to ask before it closes (Chromium patch 0094); its last part, Finder's menu bar kept
    // through the press, needs the float to be a non-activating panel (Chromium patch 0098).
    s.test("auto picture in picture: the float's minimize and close pressed from another app keep that app in front with no window of Dew's coming forward, the video playing on or paused; back to tab is as before; a minimized video doesn't float again while its page stays out of sight, and floats again once the person has come back and left",
           timeout: 300, requires: web.union([.foreground])) { ctx in
      let p = try await NowPlayingScene(ctx, query: ["mode": "video"])
      let pips = AutoPictureInPictureScene(ctx, p.app)
      guard p.app.services.autoPictureInPicture.asksBeforeClose else {
        try ctx.skip("the engine's Picture-in-Picture window doesn't ask before it closes (Chromium patch 0094)")
      }
      ctx.onCleanup { if p.tab.liveState.isInPictureInPicture { p.browser.exitPictureInPicture() } }
      try await p.play()
      try await ctx.waitUntil("the session is a video's", timeout: 5) { p.tab.liveState.mediaSession?.hasVideo == true }
      @MainActor func paused() async -> Bool { (try? await ctx.js(p.browser, "document.getElementById('a').paused")) == .bool(true) }
      @MainActor func float() -> NSRect { pips.windows().first?.frame ?? .zero }
      @MainActor func floating(_ what: String) async throws {
        try await ctx.waitUntil(what, timeout: 6) { p.tab.liveState.isInPictureInPicture && pips.windows().first != nil }
        if let fw = pips.windows().first { try await self.windowAtRest(ctx, "\(what) settled", in: fw) }
      }
      @MainActor func closed(_ what: String) async {
        let gone = await ctx.poll(timeout: 5, interval: 0.05) { !p.tab.liveState.isInPictureInPicture && pips.windows().isEmpty }
        ctx.expect(gone, what, "in Picture in Picture \(p.tab.liveState.isInPictureInPicture), float windows \(pips.windows().count)")
      }
      @MainActor func backToDew() async throws {
        NSApp.activate(ignoringOtherApps: true)
        p.w.makeKeyAndOrderFront(nil)
        try await ctx.waitUntil("Dew in front again", timeout: 5) { NSApp.isActive && NSApp.keyWindow === p.w }
      }
      /// A float from another app's window over the video (or the whole browser window).
      @MainActor func outOfSightFloat(_ what: String, whole: Bool = true) async throws -> CoverWindow {
        try await backToDew()
        if await paused() { try await p.play() }
        let video = try await pips.videoOnScreen(p.browser, id: "a")
        let cover = try await CoverWindow(ctx, whole ? p.w.frame.insetBy(dx: -20, dy: -20) : video.insetBy(dx: -20, dy: -20))
        try await floating("\(what): covered, it floats")
        return cover
      }
      @MainActor func done(_ cover: CoverWindow) async throws {
        cover.close()
        if p.tab.liveState.isInPictureInPicture { p.browser.exitPictureInPicture() }
        try await ctx.waitUntil("the float gone before the next case", timeout: 5) { !p.tab.liveState.isInPictureInPicture && pips.windows().isEmpty }
      }
      // The float's controls (Chromium 158), at its top right: minimize, back to tab, close.
      func minimizeButton(_ f: NSRect) -> NSPoint { NSPoint(x: f.maxX - 64, y: f.maxY - 17) }
      func backToTab(_ f: NSRect) -> NSPoint { NSPoint(x: f.maxX - 40, y: f.maxY - 17) }
      func closeButton(_ f: NSRect) -> NSPoint { NSPoint(x: f.maxX - 17, y: f.maxY - 17) }
      let me = ProcessInfo.processInfo.processIdentifier
      /// One look at the screen: which apps have the front and the menu bar, timed (ms since `start`) as soon as they're
      /// read; then, with `windows`, whether a normal window of Dew's lies above `other`'s front window (the window
      /// server's list, which can take tens of milliseconds, so it never counts in the look's time).
      @MainActor func look(_ other: Int32, since start: TimeInterval, windows: Bool) -> FloatPressLook {
        let asked = ProcessInfo.processInfo.systemUptime
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let menu = NSWorkspace.shared.menuBarOwningApplication?.processIdentifier
        let read = ProcessInfo.processInfo.systemUptime
        var above = false
        if windows {
          let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
          func pid(_ w: [String: Any]) -> Int32? { w[kCGWindowOwnerPID as String] as? Int32 }
          func normal(_ w: [String: Any]) -> Bool { (w[kCGWindowLayer as String] as? Int) == 0 }
          let theirs = list.firstIndex { pid($0) == other && normal($0) } ?? list.count
          above = list[..<theirs].contains { pid($0) == me && normal($0) }
        }
        return FloatPressLook(dewAbove: above, front: front, menu: menu, at: (read - start) * 1000, took: (read - asked) * 1000)
      }
      /// Presses the float's control from `other` (in front), looking every 5 ms from just before the press until a
      /// second after it (`windows`: with the window server's list too).
      @MainActor func pressWatching(_ control: (NSRect) -> NSPoint, from other: Int32, windows: Bool = true) async -> [FloatPressLook] {
        await FloatMouse.move(to: control(float()))
        await ctx.sleep(0.6)
        let point = control(float())
        await FloatMouse.move(to: point)
        let start = ProcessInfo.processInfo.systemUptime
        var looks = [look(other, since: start, windows: windows)]
        FloatMouse.post(.leftMouseDown, point)
        var released = false
        while ProcessInfo.processInfo.systemUptime - start < 1.1 {
          let t = ProcessInfo.processInfo.systemUptime - start
          if !released, t >= 0.08 { FloatMouse.post(.leftMouseUp, point); released = true }
          looks.append(look(other, since: start, windows: windows))
          // 5 ms real-time frontmost/z-order sampling cadence across the 1.1 s press window.
          try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return looks
      }
      /// A key typed now: whether Dew or its page gets it.
      @MainActor func keyReachesDew() async -> Bool {
        _ = try? await ctx.js(p.browser, "(() => { window.__keys = 0; document.addEventListener('keydown', () => window.__keys++, true); return true; })()")
        let box = KeySeen()
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { box.got = true; return $0 }
        let source = CGEventSource(stateID: .hidSystemState)
        E2ERealInput.post(CGEvent(keyboardEventSource: source, virtualKey: 40, keyDown: true))
        E2ERealInput.post(CGEvent(keyboardEventSource: source, virtualKey: 40, keyDown: false))
        _ = await ctx.poll(timeout: 0.4) {
          if box.got { return true }
          return (try? await ctx.js(p.browser, "window.__keys")) != .number(0)
        }
        if let monitor { NSEvent.removeMonitor(monitor) }
        let pageKeys = try? await ctx.js(p.browser, "window.__keys")
        return box.got || pageKeys != .number(0)
      }

      for (name, control, pauses) in [("minimize", minimizeButton as (NSRect) -> NSPoint, false), ("close", closeButton, true)] {
        let cover = try await outOfSightFloat(name)
        let looks = await pressWatching(control, from: cover.pid)
        let above = looks.filter(\.dewAbove).map { Int($0.at) }
        ctx.expect(above.isEmpty, "\(name) from another app: no window of Dew's comes above that app's",
                   "above it at \(above.prefix(8)) ms of \(looks.count) looks")
        let gave = looks.filter { $0.front != cover.pid }.map { Int($0.at) }
        ctx.log("\(name): the other app not in front at \(gave.prefix(8)) ms of \(looks.count) looks (Dew active through the click on the float)")
        await closed("\(name) closes the float")
        ctx.expect(!NSApp.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier == cover.pid,
                   "\(name): the other app keeps the front", "Dew active \(NSApp.isActive)")
        ctx.expect(!(await keyReachesDew()), "\(name): a key typed after goes to the other app, not to Dew")
        let state = await ctx.poll(timeout: 3, interval: 0.1) { await paused() == pauses }
        ctx.expect(state, pauses ? "close pauses the video" : "minimize: the video plays on in its page")
        if name == "minimize" {
          // The page comes in sight with another app still in front (that window goes, a small one stays in front), then
          // is covered again: without the hold it would float a second later.
          let small = try await CoverWindow(ctx, NSRect(x: p.w.frame.maxX + 20, y: p.w.frame.minY, width: 120, height: 90))
          cover.close()
          // visibility dwell in the background before re-covering to verify hold suppression.
          await ctx.sleep(1.0)
          let again = try await CoverWindow(ctx, p.w.frame.insetBy(dx: -20, dy: -20))
          let refloated = await ctx.poll(timeout: 3, interval: 0.1) { p.tab.liveState.isInPictureInPicture }
          ctx.expect(!refloated, "minimized: it doesn't float again on its own while its page stays out of sight")
          // The person comes back to the page, then leaves it: it floats again.
          again.close()
          small.close()
          try await backToDew()
          // dwell with Dew active so the controller records the return to the page before re-covering.
          await ctx.sleep(0.8)
          let next = try await CoverWindow(ctx, p.w.frame.insetBy(dx: -20, dy: -20))
          try await floating("back with the page and away again: it floats again")
          try await done(next)
        } else {
          try await done(cover)
        }
      }

      // Back to tab is as before: the page's window comes forward with the keyboard.
      let cover = try await outOfSightFloat("back to tab")
      await FloatMouse.move(to: backToTab(float()))
      await ctx.sleep(0.6)
      await FloatMouse.click(at: backToTab(float()))
      await closed("back to tab closes the float")
      ctx.expect(await ctx.poll(timeout: 3, interval: 0.05) { p.d.e2eActiveTabID() == p.id }, "back to tab shows the page")
      ctx.expect(await ctx.poll(timeout: 3, interval: 0.05) { NSApp.isActive && p.w.isKeyWindow }, "back to tab brings Dew's window forward")
      try await done(cover)

      // Finder in front, which has a menu bar of its own: minimize leaves it Finder's. A click on an ordinary window of
      // Dew's makes Dew the front app for the press (AppKit's own, at mouse-down), and the hand-back after can't undo
      // that; a non-activating panel leaves Finder in front throughout.
      guard NSClassFromString("DewNativeWidgetMacFramelessNSPanel") != nil else {
        try ctx.skip("the engine's floating video isn't a non-activating panel (Chromium patch 0098): minimize from Finder isn't judged")
      }
      if let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first {
        try await backToDew()
        if await paused() { try await p.play() }
        p.browser.togglePictureInPicture()
        try await floating("the person's own float")
        NSApp.yieldActivation(to: finder)
        finder.activate()
        try await ctx.waitUntil("Finder in front", timeout: 5) {
          !NSApp.isActive && NSWorkspace.shared.frontmostApplication == finder
            && NSWorkspace.shared.menuBarOwningApplication == finder
        }
        // Who's in front (whose menus the menu bar shows) and who has the key focus, read every 2 ms on a thread of their
        // own: Dew's main thread, busy with the click and the hand-back just then, can't hold the reads back.
        await FloatMouse.move(to: minimizeButton(float()))
        await ctx.sleep(0.6)
        let point = minimizeButton(float())
        await FloatMouse.move(to: point)
        let sampler = FrontSampler()
        FloatMouse.post(.leftMouseDown, point)
        // 80 ms click hold + 1.0 s real-time FrontSampler observation window.
        try? await Task.sleep(nanoseconds: 80_000_000)
        let released = sampler.now()
        FloatMouse.post(.leftMouseUp, point)
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        let looks = sampler.stop()
        // A look whose reads failed says nothing (it would count as Finder's): the checks below mean something only with
        // the calls there and nearly every read answered.
        let answered = looks.filter(\.read).count
        ctx.expect(FrontSampler.hasCalls && answered * 10 >= looks.count * 9 && looks.count >= 100,
                   "minimize from Finder: who's in front was read through the press",
                   FrontSampler.hasCalls ? "\(answered) of \(looks.count) looks answered" : "no _CPSGetFrontProcess, CPSGetKeyFocusProcess or _CPSEqualProcess on this macOS")
        // Dew may be read in front for a moment around the press and the release, within a frame. A stretch of looks with
        // Dew in front lasts at most from its first look to the next look without it; it can have ended as early as its own
        // last look, so the gap after that last look is the reads' own slack (one look's worth, the longest such gap,
        // allowed once, and no more than the run's usual gap: below).
        var held = 0.0, longest = 0.0, slack = 0.0, from: Double?, lastDew = 0.0
        var stretches: [String] = []
        for (index, look) in looks.enumerated() {
          if look.dewFront {
            lastDew = look.at
            if from == nil {
              from = look.at
              let gap = index > 0 ? look.at - looks[index - 1].at : 0
              stretches.append(String(format: "from %.1f ms (%.1f ms after the look before)", look.at, gap))
            }
          } else if let begun = from {
            held += look.at - begun
            longest = max(longest, look.at - begun)
            slack = max(slack, look.at - lastDew)
            stretches[stretches.count - 1] += String(format: " to %.1f ms", look.at)
            from = nil
          }
          if index == looks.count - 1, let begun = from {
            held += look.at - begun
            longest = max(longest, look.at - begun)
          }
        }
        let dewLooks = looks.filter(\.dewFront).count, focusLooks = looks.filter(\.dewKeyFocus).count
        let unread = looks.count - answered
        let slowest = looks.map(\.took).max() ?? 0
        let gaps = zip(looks, looks.dropFirst()).map { $1.at - $0.at }
        // The slack is one look's usual gap at most (the 95th percentile of this run's gaps): a stall of the reads right as
        // a stretch ended says nothing about when it did, and isn't allowed.
        let usualGap = gaps.sorted().dropFirst(Int(Double(gaps.count) * 0.95)).first ?? 0
        slack = min(slack, usualGap)
        ctx.log(String(format: "minimize from Finder: Dew in front in %d of %d looks (key focus in %d; %d unanswered), at most %.1f ms in all, longest %.1f ms; %@; released at %.1f ms; looks %.1f ms apart at most, the slowest read %.2f ms",
                       dewLooks, looks.count, focusLooks, unread, held, longest, stretches.joined(separator: ", "), released,
                       gaps.max() ?? 0, slowest))
        ctx.expect(held <= 16 + slack, "minimize from Finder: Dew has the front and the menu bar no more than a frame in all",
                   String(format: "at most %.1f ms in all, longest %.1f ms, %.1f ms of it the reads' slack: %@", held, longest, slack,
                          stretches.joined(separator: ", ")))
        let after = looks.filter { $0.dewFront && $0.at > released + 30 }.map { Int($0.at) }
        ctx.expect(after.isEmpty, "minimize from Finder: Finder has the front and the menu bar from just after the release on",
                   "Dew's at \(after.prefix(8)) ms of \(looks.count) looks")
        await closed("minimize from Finder closes the float")
      } else {
        ctx.log("no Finder: the menu bar case is left out")
      }
    }

    // Back to tab on a float, pressed from another app: the page's window comes forward with Dew, from the screen or from
    // the Dock (the window minimized; also by ⌘M with Automatic Picture in Picture floating the video, which then doesn't
    // float again as the window comes back). Dew brings it itself (`BrowserWindows.bringPageForward`): Chromium leaves Dew's
    // activation to Dew, and the click on the float raises only a window on screen on this desktop as the float goes, so a
    // minimized one stayed in the Dock, the other app's window in front. macOS's own reading of who's in front is taken
    // off Dew's main thread (`FrontSampler`), the window order every millisecond on a thread of its own (`WindowOrderSampler`).
    s.test("auto picture in picture: back to tab pressed from another app brings the page's window forward with Dew, from the screen or out of the Dock",
           timeout: 240, requires: web.union([.foreground])) { ctx in
      let p = try await NowPlayingScene(ctx, query: ["mode": "video"])
      let pips = AutoPictureInPictureScene(ctx, p.app)
      // The page's own float, but in the automatic case: nothing floats on its own meanwhile (the scene puts the controller
      // back after).
      let controller = try ctx.unwrap(p.app.services.autoPictureInPicture, "the Automatic Picture in Picture controller")
      controller.isArmed = false
      ctx.onCleanup {
        if p.tab.liveState.isInPictureInPicture { p.browser.exitPictureInPicture() }
        if p.w.isMiniaturized { p.w.deminiaturize(nil) }
      }
      try await p.play()
      try await ctx.waitUntil("the session is a video's", timeout: 5) { p.tab.liveState.mediaSession?.hasVideo == true }
      @MainActor func paused() async -> Bool { (try? await ctx.js(p.browser, "document.getElementById('a').paused")) == .bool(true) }
      @MainActor func float() -> NSRect { pips.windows().first?.frame ?? .zero }
      @MainActor func floatUp() -> Bool { p.tab.liveState.isInPictureInPicture && !pips.windows().isEmpty }
      @MainActor func backToDew() async throws {
        if p.w.isMiniaturized { p.w.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        p.w.makeKeyAndOrderFront(nil)
        try await ctx.waitUntil("Dew in front again", timeout: 5) { NSApp.isActive && NSApp.keyWindow === p.w && !p.w.isMiniaturized }
        if p.d.e2eActiveTabID() != p.id { try await p.back() }
        if await paused() { try await p.play() }
      }
      // The float's back to tab (Chromium 158), at its top right.
      func backToTab(_ f: NSRect) -> NSPoint { NSPoint(x: f.maxX - 40, y: f.maxY - 17) }
      /// The pointer onto back to tab, then onto it again where it is now (the float's controls come up under the pointer:
      /// a press before they're up isn't taken as the button's), then the click.
      @MainActor func press() async {
        await FloatMouse.move(to: backToTab(float()))
        await ctx.sleep(0.6)
        let point = backToTab(float())
        await FloatMouse.move(to: point)
        FloatMouse.post(.leftMouseDown, point)
        try? await Task.sleep(nanoseconds: 80_000_000)
        FloatMouse.post(.leftMouseUp, point)
      }
      let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first

      /// The page's own float, the page off screen (another page shown, or its window minimized), `finderInFront` or another
      /// app's window in front; then back to tab, watched from just before the press.
      /// `automatic`: Automatic Picture in Picture on (as by default), the window minimized by ⌘M, which floats the video by
      /// itself, rather than the page's own float.
      /// `otherDesktop`: the person goes to another desktop (⌃→), its window left on its own, the float with them.
      @MainActor func backToTabCase(_ what: String, minimized: Bool, finderInFront: Bool, automatic: Bool = false, otherDesktop: Bool = false) async throws {
        try await backToDew()
        var desktops: (person: UInt64, window: UInt64)?
        if automatic {
          controller.isArmed = true
          p.w.performMiniaturize(nil)
          try await ctx.waitUntil("\(what): the window minimized", timeout: 5) { p.w.isMiniaturized }
          try await ctx.waitUntil("\(what): minimizing floats the video by itself", timeout: 6) { floatUp() }
          if let fw = pips.windows().first { try await self.windowAtRest(ctx, "\(what): automatic float settled", in: fw) }
        } else {
          p.browser.togglePictureInPicture()
          try await ctx.waitUntil("\(what): the page's own float", timeout: 6) { floatUp() }
          if let fw = pips.windows().first { try await self.windowAtRest(ctx, "\(what): page float settled", in: fw) }
          if otherDesktop {
            // The person goes to another desktop of the display (⌃→, one added in Mission Control when there's one only):
            // the page's window left out of sight on its own, the float with them.
            ctx.log("\(what): the window on \(DesktopSpaces.desktops(of: p.w)), showing \(DesktopSpaces.active()); displays \(DesktopSpaces.layout())")
            let home = try ctx.unwrap(DesktopSpaces.desktops(of: p.w).first, "\(what): the window's desktop")
            // Mission Control adds a desktop to the main display only: on another (the Mac hosts' foreground screen has
            // one desktop), the case is left out.
            if DesktopSpaces.other(than: home) == nil, p.w.screen == NSScreen.screens.first { MissionControlDesktops.addDesktop() }
            guard let away = DesktopSpaces.other(than: home) else {
              ctx.log("\(what): no second desktop on the window's display, case left out")
              p.browser.exitPictureInPicture()
              try await ctx.waitUntil("\(what): the float gone", timeout: 5) { !floatUp() }
              return
            }
            ctx.onCleanup {
              if DesktopSpaces.desktops(of: p.w) != [home] { DesktopSpaces.move(p.w, to: home) }
              if DesktopSpaces.active() != home { await MissionControlDesktops.step(toward: home, from: DesktopSpaces.active(), ctx) }
            }
            await MissionControlDesktops.step(toward: away, from: home, ctx)
            try await ctx.waitUntil("\(what): the display on the other desktop", timeout: 5) { DesktopSpaces.active() == away && !p.w.isOnActiveSpace }
            desktops = (away, home)
          } else if minimized {
            p.w.miniaturize(nil)
            try await ctx.waitUntil("\(what): the window minimized", timeout: 5) { p.w.isMiniaturized }
          } else {
            try await p.leave()
          }
        }
        var cover: CoverWindow?
        let other: Int32
        if finderInFront, let finder {
          NSApp.yieldActivation(to: finder)
          finder.activate()
          try await ctx.waitUntil("\(what): Finder in front", timeout: 5) { !NSApp.isActive && NSWorkspace.shared.frontmostApplication == finder }
          other = finder.processIdentifier
        } else {
          let window = try await CoverWindow(ctx, NSRect(x: p.w.frame.minX, y: p.w.frame.minY, width: 200, height: 150))
          cover = window
          other = window.pid
        }
        // Settled, so the press meets a Dew that isn't busy.
        if let fw = pips.windows().first { try await self.windowAtRest(ctx, "\(what): float ready before press", in: fw) }
        try ctx.require(floatUp() && !NSApp.isActive, "\(what): floating, another app in front, before the press")

        let front = FrontSampler()
        let order = WindowOrderSampler()
        if desktops != nil, let screen = NSScreen.screens.first { ctx.captureScreen(screen, "back-to-tab-other-desktop-before") }
        order.start()
        await press()
        var shown = await ctx.poll(timeout: 2, interval: 0.05) { p.d.e2eActiveTabID() == p.id && !floatUp() }
        // A press Chromium didn't take as back to tab (Dew's main thread busy as the button went down: the float stays up
        // with the keyboard) is a glitch of its own: pressed once more.
        if !shown, floatUp() {
          ctx.log("\(what): the press wasn't taken as back to tab (the float stays up): pressed again")
          await press()
          shown = await ctx.poll(timeout: 2, interval: 0.05) { p.d.e2eActiveTabID() == p.id && !floatUp() }
        }
        let forward = await ctx.poll(timeout: 3, interval: 0.05) {
          NSApp.isActive && p.w.isKeyWindow && !p.w.isMiniaturized && p.w.isOnActiveSpace
        }
        // tail observation window so FrontSampler / WindowOrderSampler collect >= 100 samples.
        await ctx.sleep(0.4)
        let looks = front.stop()
        let orders = order.stop()
        cover?.close()
        ctx.expect(shown, "\(what): back to tab shows the page, the float gone")
        ctx.expect(forward, "\(what): the page's window comes forward with the keyboard, Dew active",
                   "active \(NSApp.isActive), window key \(p.w.isKeyWindow), minimized \(p.w.isMiniaturized), on this desktop \(p.w.isOnActiveSpace)")
        // A look whose reads failed says nothing: these checks mean something only with the calls there and nearly every
        // read answered.
        let answered = looks.filter(\.read)
        ctx.expect(FrontSampler.hasCalls && answered.count * 10 >= looks.count * 9 && looks.count >= 100,
                   "\(what): who's in front was read through the press",
                   FrontSampler.hasCalls ? "\(answered.count) of \(looks.count) looks answered" : "no _CPSGetFrontProcess, CPSGetKeyFocusProcess or _CPSEqualProcess on this macOS")
        ctx.expect(answered.last?.dewFront == true && answered.last?.dewKeyFocus == true,
                   "\(what): macOS has Dew in front with the key focus after", answered.last.map { "front \($0.dewFront), key focus \($0.dewKeyFocus)" } ?? "no look")
        // The order after (the sampler keeps each change, from its first read): the page's window above every window of
        // the other app's.
        let last = orders.last?.windows ?? []
        let mine = last.firstIndex { $0.number == p.w.windowNumber }
        let theirs = last.firstIndex { $0.pid == other }
        ctx.expect(mine != nil && (theirs == nil || mine! < theirs!), "\(what): the page's window lies above the other app's windows",
                   orders.isEmpty ? "the window order was never read" : "window \(mine.map(String.init) ?? "not shown"), the other app's first \(theirs.map(String.init) ?? "none") of \(last.count)")
        if automatic {
          // The window coming out of the Dock, the page back in sight: Dew doesn't float it again (it would a second after
          // leaving), watched past that second.
          let since = Date()
          let again = await ctx.poll(timeout: 2.5, interval: 0.05) { floatUp() }
          ctx.expect(!again, "\(what): the video doesn't float again as its window comes back", "floated again after \(Int(Date().timeIntervalSince(since) * 1000)) ms")
          controller.isArmed = false
        }
        if let desktops {
          if let screen = NSScreen.screens.first { ctx.captureScreen(screen, "back-to-tab-other-desktop-after") }
          let now = DesktopSpaces.active(), on = DesktopSpaces.desktops(of: p.w)
          if DesktopFollow.orderingFrontSwitches {
            ctx.expect(now == desktops.window && on == [desktops.window], "\(what): the person is taken to the window's desktop",
                       "desktop \(now), the window's \(desktops.window), the person's \(desktops.person); the window on \(on)")
          } else {
            ctx.expect(now == desktops.person && on == [desktops.person],
                       "\(what): with macOS not switching desktops, the window comes to the person's",
                       "desktop \(now), the window's \(desktops.window), the person's \(desktops.person); the window on \(on)")
          }
          @MainActor func attached() -> [NSWindow] { (p.w.childWindows ?? []).filter { DewEngineBootstrap.isGhostWindow($0) && $0.isVisible } }
          _ = await ctx.poll(timeout: 3) {
            !attached().isEmpty && attached().allSatisfy { DesktopSpaces.desktops(of: $0) == DesktopSpaces.desktops(of: p.w) }
          }
          let kids = p.w.childWindows ?? []
          let engines = NSApp.windows.filter { DewEngineBootstrap.isGhostWindow($0) }.map {
            "visible \($0.isVisible), on \(DesktopSpaces.desktops(of: $0)), parent \($0.parent.map { "\(type(of: $0))" } ?? "none")"
          }
          ctx.log("\(what): the window on \(DesktopSpaces.desktops(of: p.w)); engine windows: \(engines.joined(separator: "; "))")
          ctx.log("\(what) trace: \(DesktopFollow.traceForTests.suffix(4).map { $0.replacingOccurrences(of: #" from Dew\.debug.*"#, with: "", options: .regularExpression) }.joined(separator: " | "))")
          ctx.expect(!kids.isEmpty && kids.allSatisfy(\.isVisible), "\(what): the page's own window is attached to its window again, shown",
                     "\(kids.count) child windows, \(kids.filter(\.isVisible).count) shown")
          let at = attached().map { DesktopSpaces.desktops(of: $0) }
          ctx.expect(!at.isEmpty && at.allSatisfy { $0 == DesktopSpaces.desktops(of: p.w) }, "\(what): the page's own window is on its window's desktop",
                     "window on \(DesktopSpaces.desktops(of: p.w)), engine windows on \(at)")
          // Back: the window and the display on the window's desktop.
          if DesktopSpaces.desktops(of: p.w) != [desktops.window] { DesktopSpaces.move(p.w, to: desktops.window) }
          if DesktopSpaces.active() != desktops.window { await MissionControlDesktops.step(toward: desktops.window, from: DesktopSpaces.active(), ctx) }
        }
        if floatUp() { p.browser.exitPictureInPicture() }
        try await ctx.waitUntil("\(what): the float gone before the next case", timeout: 5) { !floatUp() }
      }

      try await backToTabCase("on screen, another app in front", minimized: false, finderInFront: false)
      try await backToTabCase("minimized, another app in front", minimized: true, finderInFront: false)
      if finder != nil {
        try await backToTabCase("minimized, Finder in front", minimized: true, finderInFront: true)
      } else {
        ctx.log("no Finder: its case is left out")
      }
      try await backToTabCase("floated by ⌘M, another app in front", minimized: true, finderInFront: false, automatic: true)
      // Its window on another desktop, the person moved away from it, with Accessibility (Mission Control's button) and
      // event posting (⌃→). macOS goes to the window's desktop where "switch to a Space with open windows" is on (a test
      // Mac's VM); where it's off (the Mac hosts) the window comes to the person's.
      if AXIsProcessTrusted(), CGPreflightPostEventAccess() {
        try await backToTabCase("on another desktop, another app in front", minimized: false, finderInFront: false, otherDesktop: true)
        // Where macOS switches, the other way too: as if it didn't (the window comes to the person's desktop).
        if DesktopFollow.orderingFrontSwitches {
          DesktopFollow.switchesOffForTests = true
          defer { DesktopFollow.switchesOffForTests = false }
          try await backToTabCase("on another desktop, macOS not switching, another app in front", minimized: false, finderInFront: false,
                                  otherDesktop: true)
        }
      } else {
        ctx.log("on another desktop: no Accessibility or event posting here, case left out")
      }
    }

    // A video floating on its own opens behind the app the person went to: that app keeps the keyboard. Keys typed as
    // the float opens go to its text field, none to Dew, and the float isn't key at any point.
    s.test("auto picture in picture: a video that floats on its own with another app in front leaves that app the keyboard, keys typed as it opens reaching that app",
           timeout: 90, requires: web.union([.foreground])) { ctx in
      let p = try await NowPlayingScene(ctx, query: ["mode": "video"])
      let pips = AutoPictureInPictureScene(ctx, p.app)
      ctx.onCleanup { if p.tab.liveState.isInPictureInPicture { p.browser.exitPictureInPicture() } }
      try await p.play()
      try await ctx.waitUntil("the session is a video's", timeout: 5) { p.tab.liveState.mediaSession?.hasVideo == true }
      let video = try await pips.videoOnScreen(p.browser, id: "a")
      var dewKeys = 0
      let monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { e in MainActor.assumeIsolated { dewKeys += 1 }; return e }
      ctx.onCleanup { if let monitor { NSEvent.removeMonitor(monitor) } }
      let cover = try await CoverWindow(ctx, video.insetBy(dx: -20, dy: -40), typing: true)
      ctx.onCleanup { cover.close() }
      try await ctx.waitUntil("the covered video floats", timeout: 5) { p.tab.liveState.isInPictureInPicture && !pips.windows().isEmpty }
      // From the float's first look, every 20 ms for 3 s: a line whenever the keyboard's state changes; a, b and c typed
      // at 0.2, 1 and 2 s.
      let opened = Date()
      var keyAt: [Int] = []
      var last = ""
      var sent = 0
      let keys: [(Double, CGKeyCode)] = [(0.2, 0), (1.0, 11), (2.0, 8)]
      while Date().timeIntervalSince(opened) < 3.0 {
        let ms = Int(Date().timeIntervalSince(opened) * 1000)
        let floatKey = pips.windows().contains { $0.isKeyWindow }
        if floatKey { keyAt.append(ms) }
        let state = "float key \(floatKey), key window \(NSApp.keyWindow.map { NSStringFromClass(type(of: $0)) } ?? "none"), " +
          "active \(NSApp.isActive), front \(NSWorkspace.shared.frontmostApplication?.processIdentifier == cover.pid ? "the other app" : NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")"
        if state != last { ctx.log("+\(ms) ms: \(state)"); last = state }
        if sent < keys.count, Date().timeIntervalSince(opened) >= keys[sent].0 { FloatMouse.key(keys[sent].1); ctx.log("+\(ms) ms: key \(sent + 1) sent"); sent += 1 }
        // 50 Hz real-time key-window and key-delivery observation loop over 3.0 s.
        try? await Task.sleep(nanoseconds: 20_000_000)
      }
      _ = await ctx.poll(timeout: 1.5, interval: 0.05) { cover.typed() == "abc" }
      let typed = cover.typed()
      ctx.log("the other app's field holds \"\(typed)\"; key presses Dew saw: \(dewKeys)")
      ctx.expect(keyAt.isEmpty, "the float doesn't take the keyboard as it opens", "key from +\(keyAt.first ?? -1) to +\(keyAt.last ?? -1) ms")
      ctx.expect(typed == "abc" && dewKeys == 0, "keys typed as it opens reach the other app", "its field \"\(typed)\", Dew saw \(dewKeys)")
      ctx.expect(NSWorkspace.shared.frontmostApplication?.processIdentifier == cover.pid, "the other app stays in front")
    }

    // The floating video is a non-activating panel (Chromium patch 0098), as the system's own is: used from another
    // app, that app stays in front. A first click on play / pause acts (with its controls hidden before), a drag moves
    // it, a corner drag sizes it, and once clicked the space bar and the arrows reach it.
    s.test("now playing: the floating video clicked, dragged, sized and typed into from another app leaves that app in front, and a first click on play / pause acts",
           timeout: 300, requires: web.union([.foreground])) { ctx in
      guard NSClassFromString("DewNativeWidgetMacFramelessNSPanel") != nil else {
        try ctx.skip("the engine's floating video isn't a non-activating panel (Chromium patch 0098)")
      }
      let p = try await NowPlayingScene(ctx, query: ["mode": "video"])
      ctx.onCleanup { if p.tab.liveState.isInPictureInPicture { p.browser.exitPictureInPicture() } }
      @MainActor func float() -> NSWindow? { NSApp.windows.first { $0.isVisible && $0.level == .floating && NSStringFromClass(type(of: $0)).contains("NativeWidgetMac") } }
      @MainActor func paused() async -> Bool { (try? await ctx.js(p.browser, "document.getElementById('a').paused")) == .bool(true) }
      @MainActor func seekTo() async -> Double { if case .number(let n)? = try? await ctx.js(p.browser, "window.__seekTo") { return n }; return -1 }
      @MainActor func otherInFront(_ what: String) {
        ctx.expect(NSWorkspace.shared.frontmostApplication != NSRunningApplication.current, "\(what): the other app stays in front",
                   NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")
      }
      @MainActor func press(_ at: NSPoint) async {
        await FloatMouse.move(to: at)
        await ctx.sleep(0.5)
        FloatMouse.post(.leftMouseDown, at)
        try? await Task.sleep(nanoseconds: 80_000_000)
        FloatMouse.post(.leftMouseUp, at)
      }
      try await p.play()
      try await ctx.waitUntil("the session is a video's", timeout: 5) { p.tab.liveState.mediaSession?.hasVideo == true }
      try await p.leave()
      _ = try await p.waitForCard()
      try await p.click("pip")
      try await ctx.waitUntil("floating", timeout: 8) { p.tab.liveState.isInPictureInPicture && float() != nil }
      let w = try ctx.unwrap(float(), "the float")
      ctx.expect(w.isKind(of: NSPanel.self) && w.styleMask.contains(.nonactivatingPanel), "the float is a non-activating panel",
                 "\(NSStringFromClass(type(of: w))) style \(String(w.styleMask.rawValue, radix: 16))")
      let cover = try await E2EOtherAppWindow(ctx, NSRect(x: 40, y: 600, width: 400, height: 250))
      ctx.onCleanup { cover.close() }
      try await ctx.waitUntil("other app in front", timeout: 3) {
        NSWorkspace.shared.frontmostApplication != NSRunningApplication.current
      }
      // Away from the float until its controls hide: the click below is a first click.
      await FloatMouse.move(to: NSPoint(x: 60, y: 60))
      // wait for Chromium PiP controls to auto-hide so the next click is a true first click.
      await ctx.sleep(3.5)
      let before = await paused()
      await press(NSPoint(x: w.frame.midX, y: w.frame.midY))
      _ = await ctx.poll(timeout: 2, interval: 0.05) { await paused() != before }
      _ = await ctx.poll(timeout: 1) { NSWorkspace.shared.frontmostApplication == NSRunningApplication.current }
      ctx.expect(await paused() != before, "a first click on play / pause acts")
      otherInFront("a click on the float")
      if await paused() {
        await press(NSPoint(x: w.frame.midX, y: w.frame.midY))
        _ = await ctx.poll(timeout: 2, interval: 0.05) { !(await paused()) }
      }
      let start = w.frame
      await FloatMouse.drag(from: NSPoint(x: start.minX + start.width * 0.25, y: start.maxY - start.height * 0.22), by: CGVector(dx: -90, dy: 60))
      _ = await ctx.poll(timeout: 2, interval: 0.05) { abs(w.frame.minX - start.minX) > 40 }
      try await ctx.waitUntilSteady("the dragged float holds still") { w.frame }
      ctx.expect(abs(w.frame.minX - start.minX) > 40, "a drag moves the float", "\(w.frame) from \(start)")
      otherInFront("a drag of the float")
      let sized = w.frame
      await FloatMouse.drag(from: NSPoint(x: sized.minX + 3, y: sized.minY + 3), by: CGVector(dx: -60, dy: -40))
      _ = await ctx.poll(timeout: 2, interval: 0.05) { w.frame.width > sized.width + 20 }
      try await self.windowAtRest(ctx, "resized float settled", in: w)
      ctx.expect(w.frame.width > sized.width + 20, "a corner drag sizes the float", "\(Int(sized.width)) to \(Int(w.frame.width)) wide")
      otherInFront("a corner drag")
      // A click on the float gives it the keyboard (the other app still in front), for as long as the pointer stays on
      // it: the space bar and the arrows reach it.
      await press(NSPoint(x: w.frame.minX + w.frame.width * 0.25, y: w.frame.maxY - w.frame.height * 0.22))
      _ = await ctx.poll(timeout: 2, interval: 0.05) { w.isKeyWindow && NSEvent.pressedMouseButtons == 0 }
      // Chromium PiP post-click focus settle so mouseUp and widget key focus land before Space.
      await ctx.sleep(0.5)
      ctx.expect(w.isKeyWindow, "a click on the float gives it the keyboard", "key window \(NSApp.keyWindow.map { NSStringFromClass(type(of: $0)) } ?? "none")")
      // Dew is still in the background (`NSApp.isActive` reads true now): another device's key request or an agent's
      // question is notified (`NeedsYou.notifies`, the gate both go through), since no needs-you card shows in a browser
      // window behind the app in front.
      ctx.expect(p.app.services.needsYou.notifies("float-\(UUID().uuidString)"),
                 "with the float's keyboard, a key request or an agent's question is notified, not a card",
                 "NSApp.isActive \(NSApp.isActive), card host \(p.app.services.needsYou.pickHost().map { "\($0)" } ?? "none")")
      let playing = await paused()
      FloatMouse.key(49)
      _ = await ctx.poll(timeout: 2, interval: 0.05) { await paused() != playing }
      ctx.expect(await paused() != playing, "the space bar plays or pauses the floating video")
      // The arrows, on the video paused (the clip is 6 s and loops): where each seek went, read as it starts.
      _ = try? await ctx.js(p.browser, "(function () { const v = document.getElementById('a'); v.pause(); window.__seekTo = -1; v.addEventListener('seeking', function () { window.__seekTo = v.currentTime; }); v.currentTime = 0.5; return 1; })()")
      _ = await ctx.poll(timeout: 2, interval: 0.05) {
        (try? await ctx.js(p.browser, "document.getElementById('a').paused && !document.getElementById('a').seeking && Math.abs(document.getElementById('a').currentTime - 0.5) < 0.2")) == .bool(true)
      }
      FloatMouse.key(124)
      _ = await ctx.poll(timeout: 2, interval: 0.05) { await seekTo() > 0.5 }
      let ahead = await seekTo()
      ctx.expect(ahead > 0.5, "→ skips the floating video ahead", "from 0.5 to \(ahead)")
      _ = try? await ctx.js(p.browser, "(function () { window.__seekTo = -1; document.getElementById('a').currentTime = 3; return 1; })()")
      _ = await ctx.poll(timeout: 2, interval: 0.05) {
        (try? await ctx.js(p.browser, "!document.getElementById('a').seeking && Math.abs(document.getElementById('a').currentTime - 3) < 0.2")) == .bool(true)
      }
      FloatMouse.key(123)
      _ = await ctx.poll(timeout: 2, interval: 0.05) { let t = await seekTo(); return t >= 0 && t < 3 }
      let back = await seekTo()
      ctx.expect(back >= 0 && back < 3, "← skips it back", "from 3 to \(back)")
      otherInFront("keys on the float")
      // A press held on the float past the idle time (below) keeps the keyboard there until it's let go.
      let held = NSPoint(x: w.frame.midX, y: w.frame.midY)
      await FloatMouse.move(to: held)
      // Chromium PiP hover settle before starting press-and-hold.
      await ctx.sleep(0.5)
      FloatMouse.post(.leftMouseDown, held)
      // hold past the keyboard hand-back idle timeout.
      await ctx.sleep(3.8)
      let keptHeld = w.isKeyWindow
      FloatMouse.post(.leftMouseUp, held)
      try await self.windowAtRest(ctx, "after held press release", in: w)
      ctx.expect(keptHeld, "a press held on the float keeps the keyboard there past the idle time")
      cover.close()

      // The keyboard goes back once the pointer leaves the float or after a few seconds with nothing pressed on it, keys
      // typed then reaching the app in front: with the browser window on screen, minimized, or Dew hidden (no window of
      // Dew's to hand it to).
      ctx.onCleanup {
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        if p.w.isMiniaturized { p.w.deminiaturize(nil) }
      }
      for how in ["idle, the pointer on the float", "the pointer off the float", "the window minimized", "Dew hidden"] {
        if how == "the window minimized" {
          p.w.miniaturize(nil)
          try await ctx.waitUntil("\(how): the window minimized", timeout: 5) { p.w.isMiniaturized }
        } else if how == "Dew hidden" {
          NSApp.hide(nil)
          try await ctx.waitUntil("\(how): Dew hidden", timeout: 5) { NSApp.isHidden }
        }
        try await self.windowAtRest(ctx, "\(how): float settled", in: w)
        // The float stays up minimized or hidden: these are the cases with no window of Dew's to hand the keyboard to.
        // Dew looks at the windows again up to 0.4 s after such a change: a float it then closes is seen going.
        _ = await ctx.poll(timeout: 0.6) { !w.isVisible }
        guard ctx.expect(w.isVisible, "\(how): the float stays up") else {
          if NSApp.isHidden { NSApp.unhideWithoutActivation() }
          if p.w.isMiniaturized { p.w.deminiaturize(nil) }
          continue
        }
        // The other app's window, with a text field that has its keyboard, on the side of the screen the float isn't.
        let area = try ctx.unwrap(NSScreen.screens.first, "the main display").visibleFrame
        let left = w.frame.midX > area.midX
        let rect = NSRect(x: left ? area.minX + 40 : area.maxX - 460, y: area.midY - 60, width: 420, height: 120)
        let typer = try await CoverWindow(ctx, rect, typing: true)
        try await ctx.waitUntil("\(how): the other app in front", timeout: 5) {
          NSWorkspace.shared.frontmostApplication?.processIdentifier == typer.pid
        }
        let at = NSPoint(x: w.frame.midX, y: w.frame.midY)
        let clicked = Date()
        await press(at)
        _ = await ctx.poll(timeout: 2, interval: 0.05) { w.isKeyWindow }
        ctx.expect(w.isKeyWindow, "\(how): a click on the float gives it the keyboard",
                   "key window \(NSApp.keyWindow.map { NSStringFromClass(type(of: $0)) } ?? "none")")
        if how.hasPrefix("idle") {
          // Still on it: the press itself was the last input.
          FloatMouse.post(.mouseMoved, NSPoint(x: at.x + 6, y: at.y))
        } else {
          await FloatMouse.move(to: NSPoint(x: rect.midX, y: rect.maxY - 30))
        }
        let back = await ctx.poll(timeout: how.hasPrefix("idle") ? 4.5 : 2, interval: 0.05) { !w.isKeyWindow }
        let backMs = Int(Date().timeIntervalSince(clicked) * 1000)
        ctx.expect(back, "\(how): the float gives the keyboard back", "still key \(backMs) ms after the click")
        let playing = await paused()
        // 100 ms inter-keystroke typing cadence into the external app window.
        for key: CGKeyCode in [0, 11, 8] { FloatMouse.key(key); try? await Task.sleep(nanoseconds: 100_000_000) }
        _ = await ctx.poll(timeout: 2, interval: 0.05) { typer.typed() == "abc" }
        ctx.expect(typer.typed() == "abc", "\(how): keys typed then reach the app in front", "its field \"\(typer.typed())\"")
        ctx.expect(await paused() == playing, "\(how): the keys don't reach the float")
        otherInFront(how)
        // NSApp.isActive, which reads true while the float has the keyboard, reads false again after the hand-back (about
        // 1.2 s after it).
        let inactive = await ctx.poll(timeout: 4, interval: 0.05) { !NSApp.isActive }
        let inactiveMs = Int(Date().timeIntervalSince(clicked) * 1000)
        ctx.expect(inactive, "\(how): Dew isn't active after the hand-back",
                   "NSApp.isActive still true \(inactiveMs) ms after the click, key window " +
                   (NSApp.keyWindow.map { NSStringFromClass(type(of: $0)) } ?? "none"))
        ctx.log("\(how): keyboard back \(backMs) ms after the click; NSApp.isActive false \(inactiveMs) ms after it")
        typer.close()
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        if p.w.isMiniaturized {
          p.w.deminiaturize(nil)
          try await ctx.waitUntil("\(how): the window back", timeout: 5) { !p.w.isMiniaturized }
        }
      }
      // Back in Dew after: its browser window takes the keyboard as usual.
      NSApp.activate(ignoringOtherApps: true)
      p.w.makeKeyAndOrderFront(nil)
      let dewKey = await ctx.poll(timeout: 3, interval: 0.05) { NSApp.isActive && NSApp.keyWindow === p.w }
      ctx.expect(dewKey, "back in Dew, its browser window has the keyboard",
                 "active \(NSApp.isActive), key window \(NSApp.keyWindow.map { NSStringFromClass(type(of: $0)) } ?? "none")")
    }

    // The float's three center buttons (play / pause, back 10 s, forward 10 s) on a page with its own Media Session
    // handlers (its own play / pause, seekbackward / seekforward / seekto): each reaches the page, and the float stays,
    // with another app in front or Dew. A click on the float from another app isn't the person coming back.
    s.test("now playing: the floating video's play / pause, back 10 s and forward 10 s reach a page with its own media handlers, from another app or Dew, and the float stays",
           timeout: 300, requires: web.union([.foreground])) { ctx in
      let p = try await NowPlayingScene(ctx, query: ["mode": "video", "own": "1"])
      ctx.onCleanup { if p.tab.liveState.isInPictureInPicture { p.browser.exitPictureInPicture() } }
      @MainActor func float() -> NSWindow? { NSApp.windows.first { $0.isVisible && $0.level == .floating && NSStringFromClass(type(of: $0)).contains("NativeWidgetMac") } }
      @MainActor func number(_ e: String) async -> Double { if case .number(let n)? = try? await ctx.js(p.browser, e) { return n }; return -1 }
      try await p.play()
      try await ctx.waitUntil("the session is a video's", timeout: 5) { p.tab.liveState.mediaSession?.hasVideo == true }
      _ = try? await ctx.js(p.browser, """
        (function () { const v = document.getElementById('a'); window.__seek = {back: 0, fwd: 0, to: 0, by: 0};
          navigator.mediaSession.setActionHandler('seekbackward', function (d) { window.__seek.back++; window.__seek.by = -((d && d.seekOffset) || 10); });
          navigator.mediaSession.setActionHandler('seekforward', function (d) { window.__seek.fwd++; window.__seek.by = (d && d.seekOffset) || 10; });
          navigator.mediaSession.setActionHandler('seekto', function (d) { window.__seek.to++; window.__seek.by = d.seekTime - v.currentTime; });
          return 1; })()
        """)
      try await p.leave()
      _ = try await p.waitForCard()
      try await p.click("pip")
      try await ctx.waitUntil("floating", timeout: 8) { p.tab.liveState.isInPictureInPicture && float() != nil }
      // wait past the 5 s title auto-hide on a page's first float.
      await ctx.sleep(5.5)
      let w = try ctx.unwrap(float(), "the float")
      let panel = NSClassFromString("DewNativeWidgetMacFramelessNSPanel") != nil
      for other in [true, false] {
        let from = other ? "from another app" : "from Dew"
        var cover: E2EOtherAppWindow?
        if other { cover = try await E2EOtherAppWindow(ctx, NSRect(x: 40, y: 600, width: 400, height: 250)) } else {
          NSApp.activate(ignoringOtherApps: true); p.w.makeKeyAndOrderFront(nil)
        }
        try await ctx.waitUntil("\(from): front app ready", timeout: 3) {
          other ? (NSWorkspace.shared.frontmostApplication != NSRunningApplication.current) : (NSApp.isActive && p.w.isKeyWindow)
        }
        for button in ["play / pause", "back 10 s", "forward 10 s"] {
          let f = w.frame
          let y = f.minY + f.height / 2 + 15
          let at = button == "play / pause" ? NSPoint(x: f.midX, y: y) : NSPoint(x: f.midX + (button == "back 10 s" ? -54 : 54), y: y)
          let paused0 = await number("document.getElementById('a').paused ? 1 : 0")
          let seeks0 = await number("window.__seek.back + window.__seek.fwd + window.__seek.to")
          // Over the button first, as a person's pointer comes (the controls show on hover).
          await FloatMouse.move(to: at)
          await ctx.sleep(0.8)
          FloatMouse.post(.leftMouseDown, at)
          try? await Task.sleep(nanoseconds: 80_000_000)
          FloatMouse.post(.leftMouseUp, at)
          if button == "play / pause" {
            _ = await ctx.poll(timeout: 2, interval: 0.05) { await number("document.getElementById('a').paused ? 1 : 0") != paused0 }
            ctx.expect(await number("document.getElementById('a').paused ? 1 : 0") != paused0, "\(from), \(button) plays or pauses the page")
            if await number("document.getElementById('a').paused ? 1 : 0") == 1 { _ = try? await ctx.js(p.browser, "document.getElementById('a').play(), 1") }
          } else {
            _ = await ctx.poll(timeout: 2, interval: 0.05) { await number("window.__seek.back + window.__seek.fwd + window.__seek.to") > seeks0 }
            // The clip is 6 s and loops: the handler's asked offset, not the time after, says which way it went.
            let by = await number("window.__seek.by")
            ctx.expect(await number("window.__seek.back + window.__seek.fwd + window.__seek.to") > seeks0, "\(from), \(button) reaches the page's handler")
            ctx.expect(button == "back 10 s" ? by < 0 : by > 0, "\(from), \(button) seeks that way", "by \(by) s")
          }
          _ = await ctx.poll(timeout: 1) {
            !p.tab.liveState.isInPictureInPicture || float() !== w
              || (other && panel && NSWorkspace.shared.frontmostApplication == NSRunningApplication.current)
          }
          ctx.expect(p.tab.liveState.isInPictureInPicture && float() === w, "\(from), after \(button) the float stays (not closed and opened again)")
          if other && panel {
            ctx.expect(NSWorkspace.shared.frontmostApplication != NSRunningApplication.current, "\(from), after \(button) the other app stays in front")
          }
          await FloatMouse.move(to: NSPoint(x: 60, y: 60))
          try await self.windowAtRest(ctx, "\(from): after \(button)", in: w)
        }
        cover?.close()
        try await self.windowAtRest(ctx, "\(from): cover closed", in: p.w)
      }
    }

    // Back to tab pressed from another app, on 15 floats of one page in a row (another app's window over the video). With
    // Chromium patch 0100, the first float is pressed at a set time: the pointer comes onto the button about 4 s after it
    // shows and presses about 1.5 s later without moving, across the 5 s a page's first float keeps its title up. Its
    // controls must stay up under the pointer then, or the press drags the float instead. Without the patch, the first is
    // pressed as the others are. The others come from the main display's menu bar (across displays when the float is on
    // another one) or from just off the float.
    s.test("auto picture in picture: back to tab pressed from another app works on every float, the first one too",
           timeout: 600, requires: web.union([.foreground])) { ctx in
      let p = try await NowPlayingScene(ctx, query: ["mode": "video"])
      let pips = AutoPictureInPictureScene(ctx, p.app)
      ctx.onCleanup { if p.tab.liveState.isInPictureInPicture { p.browser.exitPictureInPicture() } }
      @MainActor func paused() async -> Bool { (try? await ctx.js(p.browser, "document.getElementById('a').paused")) == .bool(true) }
      try await p.play()
      try await ctx.waitUntil("the session is a video's", timeout: 5) { p.tab.liveState.mediaSession?.hasVideo == true }
      let timedFirst = ctx.hasChromiumPatch("pip-controls-stay-under-pointer")
      if !timedFirst { ctx.log("this engine has no Chromium patch 0100: press 1 isn't held across the float's first 5 s") }
      var times: [Int] = [], failed: [Int] = []
      for i in 1...15 {
        NSApp.activate(ignoringOtherApps: true); p.w.makeKeyAndOrderFront(nil)
        _ = await ctx.poll(timeout: 5, interval: 0.1) { NSApp.isActive && p.w.isKeyWindow }
        if p.d.e2eActiveTabID() == p.other {
          try? await p.back()
          _ = await ctx.poll(timeout: 3) { p.w.contentView.map { Self.layersAtRest(in: $0) } ?? true }
        }
        if await paused() { try? await p.play() }
        try await self.windowAtRest(ctx, "press \(i): ready before cover", in: p.w)
        let video = try await pips.videoOnScreen(p.browser, id: "a")
        let cover = try await CoverWindow(ctx, video.insetBy(dx: -20, dy: -20))
        let floated = await ctx.poll(timeout: 8, interval: 0.05) { p.tab.liveState.isInPictureInPicture && !pips.windows().isEmpty }
        let shown = Date()
        guard floated, let w = pips.windows().first else { ctx.expect(false, "press \(i): it floats"); cover.close(); continue }
        let f = w.frame
        let at = NSPoint(x: f.maxX - 40, y: f.maxY - 17)
        @MainActor func since() -> Double { Date().timeIntervalSince(shown) }
        if i == 1 && timedFirst {
          // From just above the button: a short move, so the pointer is on it well before the 5 s, however wide the float.
          FloatMouse.post(.mouseMoved, NSPoint(x: at.x, y: at.y + 40))
          // hold approaching and crossing the 5 s title auto-hide boundary.
          await ctx.sleep(max(0, 3.6 - since()))
          let moving = since()
          await FloatMouse.move(to: at)
          let still = since()
          await ctx.sleep(max(0, 5.5 - since()))
          let pressing = since()
          ctx.log(String(format: "press 1: onto the button from %.2f s to %.2f s after the float showed, pressed at %.2f s", moving, still, pressing))
          ctx.expect(still < 4.85 && pressing > 5.2, "press 1 comes onto the button before the float's 5 s and presses after them, without moving",
                     String(format: "on it %.2f s, pressed %.2f s", still, pressing))
        } else {
          try await self.windowAtRest(ctx, "press \(i): float settled", in: w)
          let main = NSScreen.screens.first?.frame ?? .zero
          let startSpot = i % 2 == 1 ? NSPoint(x: main.midX, y: main.maxY - 12) : NSPoint(x: f.minX - 80, y: f.maxY + 40)
          FloatMouse.post(.mouseMoved, startSpot)
          _ = await ctx.poll(timeout: 0.4, interval: 0.02) {
            hypot(NSEvent.mouseLocation.x - startSpot.x, NSEvent.mouseLocation.y - startSpot.y) < 4
          }
          await FloatMouse.move(to: at)
          await ctx.sleep(0.6)
        }
        FloatMouse.post(.leftMouseDown, at)
        try? await Task.sleep(nanoseconds: 80_000_000)
        FloatMouse.post(.leftMouseUp, at)
        let start = Date()
        let ok = await ctx.poll(timeout: 6, interval: 0.02) {
          NSWorkspace.shared.frontmostApplication == .current && p.d.e2eActiveTabID() == p.id && !p.tab.liveState.isInPictureInPicture
        }
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        ctx.log("press \(i): \(ok ? "back in \(ms) ms" : "MISSED") | float at \(NSStringFromRect(f)) | still floating \(p.tab.liveState.isInPictureInPicture)")
        if ok { times.append(ms) } else {
          failed.append(i)
          if let w2 = pips.windows().first { _ = ctx.capture(w2, "press-\(i)-missed") }
        }
        cover.close()
        if p.tab.liveState.isInPictureInPicture { p.browser.exitPictureInPicture() }
        _ = await ctx.poll(timeout: 4, interval: 0.05) { !p.tab.liveState.isInPictureInPicture && pips.windows().isEmpty }
      }
      let sorted = times.sorted()
      ctx.log("back to tab: \(times.count) back, missed \(failed); ms median \(sorted.isEmpty ? 0 : sorted[sorted.count / 2]) max \(sorted.last ?? 0)")
      ctx.expect(failed.isEmpty, "back to tab brings Dew forward with the page every time", "missed presses \(failed)")
    }

    s.test("auto picture in picture: Settings › Pages & Links has its switch, on by default", requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      ctx.expect(app.preferences.automaticPictureInPicture, "on")
      env.modals.present(.accountPreferences(.pagesAndLinks))
      ctx.onCleanup { env.modals.dismiss() }
      _ = try await ctx.visibleControl("preferences.toggle.Automatic Picture in Picture", in: w, "Automatic Picture in Picture",
                                       scrollingIn: "preferences.pagesAndLinks.list")
      // Its row whole, above the page's end.
      if let list = E2EViewFrames.frame("preferences.pagesAndLinks.list", in: w) {
        E2EInput.scroll(dy: -list.height, at: NSPoint(x: list.midX, y: list.midY), in: w)
      }
      try await self.windowAtRest(ctx, "auto-pip setting scrolled", in: w)
      _ = ctx.capture(w, "auto-pip-setting")
    }
  }
}

/// Automatic Picture in Picture armed for one test (E2E runs have it off: `AutoPictureInPictureController.isArmed`), with
/// its setting on; both put back after.
@MainActor
struct AutoPictureInPictureScene {
  let ctx: E2EContext

  init(_ ctx: E2EContext, _ app: AppState) {
    self.ctx = ctx
    let controller = app.services.autoPictureInPicture!
    let (armed, on) = (controller.isArmed, app.preferences.automaticPictureInPicture)
    controller.isArmed = true
    app.setBoolPreference(.automaticPictureInPicture, true)
    ctx.onCleanup {
      controller.isArmed = armed
      app.setBoolPreference(.automaticPictureInPicture, on)
    }
  }

  /// Chromium's floating video windows on screen.
  func windows() -> [NSWindow] {
    NSApp.windows.filter { $0.isVisible && $0.level == .floating && NSStringFromClass(type(of: $0)).contains("NativeWidgetMac") }
  }

  /// Chromium's floating video windows the window server has on screen now (not just ordered in: a window of a hidden
  /// app is listed by AppKit but not shown).
  func onScreen() -> [[String: Any]] {
    let me = ProcessInfo.processInfo.processIdentifier
    let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
    return list.filter { info in
      guard (info[kCGWindowOwnerPID as String] as? Int32) == me,
            (info[kCGWindowLayer as String] as? Int) == Int(CGWindowLevelForKey(.floatingWindow)),
            let bounds = info[kCGWindowBounds as String] as? [String: Any],
            let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return false }
      return rect.width >= 100 && rect.height >= 60
    }
  }

  /// How long from now until the player card first shows for the scene's page, and until its video first floats (nil:
  /// not within `timeout`), looked at every 20 ms.
  fileprivate func cardAndFloat(_ p: NowPlayingScene, timeout: TimeInterval = 5) async -> (card: TimeInterval?, float: TimeInterval?) {
    let start = Date()
    var card: TimeInterval?, float: TimeInterval?
    _ = await ctx.poll(timeout: timeout, interval: 0.02) {
      let now = Date().timeIntervalSince(start)
      if card == nil, p.app.nowPlaying.card?.id == p.tab.id { card = now }
      if float == nil, p.tab.liveState.isInPictureInPicture { float = now }
      return card != nil && float != nil
    }
    return (card, float)
  }

  /// The card and the float came, within 0.3 s of each other (the float's own time to open included).
  func expectTogether(_ times: (card: TimeInterval?, float: TimeInterval?), _ what: String) {
    let text = "card at " + (times.card.map { String(format: "%.2f s", $0) } ?? "none") + ", float at "
      + (times.float.map { String(format: "%.2f s", $0) } ?? "none")
    ctx.log("\(what): \(text)")
    guard let card = times.card, let float = times.float else {
      ctx.expect(false, "\(what): the card and the float both come", text)
      return
    }
    ctx.expect(abs(card - float) < 0.3, "\(what): the card comes with the float", text)
  }

  /// Nothing floats for `tab` well past the delay.
  func expectNone(_ tab: BrowserTab, _ what: String, wait: TimeInterval = AutoPictureInPicture.delay + 1.2) async {
    let floated = await ctx.poll(timeout: wait) { tab.liveState.isInPictureInPicture }
    ctx.expect(!floated, what)
  }

  /// The page's video `id` on screen (AppKit's points, bottom-left origin).
  func videoOnScreen(_ browser: any BrowserHandle, id: String) async throws -> NSRect {
    let json = try await ctx.js(browser, """
      (() => { const r = document.getElementById(\(ctx.jsString(id))).getBoundingClientRect();
        return [r.left, r.top, r.width, r.height, window.innerWidth]; })()
      """)
    guard case .array(let parts) = json, parts.count == 5 else { throw E2EFailure(description: "the video's place: \(json)") }
    let n: [CGFloat] = parts.map { value -> CGFloat in
      if case .number(let v) = value { return CGFloat(v) }
      return 0
    }
    let view = browser.view
    let window = try ctx.unwrap(view.window, "the page's window")
    let b = view.bounds
    let scale: CGFloat = b.width / max(1, n[4])
    let top: CGFloat = n[1] * scale, height: CGFloat = n[3] * scale
    let y: CGFloat = view.isFlipped ? b.minY + top : b.maxY - top - height
    let inView = NSRect(x: b.minX + n[0] * scale, y: y, width: n[2] * scale, height: height)
    return window.convertToScreen(view.convert(inView, to: nil))
  }

  /// The whole main screen as the system captures it (other apps' windows included, which Dew's own captures leave out:
  /// WebKit's floating window is the system's, and covering windows are another app's). Only in a run with screen captures.
  func systemScreenshot(_ name: String) {
    guard E2ECapture.screenCaptureAllowed, !E2EBackground.enabled else { return }
    let file = FileManager.default.temporaryDirectory.appending(path: "\(name)-\(UUID().uuidString).png")
    let shot = Process()
    shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    shot.arguments = ["-x", "-m", file.path]
    try? shot.run()
    shot.waitUntilExit()
    if let png = try? Data(contentsOf: file) { _ = ctx.attach(png, name: "\(name).png") }
    try? FileManager.default.removeItem(at: file)
  }
}

/// One look at the screen around a press on the float (the minimize and close spec), `at` ms after the press.
private struct FloatPressLook {
  var dewAbove: Bool
  var front: Int32?
  var menu: Int32?
  /// When the front and the menu bar were read, ms after the press began, and how long that read took.
  var at: Double
  var took: Double
}

/// Who's in front, read every 2 ms on a thread of its own, from macOS itself rather than `NSWorkspace` (which the main
/// thread updates, late): LaunchServices' front app (whose menus the menu bar shows) and the window server's key focus,
/// as AppKit asks them (`E2EBackgroundKeyFocus`). Times are ms since it started.
private final class FrontSampler: @unchecked Sendable {
  struct Look {
    var at: Double
    var dewFront: Bool
    var dewKeyFocus: Bool
    /// Both reads answered (no error): only then do the two above say anything.
    var read: Bool
    /// How long the reads took, ms.
    var took: Double
  }
  /// This macOS has the calls (they're looked up by name). Without them every look says nothing.
  static var hasCalls: Bool { frontProcess != nil && keyFocusProcess != nil && equalProcess != nil }
  private typealias FrontProcess = @convention(c) (UnsafeMutablePointer<UInt32>) -> Int32
  private typealias KeyFocusProcess = @convention(c) (UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<UInt8>) -> Int32
  private typealias EqualProcess = @convention(c) (UnsafePointer<UInt32>, UnsafePointer<UInt32>) -> UInt8
  nonisolated(unsafe) private static let lookup = UnsafeMutableRawPointer(bitPattern: -2)   // RTLD_DEFAULT
  nonisolated(unsafe) private static let frontProcess = dlsym(lookup, "_CPSGetFrontProcess").map { unsafeBitCast($0, to: FrontProcess.self) }
  nonisolated(unsafe) private static let keyFocusProcess = dlsym(lookup, "CPSGetKeyFocusProcess").map { unsafeBitCast($0, to: KeyFocusProcess.self) }
  nonisolated(unsafe) private static let equalProcess = dlsym(lookup, "_CPSEqualProcess").map { unsafeBitCast($0, to: EqualProcess.self) }

  private let start = ProcessInfo.processInfo.systemUptime
  private let lock = NSLock()
  private var looks: [Look] = []
  private var running = true
  private let done = DispatchSemaphore(value: 0)

  init() {
    let thread = Thread { [self] in
      let current: [UInt32] = [0, 2]   // kCurrentProcess
      while lock.withLock({ running }) {
        let asked = ProcessInfo.processInfo.systemUptime
        var front: [UInt32] = [0, 0], focus: [UInt32] = [0, 0], flag: UInt8 = 0
        let frontRead = Self.frontProcess.map { $0(&front) } ?? -1
        let focusRead = Self.keyFocusProcess.map { $0(&focus, &flag) } ?? -1
        let read = ProcessInfo.processInfo.systemUptime
        let dewFront = frontRead == 0 && (Self.equalProcess.map { $0(front, current) & 1 == 1 } ?? false)
        let dewFocus = focusRead == 0 && (Self.equalProcess.map { $0(focus, current) & 1 == 1 } ?? false)
        let look = Look(at: (read - start) * 1000, dewFront: dewFront, dewKeyFocus: dewFocus,
                        read: frontRead == 0 && focusRead == 0 && Self.equalProcess != nil, took: (read - asked) * 1000)
        lock.withLock { looks.append(look) }
        usleep(2000)
      }
      done.signal()
    }
    thread.qualityOfService = .userInteractive
    thread.start()
  }

  /// Ms since it started.
  func now() -> Double { (ProcessInfo.processInfo.systemUptime - start) * 1000 }

  /// Stops it and gives every look.
  func stop() -> [Look] {
    lock.withLock { running = false }
    done.wait()
    return lock.withLock { looks }
  }
}

/// Whether Dew's event monitor saw a key.
private final class KeySeen: @unchecked Sendable {
  var got = false
}

/// A plain window of another app over `rect` (AppKit's screen points), brought in front: `osascript` running a script
/// that makes one window and puts its app in front, as switching to another app does. Closed with the test.
@MainActor
final class CoverWindow {
  private let process = Process()
  /// The other app's process.
  var pid: Int32 { process.processIdentifier }
  private let control = FileManager.default.temporaryDirectory.appending(path: "cover-window-\(UUID().uuidString).txt")

  /// - Parameter typing: a text field with the keyboard in it (a titled window, which can be key), what's typed in it
  ///   read by `typed()`.
  init(_ ctx: E2EContext, _ rect: NSRect, typing: Bool = false) async throws {
    FileManager.default.createFile(atPath: control.path, contents: Data())
    let control = self.control
    let script = """
      ObjC.import('Cocoa');
      const app = $.NSApplication.sharedApplication;
      app.setActivationPolicy(0);
      const w = $.NSWindow.alloc.initWithContentRectStyleMaskBackingDefer(
        $.NSMakeRect(\(rect.minX), \(rect.minY), \(rect.width), \(rect.height)), \(typing ? 1 : 0), 2, false);
      w.backgroundColor = $.NSColor.colorWithSRGBRedGreenBlueAlpha(0.2, 0.45, 0.55, 1);
      const field = \(typing) ? $.NSTextField.alloc.initWithFrame($.NSMakeRect(10, 10, \(max(rect.width - 20, 40)), 24)) : null;
      if (field) { w.contentView.addSubview(field); w.makeFirstResponder(field); }
      w.makeKeyAndOrderFront(null);
      // Asks for the front until it has it (2 s at most) or the test says it's settled, then never again, so Dew can take
      // it back; each other line of the control file ("x y") moves the window there.
      let seen = 0, turns = 0, asked = false;
      while (true) {
        if (!asked && turns++ < 40) {
          if (app.isActive) { asked = true; } else { app.activateIgnoringOtherApps(true); w.makeKeyAndOrderFront(null); }
        }
        if (field) {
          // Events handed out by hand (no app.run here), so keys reach the field; what it holds written each turn.
          const until = $.NSDate.dateWithTimeIntervalSinceNow(0.05);
          let e;
          while (!(e = app.nextEventMatchingMaskUntilDateInModeDequeue(4294967295, until, $.NSDefaultRunLoopMode, true)).isNil()) app.sendEvent(e);
          field.stringValue.writeToFileAtomicallyEncodingError('\(control.path).typed', true, 4, null);
        } else {
          $.NSRunLoop.currentRunLoop.runUntilDate($.NSDate.dateWithTimeIntervalSinceNow(0.05));
        }
        const text = $.NSString.stringWithContentsOfFileEncodingError('\(control.path)', 4, null);
        if (text.isNil()) continue;
        const lines = ObjC.unwrap(text).split('\\n').filter(l => l.length);
        for (; seen < lines.length; seen++) {
          if (lines[seen] === 'settled') { asked = true; continue; }
          if (lines[seen].startsWith('activate ')) {
            const target = $.NSRunningApplication.runningApplicationWithProcessIdentifier(Number(lines[seen].slice(9)));
            app.yieldActivationToApplication(target);
            target.activateWithOptions(0);
            continue;
          }
          const [x, y] = lines[seen].split(' ').map(Number);
          w.setFrameOrigin($.NSMakePoint(x, y));
        }
      }
      """
    process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    process.arguments = ["-l", "JavaScript", "-e", script]
    try process.run()
    let process = self.process
    ctx.onCleanup { if process.isRunning { process.terminate() } }
    // macOS hands the front over only when the app in front lets it: Dew lets the script's app have it, and as a last
    // resort steps back itself.
    let pid = process.processIdentifier
    let yielded = await ctx.poll(timeout: 3, interval: 0.2) {
      if NSApp.isActive, let other = NSRunningApplication(processIdentifier: pid) { NSApp.yieldActivation(to: other) }
      return !NSApp.isActive
    }
    if !yielded { NSApp.deactivate() }
    try await ctx.waitUntil("the other app in front", timeout: 5) { !NSApp.isActive }
    // Its script asks for the front until it sees it has it: once it's in front, told to stop (it reads the control file
    // each 50 ms turn), so Dew brought forward after isn't taken back.
    _ = await ctx.poll(timeout: 2, interval: 0.05) { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }
    write("settled")
    // wait across several 50 ms osascript loop turns so it reads "settled" before Dew reclaims focus.
    await ctx.sleep(0.2)
  }

  private func write(_ line: String) {
    guard let handle = try? FileHandle(forWritingTo: control) else { return }
    handle.seekToEndOfFile()
    handle.write(Data("\(line)\n".utf8))
    try? handle.close()
  }

  /// What its text field holds (`typing`).
  func typed() -> String { (try? String(contentsOf: URL(fileURLWithPath: control.path + ".typed"), encoding: .utf8)) ?? "" }

  /// Its app brings the app `pid` forward, as a launcher's "switch to" does: hands it the front and activates it (no
  /// reopen, nothing to open).
  func activate(pid: pid_t) {
    write("activate \(pid)")
  }

  /// Its window's bottom-left corner to `origin` (screen points), its app still in front.
  func move(to origin: NSPoint) {
    write("\(Int(origin.x)) \(Int(origin.y))")
  }

  func close() {
    if process.isRunning { process.terminate() }
    try? FileManager.default.removeItem(at: control)
  }
}

/// A workspace with a media page and another page to go to, in the main window.
@MainActor
private struct NowPlayingScene {
  let ctx: E2EContext
  let d: any E2EShellDriving
  let w: NSWindow
  let app: AppState
  let tree: E2ETree
  /// The media page.
  let id: String
  let tab: BrowserTab
  let browser: any BrowserHandle
  /// The page to leave it for.
  let other: String

  /// A new workspace, or (given one) another media page in it.
  init(_ ctx: E2EContext, path: String = "/media/session.html", query: [String: String] = [:], workspace: String? = nil,
       other: String? = nil) async throws {
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let url = try ctx.fixture(path, query)
    let id: String, tree: E2ETree, otherID: String
    if let workspace, let other {
      tree = E2ETree(ws: workspace, byName: [:], order: [])
      otherID = other
      id = await d.e2eCreateTab(url: url, workspaceID: workspace, parentID: nil, select: true)
    } else {
      tree = try await ctx.workspace(d, "Playing", tree: [("player", []), ("other", [])], urls: [url, try ctx.fixture("/tab", ["n": "other"])])
      id = tree["player"]
      otherID = tree["other"]
      await d.e2eSelectTab(id: id)
    }
    let library = app.library
    let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { library.tab(withID: $0) }, "the media page")
    let browser = try await ctx.readyBrowser(d, w, id)
    ctx.onCleanup { await d.e2eCloseTab(id: id) }
    self.ctx = ctx; self.d = d; self.w = w; self.app = app; self.tree = tree
    self.id = id; self.tab = tab; self.browser = browser; self.other = otherID
  }

  func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }

  /// The card's last row of points and the row under it are each even from end to end (its corners aside): nothing of
  /// its masked title line shows there.
  func expectPlainBottomEdge(_ ctx: E2EContext, _ what: String) {
    guard let card = cardView(), let image = E2ECapture.windowImage(w) else {
      ctx.expect(false, "\(what): the card and a picture of the window")
      return
    }
    for (name, y) in [("on", card.isFlipped ? card.bounds.maxY - 1 : card.bounds.minY + 1),
                      ("under", card.isFlipped ? card.bounds.maxY + 1 : card.bounds.minY - 1)] {
      let row = stride(from: card.bounds.minX + 16, through: card.bounds.maxX - 16, by: 1).compactMap {
        E2ECapture.pixel(in: card, at: NSPoint(x: $0, y: y), image: image)
      }
      guard row.count > 10 else {
        ctx.expect(false, "\(what): the row \(name) the card's bottom edge", "\(row.count) pixels")
        continue
      }
      let middle = row.sorted { ($0.r + $0.g + $0.b) < ($1.r + $1.g + $1.b) }[row.count / 2]
      let off = row.filter { !$0.close(to: middle, tolerance: 14) }
      ctx.expect(off.isEmpty, "\(what): nothing drawn \(name) the card's bottom edge",
                 "\(off.count) of \(row.count) pixels off \(middle): \(off.prefix(6))")
    }
  }

  /// The card's view in the window.
  func cardView() -> NowPlayingCard? {
    func find(_ view: NSView) -> NowPlayingCard? {
      if let card = view as? NowPlayingCard { return card }
      for sub in view.subviews { if let card = find(sub) { return card } }
      return nil
    }
    return w.contentView.flatMap(find)
  }
  func cardFrame() -> NSRect? { frame("sidebar.nowPlaying") }

  /// A value of the page's `window.__result`, by key path ("calls.next").
  func result(_ path: String) async -> JSONValue {
    let access = path.split(separator: ".").map { "[\(ctx.jsString(String($0)))]" }.joined()
    return (try? await ctx.js(browser, "(() => { try { return window.__result\(access) } catch (e) { return null } })()")) ?? .null
  }

  /// Starts the page's player and waits for its media session.
  func play() async throws {
    _ = try await ctx.js(browser, "document.getElementById('play').click(), true", userGesture: true)
    try await ctx.waitUntil("the page plays, with a media session", timeout: 10) { tab.liveState.mediaSession?.isPlaying == true }
  }

  /// To the other page: the media page is no longer on screen.
  func leave() async throws {
    await d.e2eSelectTab(id: other)
    try await ctx.waitUntil("on the other page", timeout: 5) { d.e2eActiveTabID() == other }
  }

  /// Back to the media page.
  func back() async throws {
    await d.e2eSelectTab(id: id)
    try await ctx.waitUntil("on the media page", timeout: 5) { d.e2eActiveTabID() == id }
  }

  /// Waits for the player card and sidebar animations to settle.
  func cardAtRest(_ what: String = "player card settled") async throws {
    try await UISuites().sidebarAtRest(ctx, what, in: w)
    if let card = cardView() {
      try await UISuites().waitViewAtRest(ctx, what) { card }
    }
  }

  @discardableResult
  func waitForCard(_ what: String = "the player card shows for the page") async throws -> NSRect {
    // At rest: the pointer wherever the last test left it isn't on the card.
    await pointerAway()
    try await ctx.waitUntil(what, timeout: 6) { cardFrame() != nil && app.nowPlaying.card?.id == tab.id }
    try await cardAtRest("\(what) settled")
    return try ctx.unwrap(cardFrame(), "the card's frame")
  }

  /// The card's notes (`NowPlayingNotes`), in the window.
  func notes() -> NowPlayingNotesView? {
    func find(_ view: NSView) -> NowPlayingNotesView? {
      if let notes = view as? NowPlayingNotesView { return notes }
      for sub in view.subviews { if let notes = find(sub) { return notes } }
      return nil
    }
    return w.contentView.flatMap(find)
  }

  /// Where the notes come out, in the window: the point the card puts at its icon's top center.
  func notesStart(_ notes: NowPlayingNotesView) -> NSPoint {
    let box = notes.convert(notes.bounds, to: nil)
    return NSPoint(x: box.minX + NowPlayingNotes.origin.x, y: box.maxY - NowPlayingNotes.origin.y)
  }

  /// The pointer onto the page, off the sidebar.
  func pointerAway() async {
    let content = w.contentView?.bounds ?? .zero
    await E2EInput.hover(to: NSPoint(x: content.maxX - 200, y: content.midY), in: w)
  }

  /// Clicks one of the card's parts ("play", "next", "mute", and on the grown card "open", "close", "page", "pip").
  func click(_ part: String) async throws {
    if self.frame("sidebar.nowPlaying.\(part)") == nil, let card = cardFrame() {
      // A part of the grown card: the pointer on the card first.
      await E2EInput.hover(to: NSPoint(x: card.midX, y: card.minY + 19), in: w)
      try await ctx.waitUntil("the card grows to show its \(part)", timeout: 3) { self.frame("sidebar.nowPlaying.\(part)") != nil }
      try await cardAtRest("grown card ready for \(part)")
    }
    let frame = try ctx.unwrap(self.frame("sidebar.nowPlaying.\(part)"), "the card's \(part)")
    let point = NSPoint(x: frame.midX, y: frame.midY)
    await E2EInput.hover(to: point, in: w)
    await E2EInput.click(at: point, in: w)
  }
}

/// The player card with a real site (explicit only: it needs the network and YouTube as it is that day): a YouTube video
/// left playing gets the card, with the title YouTube tells the media session, and the card's pause and play reach
/// the video. The page is muted at the Mac's side as soon as it exists (it still plays as far as the page knows), so
/// nothing is heard on the Mac the test runs on. Skipped behind a consent or sign-in wall, or when YouTube refuses to
/// play the video to the machine (its bot check).
final class NowPlayingWebSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("now-playing-web", explicitOnly: true) { s in
      s.test("YouTube: a video left playing gets the player card with its title; the card's pause and play reach the video",
             timeout: 150, requires: [.shellDriver, .realEngine]) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let wsID = await d.e2eCreateWorkspace(title: "E2E Now playing web \(Int.random(in: 100...999))")
        await d.e2eSelectWorkspace(id: wsID)
        let other = await d.e2eCreateTab(url: URL(string: "https://example.com/")!, workspaceID: wsID, parentID: nil, select: false)
        let id = await d.e2eCreateTab(url: URL(string: "https://www.youtube.com/watch?v=aqz-KE-bpKQ")!, workspaceID: wsID, parentID: nil, select: true)
        ctx.onCleanup { await d.e2eCloseTabs(ids: [id, other]) }
        _ = await ctx.poll(timeout: 10, interval: 0.005) { d.e2eBrowser(tabID: id) != nil }
        let b = try ctx.unwrap(d.e2eBrowser(tabID: id), "the video page's browser")
        b.setAudioMuted(true)
        let library = app.library
        let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { library.tab(withID: $0) }, "the video page")
        // It plays by itself, long before everything on the page has loaded; asked to if it waits for a click.
        @MainActor func wall() -> String? {
          let host = b.state.url?.host() ?? ""
          return host.hasPrefix("consent.") || host.hasPrefix("accounts.") ? host : nil
        }
        if !(await ctx.poll(timeout: 25) { tab.liveState.mediaSession?.isPlaying == true || wall() != nil }) {
          _ = try? await ctx.js(b, "(() => { const v = document.querySelector('video'); if (v && v.paused) v.play(); return true })()", userGesture: true)
        }
        if let host = wall() { try ctx.skip("YouTube shows a consent or sign-in wall here (\(host))") }
        // The player's own state: whether YouTube lets it play (`playabilityStatus`), the error it shows in the player,
        // and the video element's error and readiness.
        @MainActor func player() async -> JSONValue? {
          try? await ctx.js(b, "(() => { const p = (window.ytInitialPlayerResponse || {}).playabilityStatus || {}; const e = document.querySelector('.ytp-error'); "
                            + "const v = document.querySelector('video'); return { status: String(p.status || ''), reason: String(p.reason || ''), "
                            + "error: e && e.getClientRects().length ? e.innerText.trim().replace(/\\s+/g, ' ').slice(0, 160) : '', "
                            + "mediaError: v && v.error ? v.error.code : 0, readyState: v ? v.readyState : -1 } })()", timeout: 5)
        }
        // YouTube refusing to play to this machine (its bot check says "Sign in to confirm you're not a bot"): not the card's.
        func refusal(_ q: JSONValue?) -> String? {
          let status = q?["status"].string ?? "", said = "\(q?["reason"].string ?? "") \(q?["error"].string ?? "")".trimmingCharacters(in: .whitespaces)
          let lower = said.lowercased()
          if lower.contains("not a bot") || lower.contains("unusual traffic") || (!status.isEmpty && status != "OK") {
            return "\(status.isEmpty ? "its player" : status): \(said.isEmpty ? "no reason given" : said)"
          }
          return nil
        }
        if tab.liveState.mediaSession?.isPlaying != true {
          let state = await player()
          if let refused = refusal(state) { try ctx.skip("YouTube refuses to play the video here (\(refused))") }
          // What the page is doing, for the report (a page that never loaded is the network's or YouTube's, not the card's).
          let page = (try? await ctx.js(b, "document.readyState + ' ' + location.host + ' videos:' + document.querySelectorAll('video').length", timeout: 5))?.description ?? "no answer in 5 s"
          ctx.log("not playing yet: loading \(b.state.isLoading) progress \(b.state.progress) error \(String(describing: b.state.lastError?.code)) crashed \(b.state.isCrashed) discarded \(b.state.isDiscarded) title \"\(b.state.title)\" page: \(page) player: \(state?.brief() ?? "no answer in 5 s")")
        }
        try await ctx.waitUntil("the video plays, with a media session", timeout: 60) { tab.liveState.mediaSession?.isPlaying == true }
        ctx.expect(tab.liveState.isMuted, "muted on this Mac")

        await d.e2eSelectTab(id: other)
        try await ctx.waitUntil("the player card shows for it", timeout: 8) {
          E2EViewFrames.frame("sidebar.nowPlaying", in: w) != nil && app.nowPlaying.card?.id == tab.id
        }
        try await UISuites().sidebarAtRest(ctx, "YouTube player card settled", in: w)
        let session = try ctx.unwrap(app.nowPlaying.card?.session, "the card's session")
        ctx.log("YouTube's session: title \"\(session.title)\" artist \"\(session.artist)\" next \(session.canGoNext) previous \(session.canGoPrevious)")
        ctx.expect(!session.title.isEmpty, "YouTube told the media session a title", "\"\(session.title)\"")
        _ = ctx.capture(w, "now-playing-youtube-rest")
        // The pointer on it: it grows, and a video's card offers Picture in Picture where the icon was.
        let card = try ctx.unwrap(E2EViewFrames.frame("sidebar.nowPlaying", in: w), "the card")
        await E2EInput.hover(to: NSPoint(x: card.midX, y: card.midY), in: w)
        try await ctx.waitUntil("the card grows with the pointer on it", timeout: 3) { E2EViewFrames.frame("sidebar.nowPlaying.open", in: w) != nil }
        try await UISuites().sidebarAtRest(ctx, "YouTube grown card settled", in: w)
        ctx.expect(session.hasVideo && E2EViewFrames.frame("sidebar.nowPlaying.pip", in: w) != nil, "YouTube's video is offered Picture in Picture",
                   "hasVideo \(session.hasVideo)")
        _ = ctx.capture(w, "now-playing-youtube")

        @MainActor func click(_ part: String) async throws {
          let frame = try ctx.unwrap(E2EViewFrames.frame("sidebar.nowPlaying.\(part)", in: w), "the card's \(part)")
          await E2EInput.hover(to: NSPoint(x: frame.midX, y: frame.midY), in: w)
          await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.midY), in: w)
        }
        @MainActor func videoPaused() async -> JSONValue {
          (try? await ctx.js(b, "(() => { const v = document.querySelector('video'); return v ? v.paused : null })()")) ?? .null
        }
        try await click("play")
        try await ctx.waitUntil("pause reaches the video", timeout: 8) { await videoPaused() == .bool(true) }
        try await ctx.waitUntil("the card says paused, and stays", timeout: 5) { app.nowPlaying.card?.session.isPlaying == false }
        _ = ctx.capture(w, "now-playing-youtube-paused")
        try await click("play")
        try await ctx.waitUntil("play reaches the video", timeout: 8) { await videoPaused() == .bool(false) }
        try await ctx.waitUntil("the card says playing", timeout: 5) { app.nowPlaying.card?.session.isPlaying == true }
      }

      // A YouTube ad, then the video: switched away from either, the page still gets its player card. Both ways of
      // switching: during the ad, and once the video plays after it. Every
      // change of what YouTube's player and the page's session say goes to the log, so a failure shows where it stops.
      // Skipped when YouTube shows no ad that day.
      for (index, switchDuringAd) in [false, true].enumerated() {
        let when = switchDuringAd ? "during the ad" : "once the video plays after the ad"
        s.test("YouTube ad then video: switched away \(when) the page gets the player card", timeout: 330,
               requires: [.shellDriver, .realEngine]) { ctx in
          let (d, w) = try await ctx.shell()
          let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
          let wsID = await d.e2eCreateWorkspace(title: "E2E Now playing ad \(Int.random(in: 100...999))")
          await d.e2eSelectWorkspace(id: wsID)
          let other = await d.e2eCreateTab(url: URL(string: "https://example.com/")!, workspaceID: wsID, parentID: nil, select: false)
          // Music videos, which nearly always open with an ad for a signed-out viewer.
          let video = ["kJQP7kiw5Fk", "JGwWNGJdvx8"][index]
          let id = await d.e2eCreateTab(url: URL(string: "https://www.youtube.com/watch?v=\(video)")!, workspaceID: wsID, parentID: nil, select: true)
          ctx.onCleanup { await d.e2eCloseTabs(ids: [id, other]) }
          _ = await ctx.poll(timeout: 10, interval: 0.005) { d.e2eBrowser(tabID: id) != nil }
          let b = try ctx.unwrap(d.e2eBrowser(tabID: id), "the video page's browser")
          b.setAudioMuted(true)
          let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "the video page")
          let start = Date()
          var lastLine = ""
          // What the player and the session say now; logged when it changes. Returns whether an ad shows.
          @MainActor func look() async -> (ad: Bool, playing: Bool) {
            let probe = """
              (() => { const p = document.getElementById('movie_player'); const vs = [...document.querySelectorAll('video')];
                const v = vs.map(v => [v.className.split(' ')[0] || '-', v.paused ? 'paused' : 'plays', v.muted ? 'muted' : '',
                  'rs' + v.readyState, 'ns' + v.networkState, v.ended ? 'ended' : '', 'd' + (isFinite(v.duration) ? v.duration.toFixed(1) : v.duration), 't' + v.currentTime.toFixed(1),
                  v.isConnected ? '' : 'detached', (v.currentSrc || '').slice(0, 12)].filter(Boolean).join(' ')).join(' | ');
                return { ad: !!(p && p.classList.contains('ad-showing')), v, hidden: document.hidden }; })()
              """
            let page = (try? await ctx.js(b, probe, timeout: 5)) ?? .null
            let ad = page["ad"].bool ?? false
            let s = tab.liveState.mediaSession
            let session = s.map { "\($0.isPlaying ? "playing" : "paused") \"\($0.title.prefix(30))\" video \($0.hasVideo)" } ?? "none"
            let line = "ad \(ad) hidden \(page["hidden"].bool ?? false) audible \(tab.liveState.isAudible) session \(session) "
              + "card \(app.nowPlaying.card?.id == tab.id) videos [\(page["v"].string ?? "?")]"
            if line != lastLine {
              lastLine = line
              ctx.log(String(format: "%6.1fs ", Date().timeIntervalSince(start)) + line)
            }
            return (ad, s?.isPlaying == true)
          }
          @MainActor func host() -> String { b.state.url?.host() ?? "" }
          // The ad starts (or the video, when there's none).
          var sawAd = false
          var kicked = false
          let began = await ctx.poll(timeout: 40, interval: 0.25) {
            if host().hasPrefix("consent.") || host().hasPrefix("accounts.") { return true }
            let now = await look()
            sawAd = sawAd || now.ad
            // Waiting for a click: asked to play, once.
            if !kicked, !now.playing, Date().timeIntervalSince(start) > 8 {
              kicked = true
              _ = try? await ctx.js(b, "(() => { const v = document.querySelector('video'); if (v && v.paused) v.play(); return true })()", userGesture: true)
            }
            return now.ad || (now.playing && Date().timeIntervalSince(start) > 15)
          }
          if host().hasPrefix("consent.") || host().hasPrefix("accounts.") { try ctx.skip("YouTube shows a consent or sign-in wall here (\(host()))") }
          let wall = (try? await ctx.js(b, "(document.body && document.body.innerText.match(/confirm you.re not a bot|unusual traffic|Video unavailable/i) || [''])[0]", timeout: 5))?.string ?? ""
          if !wall.isEmpty { try ctx.skip("YouTube refuses this Mac: \"\(wall)\"") }
          if !began || !sawAd { try ctx.skip("YouTube showed no ad for this video today") }
          if switchDuringAd {
            // playback dwell on the YouTube ad before switching away.
            await ctx.sleep(1)
            await d.e2eSelectTab(id: other)
            ctx.log("switched away during the ad")
          }
          // Through the ad: skipped when YouTube offers it, else waited out (they run to 3 min and more). Switched away
          // during it, the card must stay from its first showing on, through the gap to what follows (another ad, or
          // the video), whatever comes next.
          var cardShown = false, cardLost = 0, gapSeen = false, resumed = false
          let after = await ctx.poll(timeout: 240, interval: 0.25) {
            let now = await look()
            if switchDuringAd {
              let card = app.nowPlaying.card?.id == tab.id
              if card { cardShown = true } else if cardShown { cardLost += 1 }
              // The gap: nothing plays (the session paused while the player loads what's next, or gone).
              if cardShown, tab.liveState.mediaSession?.isPlaying != true { gapSeen = true }
              if gapSeen, now.playing { resumed = true }
              if resumed, card, !now.ad { return true }
            }
            if now.ad {
              _ = try? await ctx.js(b, "(() => { const s = [...document.querySelectorAll('#movie_player button, #movie_player [role=button]')].find(e => /skip/i.test(e.className + ' ' + (e.id || '') + ' ' + (e.getAttribute('aria-label') || '') + ' ' + e.textContent)); if (s) s.click(); return !!s })()",
                                    userGesture: true, timeout: 3)
            }
            return !now.ad && now.playing
          }
          if switchDuringAd {
            if !gapSeen { try ctx.skip("YouTube's ad ran past the test's 4 minutes with nothing after it") }
            ctx.expect(cardLost == 0, "the card stayed from the ad through the gap to what followed", "missing in \(cardLost) looks; \(lastLine)")
            ctx.expect(resumed && app.nowPlaying.card?.id == tab.id, "what followed the ad plays, with the card", lastLine)
            if !after { ctx.log("ads ran on past the test's wait: checked through an ad-to-ad gap only") }
          } else {
            ctx.expect(after, "the video plays after the ad, with a media session", lastLine)
          }
          if !switchDuringAd {
            // playback dwell on the YouTube video after the ad before switching away.
            await ctx.sleep(1)
            await d.e2eSelectTab(id: other)
            ctx.log("switched away once the video played")
          }
          let shown = await ctx.poll(timeout: 10, interval: 0.25) {
            _ = await look()
            return E2EViewFrames.frame("sidebar.nowPlaying", in: w) != nil && app.nowPlaying.card?.id == tab.id
          }
          _ = await look()
          _ = ctx.capture(w, "now-playing-youtube-ad-\(switchDuringAd ? "during" : "after")")
          ctx.expect(shown, "the player card shows for the video", lastLine)
        }
      }
    }]
  }
}

#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// UINowPlayingTests' opening check: the card's moves run in Core Animation (`LayerMotion`), so a view stands at its end
// frame from the motion's first turn and what's on screen is its layers' presentation.
extension UISuites {
  /// This app reads the title's lines as shown (`nowPlayingTitleShown`).
  static let nowPlayingTitleSampled = true

  /// The player card's title lines as shown now: how far they are from where they'd sit under the card's top edge as
  /// shown (window points: 0 while they ride the top edge), their opacity, and how far what shows of them reaches past
  /// the row's top edge (0 or less: never over the row), and how many points of them show (0 closed). Nil with no card.
  @MainActor
  static func nowPlayingTitleShown(in window: NSWindow) -> (offFromTop: CGFloat, opacity: CGFloat, overRow: CGFloat, showing: CGFloat)? {
    func find(_ view: NSView) -> NowPlayingCard.TitleButton? {
      if let title = view as? NowPlayingCard.TitleButton { return title }
      for sub in view.subviews { if let title = find(sub) { return title } }
      return nil
    }
    guard let content = window.contentView, let title = find(content), let root = content.layer, let shownRoot = root.presentation()
    else { return nil }
    var cardView: NSView? = title.superview
    while let v = cardView, !(v is NowPlayingCard) { cardView = v.superview }
    guard let card = cardView?.layer, let titleLayer = title.layer, let shownCard = card.presentation(),
          let shownTitle = titleLayer.presentation() else { return nil }
    // The gap between the card's top edge and the title's, as laid out and as shown.
    let topDown = root.contentsAreFlipped()
    func gap(_ c: CALayer, _ t: CALayer, _ r: CALayer) -> CGFloat {
      let cardRect = c.convert(c.bounds, to: r), titleRect = t.convert(t.bounds, to: r)
      return topDown ? titleRect.minY - cardRect.minY : cardRect.maxY - titleRect.maxY
    }
    // Opacity as seen: the title's and every layer's above it, to the card.
    var opacity = CGFloat(shownTitle.opacity)
    var holder = titleLayer.superlayer
    while let l = holder, l !== card { opacity *= CGFloat((l.presentation() ?? l).opacity); holder = l.superlayer }
    // What shows of the lines: the top `mask height` points of their holder, against the row's top (the card's bottom
    // less its 6 pt margin and the 26 pt row).
    guard let lines = title.superview?.layer, let shownLines = lines.presentation(), let mask = lines.mask else { return nil }
    let linesRect = shownLines.convert(shownLines.bounds, to: shownRoot), cardRect = shownCard.convert(shownCard.bounds, to: shownRoot)
    let showing = (mask.presentation() ?? mask).frame.height
    let rowSpan = 6 + NowPlayingCard.controlsRowHeight
    let overRow = topDown ? (linesRect.minY + showing) - (cardRect.maxY - rowSpan) : (cardRect.minY + rowSpan) - (linesRect.maxY - showing)
    return (gap(shownCard, shownTitle, shownRoot) - gap(card, titleLayer, root), opacity, overRow,
            showing - NowPlayingCard.TitleLines.ringRoom)
  }
}

/// The real mouse on a floating video window (HID events, as a person's: a posted event skips what the window server
/// does with a click, activating the app among it).
@MainActor
private enum FloatMouse {
  static let source = CGEventSource(stateID: .hidSystemState)

  static func post(_ type: CGEventType, _ p: NSPoint) {
    let point = CGPoint(x: p.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - p.y)
    let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
    event?.flags = []  // a plain click, whatever modifier the window server thinks is down
    E2ERealInput.post(event)
  }

  /// In small steps from where the pointer is, then a moment for the float's controls to show.
  static func move(to target: NSPoint) async {
    let start = NSEvent.mouseLocation
    let n = max(1, Int((hypot(target.x - start.x, target.y - start.y) / 6).rounded(.up)))
    for i in 1...n {
      let t = CGFloat(i) / CGFloat(n)
      post(.mouseMoved, NSPoint(x: start.x + (target.x - start.x) * t, y: start.y + (target.y - start.y) * t))
      // 120 Hz real HID pointer motion cadence.
      try? await Task.sleep(nanoseconds: 8_000_000)
    }
    try? await Task.sleep(nanoseconds: 400_000_000)
  }

  static func click(at p: NSPoint) async {
    await move(to: p)
    post(.leftMouseDown, p)
    try? await Task.sleep(nanoseconds: 80_000_000)
    post(.leftMouseUp, p)
  }

  /// An app's item in the Dock (Dew's unless named), its middle (global, top-left), by the Dock's accessibility.
  static func dockItem(named name: String = NSRunningApplication.current.localizedName ?? "Dew") -> CGPoint? {
    guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return nil }
    func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
      var value: CFTypeRef?
      AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
      return value
    }
    for list in value(AXUIElementCreateApplication(dock.processIdentifier), kAXChildrenAttribute) as? [AXUIElement] ?? [] {
      for item in value(list, kAXChildrenAttribute) as? [AXUIElement] ?? [] where value(item, kAXTitleAttribute) as? String == name {
        guard let position = value(item, kAXPositionAttribute), let size = value(item, kAXSizeAttribute),
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, extent = CGSize.zero
        AXValueGetValue(position as! AXValue, .cgPoint, &origin)
        AXValueGetValue(size as! AXValue, .cgSize, &extent)
        return CGPoint(x: origin.x + extent.width / 2, y: origin.y + extent.height / 2)
      }
    }
    return nil
  }

  /// A key pressed (and released), with ⌘ held around it when asked: to whatever has the keyboard.
  static func key(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
    if flags.contains(.maskCommand) { let d = CGEvent(keyboardEventSource: source, virtualKey: 55, keyDown: true); d?.flags = .maskCommand; E2ERealInput.post(d) }
    for down in [true, false] {
      let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
      e?.flags = flags
      E2ERealInput.post(e)
      usleep(40_000)
    }
    if flags.contains(.maskCommand) { let u = CGEvent(keyboardEventSource: source, virtualKey: 55, keyDown: false); u?.flags = []; E2ERealInput.post(u) }
  }

  static func drag(from p: NSPoint, by d: CGVector) async {
    await move(to: p)
    post(.leftMouseDown, p)
    // 100 ms press-before-drag hold + 60 Hz real drag cadence.
    try? await Task.sleep(nanoseconds: 100_000_000)
    for i in 1...20 {
      let t = CGFloat(i) / 20
      post(.leftMouseDragged, NSPoint(x: p.x + d.dx * t, y: p.y + d.dy * t))
      try? await Task.sleep(nanoseconds: 16_000_000)
    }
    post(.leftMouseUp, NSPoint(x: p.x + d.dx, y: p.y + d.dy))
  }
}
