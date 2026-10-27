import AppKit
import DewCore

/// Walkthroughs (explicit only): a check of a change in the real app on the real profile
/// (`scripts/run-e2e.sh walkthrough --profile <snapshot>`), driven as a person would, with real clicks and keys. A real
/// profile's run is private: the only shots kept are of public content the walkthrough opened itself (a public YouTube
/// video, the page's pane cropped out of the browser window), never the sidebar or the profile's own pages.
final class WalkthroughSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("walkthrough", explicitOnly: true) { s in
      s.test("fullscreen video: two real YouTube videos in windows of their own, the browser usable, every way out",
             timeout: 900, requires: [.shellDriver, .foreground, .realEngine]) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let windows = try ctx.unwrap(app.services.windows, "windows")
        try await ctx.env.ensureForeground(w)
        let videoURL = URL(string: "https://www.youtube.com/watch?v=aqz-KE-bpKQ")!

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

        /// A public video in `owner`'s workspace, shown, its player ready (muted, no ad).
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
          try await ctx.waitUntil("YouTube player ready", timeout: 120, poll: 0.3) {
            let q = try? await ctx.js(b, "(()=>{let v=document.querySelector('video');if(!v)return {ready:0};v.muted=true;v.play().catch(()=>{});return {ready:v.readyState,width:v.videoWidth,button:!!document.querySelector('.ytp-fullscreen-button'),ad:!!document.querySelector('.ad-showing')}})()", userGesture: true)
            if (q?["ready"].double ?? 0) >= 2, (q?["width"].double ?? 0) > 0, q?["button"].bool == true, q?["ad"].bool == false { ready += 1 } else { ready = 0 }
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
          let button = try? await ctx.windowPoint(for: ".ytp-fullscreen-button", handle: b)
          let page = b.view.convert(b.view.bounds, to: nil)
          if let button, page.insetBy(dx: 2, dy: 2).contains(button) {
            await E2EInput.hover(to: button, in: window)
            await ctx.sleep(0.25)
            await E2EInput.click(at: button, in: window)
          } else {
            await E2EInput.click(at: video, in: window, clickCount: 2)
          }
          try await ctx.waitUntil("the video goes full screen in a window of its own", timeout: 15) {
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

        // 3. A second browser window (⌥⌘N, as a person opens one) with its own video full screen: two video windows.
        let before = Set(windows.open.map(ObjectIdentifier.init))
        await E2EInput.press("n", modifiers: [.command, .option], in: w)
        var second: AppState?
        try await ctx.waitUntil("⌥⌘N opens a second window", timeout: 8) {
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
        let exitButton = try await ctx.windowPoint(for: ".ytp-fullscreen-button", handle: b1)
        await E2EInput.hover(to: exitButton, in: fw1)
        await ctx.sleep(0.4)
        await E2EInput.click(at: try await ctx.windowPoint(for: ".ytp-fullscreen-button", handle: b1), in: fw1)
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
    }]
  }
}
