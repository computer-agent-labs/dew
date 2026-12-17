#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

@MainActor private final class Transitions { var inFlight = 0 }

@MainActor private final class EnterTransitions { var inFlight = 0; var willEnter = 0; var didEnter = 0 }

/// Walkthroughs (explicit only): a hand check of a change in the real app on a real profile
/// (`scripts/run-e2e.sh walkthrough --profile <snapshot>`), driven as a person would, with real clicks and keys. A real
/// profile's run is private: the only shots kept are of public content the walkthrough opened itself (a public YouTube
/// video or a fixture page, the page's pane cropped out of the browser window), never the sidebar or the profile's own
/// pages.
final class WalkthroughSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("walkthrough", explicitOnly: true) { s in
      s.test("fullscreen video: two videos in windows of their own (YouTube on a real profile), the browser usable, every way out",
             timeout: 900, requires: [.shellDriver, .foreground, .realEngine, .fixtures]) { ctx in
        // Bringing the browser window forward from a video's full-screen Space needs macOS to go to its Space.
        try ctx.requireSpaceSwitching()
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let windows = try ctx.unwrap(app.services.windows, "windows")
        try await ctx.env.ensureForeground(w)
        // A local video player by default: YouTube's player often never gets ready on a machine it doesn't know (its bot
        // check). A real profile's run (`--profile`, a private run) or `--walkthrough-youtube` plays a public YouTube video.
        let youTube = E2EPrivacy.enabled || ctx.runner.options.passthroughSwitches["walkthrough-youtube"] != nil
        let videoURL = try youTube ? URL(string: "https://www.youtube.com/watch?v=aqz-KE-bpKQ")! : ctx.fixture("/media/fullscreen.html", ["player": "1"])
        // The player's own full-screen button, whether an ad is showing, and whether the page finished its setup.
        let fullScreenButton = youTube ? ".ytp-fullscreen-button" : "#fs"
        let adShowing = youTube ? "!!document.querySelector('.ad-showing')" : "false"
        let pageReady = youTube ? "true" : "window.__ready === true"
        ctx.log("video: \(youTube ? "YouTube" : "the fixture player")")

        @MainActor func shot(_ window: NSWindow, _ name: String, crop: NSRect? = nil) {
          guard let image = E2ECapture.windowImage(window) else { ctx.log("shot \(name): no image"); return }
          var out = image
          if let crop, let content = window.contentView {
            let scale = CGFloat(image.width) / content.bounds.width
            let r = CGRect(x: crop.minX * scale, y: (content.bounds.height - crop.maxY) * scale,
                           width: crop.width * scale, height: crop.height * scale)
            if let cropped = image.cropping(to: r.integral) { out = cropped }
          }
          if let png = E2ECapture.pngData(out) { _ = ctx.attach(png, name: "walkthrough-\(name).png", allowedWhenPrivate: true) }
        }
        @MainActor func videoWindow(_ tab: BrowserTab) -> NSWindow? {
          windows.open.flatMap(\.htmlFullscreenWindows).first { $0.tab === tab }?.window.flatMap { $0.isVisible ? $0 : nil }
        }
        @MainActor func allVideoWindows() -> Int { windows.open.reduce(0) { $0 + $1.htmlFullscreenWindows.count } }

        /// The video in `owner`'s workspace, shown, its player ready (muted, no ad).
        @MainActor func openVideo(in owner: AppState) async throws -> (BrowserTab, any BrowserHandle) {
          let ws = try ctx.unwrap(owner.currentWorkspace, "workspace")
          let tab = try ctx.unwrap(app.actions.createTab(in: ws, url: videoURL, switchToTab: true), "video page")
          ctx.onCleanup {
            app.runtime.browser(for: tab).map { if $0.state.isFullscreen { $0.exitFullscreen() } }
            app.actions.removeTab(tab, canUndo: false)
          }
          try await ctx.waitUntil("video page shown in its window", timeout: 20) {
            app.runtime.browser(for: tab)?.view.window === owner.window
          }
          let b = try ctx.unwrap(app.runtime.browser(for: tab), "video page browser")
          var ready = 0
          try await ctx.waitUntil(youTube ? "YouTube player ready" : "the video player ready", timeout: 120, poll: 0.3) {
            let q = try? await ctx.js(b, "(()=>{let v=document.querySelector('video');if(!v)return {ready:0};v.muted=true;v.play().catch(()=>{});return {ready:v.readyState,width:v.videoWidth,button:!!document.querySelector('\(fullScreenButton)'),ad:\(adShowing),page:\(pageReady)}})()", userGesture: true)
            if (q?["ready"].double ?? 0) >= 2, (q?["width"].double ?? 0) > 0, q?["button"].bool == true, q?["ad"].bool == false, q?["page"].bool == true { ready += 1 } else { ready = 0 }
            return ready >= 3
          }
          return (tab, b)
        }

        /// The player's own full-screen button, clicked for real (the video double-clicked when the button doesn't fit).
        @MainActor func goFullScreen(_ tab: BrowserTab, _ b: any BrowserHandle, in window: NSWindow) async throws -> NSWindow {
          var entered = false
          let token = NotificationCenter.default.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: nil, queue: .main) { n in
            let isVideoWindow = n.object is HTMLFullscreenWindow
            MainActor.assumeIsolated { if isVideoWindow { entered = true } }
          }
          defer { NotificationCenter.default.removeObserver(token) }
          let video = try await ctx.windowPoint(for: "video", handle: b)
          await E2EInput.hover(to: video, in: window)
          await ctx.sleep(0.4)
          let button = try? await ctx.windowPoint(for: fullScreenButton, handle: b)
          let page = b.view.convert(b.view.bounds, to: nil)
          if let button, page.insetBy(dx: 2, dy: 2).contains(button) {
            await E2EInput.hover(to: button, in: window)
            await ctx.sleep(0.25)
            await E2EInput.click(at: button, in: window)
          } else {
            await E2EInput.click(at: video, in: window, clickCount: 2)
          }
          if !(await ctx.poll(timeout: 15) { entered && tab.liveState.inFullscreenWindow && videoWindow(tab) != nil }) {
            // Where it stopped: the page's full-screen state, Dew's video windows, and which Space each window is on.
            let raw = windows.open.flatMap(\.htmlFullscreenWindows).first { $0.tab === tab }?.window
            ctx.log("not full screen in its window: page fullscreen \(b.state.isFullscreen), in its window \(tab.liveState.inFullscreenWindow), "
                    + "entered \(entered), video windows \(allVideoWindows()), browser window on the active Space \(window.isOnActiveSpace), "
                    + "video window \(raw.map { "visible \($0.isVisible), on the active Space \($0.isOnActiveSpace)" } ?? "none")")
            ctx.log("desktop follow: \(DesktopFollow.traceForTests.suffix(8).joined(separator: " | "))")
          }
          try await ctx.waitUntil("the video goes full screen in a window of its own", timeout: 1) {
            entered && tab.liveState.inFullscreenWindow && videoWindow(tab) != nil
          }
          await ctx.sleep(0.6)
          let fw = try ctx.unwrap(videoWindow(tab), "video window")
          ctx.expect(fw !== window && b.view.window === fw, "the page plays in its own window, not the browser window")
          ctx.expect(fw.title == tab.titleForWindow && fw.title != window.title && !fw.title.isEmpty,
                     "the video window is named after the video, not the app or workspace")
          ctx.expect(window.isVisible && !window.styleMask.contains(.fullScreen), "the browser window stays, not full screen")
          return fw
        }
        @MainActor func closed(_ fw: NSWindow, _ what: String, within: TimeInterval = 5) async throws {
          try await ctx.waitUntil(what, timeout: within) { !fw.isVisible }
        }
        @MainActor func backTo(_ owner: AppState) async throws {
          windows.bringForward(owner)
          let win = try ctx.unwrap(owner.window, "browser window")
          try await ctx.waitUntil("the browser window in front again", timeout: 8) { win.isKeyWindow && win.isOnActiveSpace }
          await ctx.sleep(0.8)
        }

        // 1. A video in the first window, full screen in a window of its own.
        let (v1, b1) = try await openVideo(in: app)
        let pane1 = b1.view.convert(b1.view.bounds, to: nil)
        shot(w, "01-video-page-in-browser", crop: pane1)
        var fw1 = try await goFullScreen(v1, b1, in: w)
        shot(fw1, "02-video-1-full-screen")

        // 2. The browser stays usable: back to it, another of the profile's pages opened from the sidebar, then the video's.
        try await backTo(app)
        shot(w, "03-browser-shows-playing-in-full-screen", crop: pane1)
        if let other = app.currentWorkspace?.tabs.first(where: { $0 !== v1 && !$0.isNewPage && !$0.liveState.pendingDeletion }) {
          try await ctx.clickRow(d, w, other.id.uuidString)
          try await ctx.waitUntil("another page opens in the browser window while the video plays", timeout: 8) {
            d.e2eActiveTabID() == other.id.uuidString
          }
          ctx.expect(v1.liveState.inFullscreenWindow && fw1.isVisible, "the video keeps playing in its window meanwhile")
          try await ctx.clickRow(d, w, v1.id.uuidString)
          try await ctx.waitUntil("back on the video's page: its placeholder", timeout: 8) { d.e2eActiveTabID() == v1.id.uuidString }
          await ctx.sleep(0.6)
        } else {
          ctx.log("no other page in this workspace to open")
        }

        // 3. A second browser window (⌘N, as a person opens one) with its own video full screen: two video windows.
        let before = Set(windows.open.map(ObjectIdentifier.init))
        await E2EInput.press("n", modifiers: .command, in: w)
        var second: AppState?
        try await ctx.waitUntil("⌘N opens a second window", timeout: 8) {
          second = windows.open.first { !before.contains(ObjectIdentifier($0)) && !$0.isClosed }
          return second?.window?.isKeyWindow == true
        }
        let win2 = try ctx.unwrap(second, "second window")
        let w2 = try ctx.unwrap(win2.window, "second browser window")
        ctx.onCleanup { if !win2.isClosed { w2.close() } }
        let (v2, b2) = try await openVideo(in: win2)
        let pane2 = b2.view.convert(b2.view.bounds, to: nil)
        var fw2 = try await goFullScreen(v2, b2, in: w2)
        shot(fw2, "04-video-2-full-screen")
        ctx.expectEqual(allVideoWindows(), 2, "two videos, each in its own window, at once")
        ctx.expect(fw1.isVisible, "the first video's window stays")

        // 4. Out of video 2 with Esc in its window.
        fw2.makeKeyAndOrderFront(nil)
        try await ctx.waitUntil("video 2's window in front", timeout: 8) { fw2.isKeyWindow && fw2.isOnActiveSpace }
        await ctx.sleep(0.6)
        await E2EInput.press(.escape, in: fw2)
        try await closed(fw2, "Esc: video 2's window closes")
        try await ctx.waitUntil("video 2 back in its browser window", timeout: 6) { b2.view.window === w2 && !b2.state.isFullscreen }
        await ctx.sleep(0.8)
        shot(w2, "05-video-2-back-after-esc", crop: pane2)

        // 5. Out of video 1 from its browser window's "Exit full screen", with no trip to the video's Space.
        try await backTo(app)
        var spaceChanges = 0
        let spaces = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { _ in
          MainActor.assumeIsolated { spaceChanges += 1 }
        }
        defer { NSWorkspace.shared.notificationCenter.removeObserver(spaces) }
        await E2EInput.hover(to: NSPoint(x: pane1.midX, y: pane1.midY), in: w)
        await ctx.sleep(0.4)
        shot(w, "06-placeholder-hovered-exit-full-screen", crop: pane1)
        await E2EInput.click(at: NSPoint(x: pane1.midX, y: pane1.midY), in: w)
        try await closed(fw1, "Exit full screen: video 1's window closes at once", within: 2)
        await ctx.sleep(1.5)
        ctx.expectEqual(spaceChanges, 0, "no Space change: you stay in the browser window")
        try await ctx.waitUntil("video 1 back in its pane", timeout: 6) { b1.view.window === w && !b1.state.isFullscreen }
        shot(w, "07-video-1-back-after-placeholder", crop: pane1)

        // 6. Again, out with ⌘W in the video window: no second video window.
        fw1 = try await goFullScreen(v1, b1, in: w)
        await E2EInput.press("w", modifiers: .command, in: fw1)
        try await closed(fw1, "⌘W: video 1's window closes")
        let reopened = await ctx.poll(timeout: 2, interval: 0.02) { videoWindow(v1) != nil }
        ctx.expect(!reopened, "no second video window after ⌘W")
        try await ctx.waitUntil("video 1 back after ⌘W", timeout: 6) { b1.view.window === w }

        // 7. Again, out with the player's own button inside the video window.
        try await backTo(app)
        fw1 = try await goFullScreen(v1, b1, in: w)
        let exitButton = try await ctx.windowPoint(for: fullScreenButton, handle: b1)
        await E2EInput.hover(to: exitButton, in: fw1)
        await ctx.sleep(0.4)
        await E2EInput.click(at: try await ctx.windowPoint(for: fullScreenButton, handle: b1), in: fw1)
        try await closed(fw1, "the player's button: video 1's window closes", within: 8)
        try await ctx.waitUntil("video 1 back after its button", timeout: 6) { b1.view.window === w }

        // 8. Video 2 full screen again, then its browser window closed (⇧⌘W): the video window goes with it.
        try await backTo(win2)
        fw2 = try await goFullScreen(v2, b2, in: w2)
        try await backTo(win2)
        await E2EInput.press("w", modifiers: [.command, .shift], in: w2)
        if !(await ctx.poll(timeout: 4) { win2.isClosed }) {
          ctx.log("⇧⌘W didn't close the window: closing it from the Window menu's action")
          w2.performClose(nil)
        }
        try await ctx.waitUntil("the second browser window closes", timeout: 6) { win2.isClosed }
        try await closed(fw2, "its video window closes with it")

        try await backTo(app)
        shot(w, "08-end-first-window", crop: pane1)
        ctx.expectEqual(allVideoWindows(), 0, "no video window left")
      }

      // Bug fixes, each done by hand: ⌃⌘F pressed again while leaving full screen, split screen
      // toggles while it's opening, the floating sidebar brushed at its edge, the toast's Undo clicked in its middle.
      // Public pages in a workspace of the walkthrough's own; shots keep only its pages' pane and the toast.
      s.test("bug fixes: ⌃⌘F again mid-exit, split toggles while opening, a brushed sidebar edge, the toast's Undo",
             timeout: 600, requires: [.shellDriver, .foreground, .realEngine]) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        try await ctx.env.ensureForeground(w)
        let urls = ["https://example.com/", "https://en.wikipedia.org/wiki/Big_Buck_Bunny", "https://www.blender.org/"].compactMap(URL.init(string:))
        let t = try await ctx.workspace(d, "Walkthrough", tree: [("a", []), ("b", []), ("c", [])], urls: urls)
        @MainActor func page(_ name: String) throws -> BrowserTab { try ctx.unwrap(UUID(uuidString: t[name]).flatMap(app.findTab), "page \(name)") }
        let ws = try ctx.unwrap(app.currentWorkspace, "walkthrough workspace")
        let (a, b, c) = (try page("a"), try page("b"), try page("c"))
        try await ctx.clickRow(d, w, t["a"])
        _ = try await ctx.readyBrowser(d, w, t["a"], fixtureReady: false, timeout: 30)
        @MainActor func shot(_ name: String, _ rect: NSRect?) {
          guard let rect, let image = E2ECapture.windowImage(w), let content = w.contentView else { return }
          let scale = CGFloat(image.width) / content.bounds.width
          let r = CGRect(x: rect.minX * scale, y: (content.bounds.height - rect.maxY) * scale, width: rect.width * scale, height: rect.height * scale)
          if let cropped = image.cropping(to: r.integral), let png = E2ECapture.pngData(cropped) {
            _ = ctx.attach(png, name: "walkthrough-bugs-\(name).png", allowedWhenPrivate: true)
          }
        }
        @MainActor func pane(_ tab: BrowserTab) -> NSRect? {
          app.runtime.browser(for: tab).flatMap { $0.view.window === w ? $0.view.convert($0.view.bounds, to: nil) : nil }
        }

        // 1. ⌃⌘F, then ⌃⌘F twice, the second 250 ms into the exit animation: the app's state follows the window.
        let transitions = Transitions()
        var tokens: [NSObjectProtocol] = []
        for (name, delta) in [(NSWindow.willEnterFullScreenNotification, 1), (NSWindow.didEnterFullScreenNotification, -1),
                              (NSWindow.willExitFullScreenNotification, 1), (NSWindow.didExitFullScreenNotification, -1)] {
          tokens.append(NotificationCenter.default.addObserver(forName: name, object: w, queue: .main) { _ in
            MainActor.assumeIsolated { transitions.inFlight = max(0, transitions.inFlight + delta) }
          })
        }
        ctx.onCleanup {
          tokens.forEach(NotificationCenter.default.removeObserver)
          if w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil) }
        }
        for round in 1...3 {
          await E2EInput.press("f", modifiers: [.control, .command], in: w)
          try await ctx.waitUntil("round \(round): full screen", timeout: 8) { w.styleMask.contains(.fullScreen) && transitions.inFlight == 0 }
          await ctx.sleep(0.6)
          await E2EInput.press("f", modifiers: [.control, .command], in: w)
          await ctx.sleep(0.25)
          await E2EInput.press("f", modifiers: [.control, .command], in: w)
          _ = await ctx.poll(timeout: 6) { transitions.inFlight == 0 }
          transitions.inFlight = 0
          await ctx.sleep(1.5)
          let fs = w.styleMask.contains(.fullScreen)
          ctx.expect(app.isFullScreen == fs, "round \(round): the app's full screen follows the window (window \(fs), app \(app.isFullScreen))")
          if fs {
            await E2EInput.press("f", modifiers: [.control, .command], in: w)
            _ = await ctx.poll(timeout: 8) { !w.styleMask.contains(.fullScreen) && transitions.inFlight == 0 }
            await ctx.sleep(1)
          }
        }

        // 2. Split screen: b as the side page, then ⌘→ pressed six times in a row (an even count: closed), then once.
        app.actions.toggleTabInSideView(b)
        app.actions.setPrimary(a, in: ws)
        await ctx.sleep(1)
        if app.rightPanel.showing { await E2EInput.press(.rightArrow, modifiers: .command, in: w); await ctx.sleep(1) }
        for _ in 1...6 { await E2EInput.press(.rightArrow, modifiers: .command, in: w) }
        await ctx.sleep(1.2)
        ctx.expect(!app.rightPanel.showing, "six ⌘→ in a row leave the split screen closed")
        await E2EInput.press(.rightArrow, modifiers: .command, in: w)
        try await ctx.waitUntil("one more ⌘→ opens it", timeout: 4) { app.rightPanel.showing }
        await ctx.sleep(1)
        if let main = pane(a), let side = pane(b) { shot("01-split-open", main.union(side)) }
        await E2EInput.press(.rightArrow, modifiers: .command, in: w)
        try await ctx.waitUntil("and one more closes it", timeout: 4) { !app.rightPanel.showing }
        await ctx.sleep(0.8)

        // 3. The floating sidebar: a pointer that rests on the left edge brings it out; brushing the edge and leaving
        // (ten times, as a hand passing by) doesn't keep it out.
        let layout = app.layout
        let wasFloating = layout.leftPanelFloatingEnabled, wasShown = layout.showLeftPanel
        ctx.onCleanup { layout.leftPanelFloatingEnabled = wasFloating; layout.showLeftPanel = wasShown }
        layout.leftPanelFloatingEnabled = true
        layout.showLeftPanel = false
        await ctx.sleep(0.8)
        let y = (w.contentView?.bounds.height ?? 600) / 2
        await E2EInput.hover(to: NSPoint(x: 600, y: y), in: w)
        await E2EInput.hover(to: NSPoint(x: 0, y: y), in: w)
        try await ctx.waitUntil("resting on the edge brings the sidebar out", timeout: 2) { layout.showLeftPanel }
        await E2EInput.hover(to: NSPoint(x: 700, y: y), in: w)
        try await ctx.waitUntil("leaving it hides it again", timeout: 2) { !layout.showLeftPanel }
        var outAfterBrush = 0
        for _ in 1...10 {
          await E2EInput.hover(to: NSPoint(x: 0, y: y), in: w)
          await ctx.sleep(0.03)
          await E2EInput.hover(to: NSPoint(x: 700, y: y), in: w)
          await ctx.sleep(0.03)
        }
        await E2EInput.hover(to: NSPoint(x: 720, y: y), in: w)
        if !(await ctx.poll(timeout: 1.5) { !layout.showLeftPanel }) { outAfterBrush += 1 }
        ctx.log("brushed 10 times: sidebar out afterwards \(outAfterBrush)")
        layout.leftPanelFloatingEnabled = wasFloating
        layout.showLeftPanel = wasShown
        await ctx.sleep(0.8)

        // 4. The toast: c marked done with the keyboard, then Undo clicked in its middle; its key is undo's own.
        try await ctx.clickRow(d, w, t["c"])
        try await ctx.waitUntil("c shown", timeout: 6) { d.e2eActiveTabID() == t["c"] }
        await ctx.sleep(0.6)
        await E2EInput.press("w", modifiers: .command, in: w)   // Done, in every mapping
        try await ctx.waitUntil("c marked done, Undo offered", timeout: 4) {
          c.liveState.pendingDeletion || !(app.currentWorkspace?.tabs.contains(c) ?? true)
        }
        try await ctx.waitUntil("the Undo pill shows", timeout: 3) { E2EViewFrames.frame("toast.action", in: w) != nil }
        let hint = app.toasts.visibleToasts.first { $0.action?.title == "Undo" }?.action?.shortcutHint ?? []
        ctx.expectEqual(hint, app.commandSystem?.env.shortcuts.displayShortcut(for: .undoLastAction)?.strings ?? [], "the toast shows undo's own key")
        var pill = try ctx.unwrap(E2EViewFrames.frame("toast.action", in: w), "Undo pill")
        await E2EInput.hover(to: NSPoint(x: pill.midX, y: pill.midY), in: w)
        await ctx.sleep(0.5)
        pill = E2EViewFrames.frame("toast.action", in: w) ?? pill
        shot("02-toast-undo", pill.insetBy(dx: -60, dy: -50))
        await E2EInput.click(at: NSPoint(x: pill.midX, y: pill.midY), in: w)
        try await ctx.waitUntil("Undo clicked in its middle brings c back", timeout: 3) {
          !c.liveState.pendingDeletion && (app.currentWorkspace?.tabs.contains(c) ?? false)
        }
        await ctx.sleep(0.8)
        shot("03-after-undo", pane(c))
      }

      // Follow-up fixes, each done by hand: a dark page grown (the sidebar hidden, focus mode on) shows its
      // own color where it grows, the side views' toggles pressed again while the panel opens close it, and a
      // mini-window's ⌃⌘F pressed again 250 ms into leaving full screen. Public pages in a workspace of the
      // walkthrough's own; shots keep only its pages (the pane, the mini-window).
      s.test("follow-ups: a dark page grown shows its color, side-view toggles while opening, a mini-window's ⌃⌘F again mid-exit",
             timeout: 600, requires: [.shellDriver, .foreground, .realEngine]) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let commands = try ctx.unwrap(app.commandSystem, "command system")
        try await ctx.env.ensureForeground(w)
        let urls = ["https://example.org/", "https://example.com/"].compactMap(URL.init(string:))
        let t = try await ctx.workspace(d, "Walkthrough", tree: [("dark", []), ("mini", [])], urls: urls)
        @MainActor func page(_ name: String) throws -> BrowserTab { try ctx.unwrap(UUID(uuidString: t[name]).flatMap(app.findTab), "page \(name)") }
        let dark = try page("dark")
        @MainActor func crop(_ window: NSWindow, _ name: String, _ rect: NSRect?) {
          guard let rect, let image = E2ECapture.windowImage(window), let content = window.contentView else { return }
          let scale = CGFloat(image.width) / content.bounds.width
          let r = CGRect(x: rect.minX * scale, y: (content.bounds.height - rect.maxY) * scale, width: rect.width * scale, height: rect.height * scale)
          if let cropped = image.cropping(to: r.integral), let png = E2ECapture.pngData(cropped) {
            _ = ctx.attach(png, name: "walkthrough-followups-\(name).png", allowedWhenPrivate: true)
          }
        }
        @MainActor func pane(_ tab: BrowserTab) -> NSRect? {
          app.runtime.browser(for: tab).flatMap { $0.view.window === w ? $0.view.convert($0.view.bounds, to: nil) : nil }
        }

        // 1. The dark page (example.org painted dark, its text light): ⌘← hides the sidebar and focus mode comes on, 5 times
        // each; the strip by the card's right edge (where it grows) is watched on screen for a white frame.
        let restore = LagLayout.dock(app)
        ctx.onCleanup { restore() }
        try await ctx.clickRow(d, w, t["dark"])
        let darkBrowser = try await ctx.readyBrowser(d, w, t["dark"], fixtureReady: false, timeout: 30)
        _ = try await ctx.waitForJS(darkBrowser, "document.readyState === 'complete' && !!document.body", timeout: 20)
        _ = try await ctx.js(darkBrowser, "(document.documentElement.style.background = document.body.style.background = 'rgb(24, 24, 28)', document.body.style.color = 'rgb(230, 230, 230)', true)")
        try await ctx.waitUntil("the dark page reports its background", timeout: 20) {
          darkBrowser.state.pageBackgroundColor.map { max($0.r, $0.g, $0.b) < 0.2 } ?? false
        }
        await ctx.sleep(1.5)
        let bg = darkBrowser.state.pageBackgroundColor
        ctx.log(String(format: "dark page background rgb(%.0f, %.0f, %.0f)", (bg?.r ?? 0) * 255, (bg?.g ?? 0) * 255, (bg?.b ?? 0) * 255))
        let container = try ctx.unwrap(darkBrowser.view.superview, "page container")
        let focus = try ctx.unwrap(commands.env.shortcuts.shortcuts(for: .focusMode).first, "focus mode's key")
        var whiteFrames = 0, frames = 0
        var unsampled: [String] = [], unsettled: [String] = []
        for round in 1...5 {
          for (label, grow, back) in [("⌘← hides the sidebar", { await E2EInput.press(.leftArrow, modifiers: .command, in: w) },
                                       { await E2EInput.press(.leftArrow, modifiers: .command, in: w) }),
                                      ("focus mode on", { await LagInput.press(focus, in: w) },
                                       { await E2EInput.press(.escape, modifiers: .command, in: w) })] as [(String, () async -> Void, () async -> Void)] {
            let card = container.convert(container.bounds, to: nil)
            let strip = NSRect(x: card.maxX - 48, y: card.midY - 20, width: 8, height: 40)
            let sampler = E2EScreenSampler(window: w, rect: strip)
            await ctx.sleep(0.05)
            await grow()
            await ctx.sleep(0.7)
            let samples = sampler?.stop() ?? []
            frames += samples.count
            // Every growth watched; settled, the strip is the page's own rgb(24, 24, 28); and no frame is lighter than
            // that by much (the lag test's rule: max(r, g, b) > 90 is a white or gray strip).
            if samples.isEmpty { unsampled.append("round \(round) \(label)") }
            if let last = samples.last, max(abs(last.r - 24), abs(last.g - 24), abs(last.b - 28)) > 12 {
              unsettled.append("round \(round) \(label): \(last)")
            }
            let white = samples.filter { max($0.r, $0.g, $0.b) > 90 }.count
            whiteFrames += white
            if white > 0 { ctx.log("round \(round), \(label): \(white) light frames of \(samples.count)") }
            if round == 1, label == "focus mode on" { crop(w, "01-dark-page-focus-mode", pane(dark)) }
            await back()
            await ctx.sleep(0.7)
          }
        }
        ctx.log("dark page grown 10 times: \(frames) frames of its strip on screen, \(whiteFrames) light")
        ctx.expect(unsampled.isEmpty, "every growth's strip was watched on screen", unsampled.joined(separator: ", "))
        ctx.expect(unsettled.isEmpty, "settled, the strip shows the page's own color", unsettled.joined(separator: "; "))
        ctx.expect(whiteFrames == 0, "the dark page shows its own color where it grows, never a white frame", "\(whiteFrames) light frames")
        crop(w, "02-dark-page-sidebar-back", pane(dark))

        // 2. The side views' toggles, each pressed six times in a row (an even count: closed), then once (open), then
        // once more (closed). The window holds the keyboard, as after a click on the sidebar.
        let panel = app.rightPanel
        let (wasType, wasShowing) = (panel.sideViewType, panel.showing)
        ctx.onCleanup {
          panel.showing = false
          panel.sideViewType = wasType
          if wasShowing { panel.showing = true }
        }
        if panel.showing { withAppAnimation(.fastSnap) { panel.showing = false }; await ctx.sleep(0.8) }
        for (name, id, type) in [("cheat sheet", CommandID.toggleCheatSheet, SideViewType.cheatSheet),
                                 ("extensions", .toggleExtensionsManager, .extensions)] {
          guard let key = commands.env.shortcuts.shortcuts(for: id).first else { ctx.log("\(name): no key in this mapping"); continue }
          w.makeFirstResponder(nil)
          for _ in 1...6 { await LagInput.press(key, in: w) }
          await ctx.sleep(1.2)
          ctx.expect(!panel.showing, "\(name): six presses in a row leave the panel closed")
          if panel.showing { withAppAnimation(.fastSnap) { panel.showing = false }; await ctx.sleep(0.8) }
          await LagInput.press(key, in: w)
          try await ctx.waitUntil("\(name): one more press opens it", timeout: 4) { panel.showing && panel.sideViewType == type }
          await ctx.sleep(0.8)
          await LagInput.press(key, in: w)
          try await ctx.waitUntil("\(name): and one more closes it", timeout: 4) { !panel.showing }
          await ctx.sleep(0.8)
        }

        // 3. The example page in a mini-window: ⌃⌘F, then ⌃⌘F twice, the second 250 ms into the exit animation (3 rounds):
        // its look (its own stoplights, or the system's in full screen) follows the window.
        try await ctx.clickRow(d, w, t["mini"])
        _ = try await ctx.readyBrowser(d, w, t["mini"], fixtureReady: false, timeout: 30)
        let miniTab = try page("mini")
        await d.e2eOpenMiniWindow(tabID: t["mini"])
        try await ctx.waitUntil("mini-window open", timeout: 4) { d.e2eMiniWindow(tabID: t["mini"]) != nil }
        let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: t["mini"]), "mini-window")
        let controller = try ctx.unwrap(mini.windowController as? MiniWindowController, "its controller")
        let transitions = EnterTransitions()
        var tokens: [NSObjectProtocol] = []
        for (name, delta) in [(NSWindow.willEnterFullScreenNotification, 1), (NSWindow.didEnterFullScreenNotification, -1),
                              (NSWindow.willExitFullScreenNotification, 1), (NSWindow.didExitFullScreenNotification, -1)] {
          tokens.append(NotificationCenter.default.addObserver(forName: name, object: mini, queue: .main) { _ in
            MainActor.assumeIsolated {
              transitions.inFlight = max(0, transitions.inFlight + delta)
              if name == NSWindow.willEnterFullScreenNotification { transitions.willEnter += 1 }
              if name == NSWindow.didEnterFullScreenNotification { transitions.didEnter += 1 }
            }
          })
        }
        ctx.onCleanup {
          tokens.forEach(NotificationCenter.default.removeObserver)
          if mini.styleMask.contains(.fullScreen) {
            mini.toggleFullScreen(nil)
            _ = await ctx.poll(timeout: 6) { !mini.styleMask.contains(.fullScreen) }
            await ctx.sleep(1)
          }
          app.effects.miniWindows.close(tabID: miniTab.id)
        }
        try await ctx.env.ensureForeground(mini)
        await ctx.sleep(1)
        crop(mini, "03-mini-window", mini.contentView?.bounds)
        var givenUp = 0
        for round in 1...3 {
          if !mini.isKeyWindow { mini.makeKeyAndOrderFront(nil); await ctx.sleep(0.3) }
          await E2EInput.press("f", modifiers: [.control, .command], in: mini)
          try await ctx.waitUntil("round \(round): the mini-window is in full screen", timeout: 8) {
            mini.styleMask.contains(.fullScreen) && transitions.inFlight == 0
          }
          await ctx.sleep(0.6)
          if round == 1 { crop(mini, "04-mini-window-full-screen", mini.contentView?.bounds) }
          let (willBefore, didBefore) = (transitions.willEnter, transitions.didEnter)
          await E2EInput.press("f", modifiers: [.control, .command], in: mini)
          await ctx.sleep(0.25)
          await E2EInput.press("f", modifiers: [.control, .command], in: mini)
          _ = await ctx.poll(timeout: 6) { transitions.inFlight == 0 }
          if transitions.willEnter - willBefore > transitions.didEnter - didBefore { givenUp += 1 }
          transitions.inFlight = 0
          await ctx.sleep(1.5)
          let fs = mini.styleMask.contains(.fullScreen)
          let systemStoplights = mini.standardWindowButton(.closeButton).map { !$0.isHidden } ?? false
          ctx.expect(controller.state.isFullScreen == fs && systemStoplights == fs,
                     "round \(round): the mini-window's look follows it (window \(fs), look \(controller.state.isFullScreen), system stoplights \(systemStoplights))")
          if fs {
            await E2EInput.press("f", modifiers: [.control, .command], in: mini)
            _ = await ctx.poll(timeout: 8) { !mini.styleMask.contains(.fullScreen) && transitions.inFlight == 0 }
            await ctx.sleep(1)
          }
        }
        // Whether macOS gave an entry up (the case the fix is for) is logged, not assumed.
        ctx.log("mini-window: macOS gave up an entry in \(givenUp) of 3 rounds" + (givenUp == 0 ? " (the given-up path wasn't exercised)" : ""))
        ctx.expect(!w.styleMask.contains(.fullScreen), "the browser window stayed out of full screen")
        crop(mini, "05-mini-window-after", mini.contentView?.bounds)
      }
    }]
  }
}
