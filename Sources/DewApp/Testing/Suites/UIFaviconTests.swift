#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Page icons across a relaunch (after a restart a favorite's icon, such as Slack's, shows before it's opened). Phase 1
/// (persist-write) loads a page that draws its icon (a `data:`
/// URL, as Slack does) and pins it as a favorite, and a page whose icon only its own session can fetch (it needs the
/// page's cookie); phase 2 (persist-verify) checks that both icons are there before their pages load.
///
/// Neither sends input (pages are shown through the app's actions), so both run in background mode.
extension UISuites {
  func addFaviconPersistWriteTest(_ s: E2ESuite) {
    s.test("favicons: a page that draws its icon, pinned as an applet, and a page whose icon needs its cookie; recorded",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, _) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let urls = [try ctx.fixture("/favicon/page", ["mode": "session", "color": "16a34a"]),
                  try ctx.fixture("/favicon/page", ["mode": "drawn", "color": "7c3aed"])]
      let t = try await ctx.workspace(d, "Persist Favicons", tree: [("session", []), ("drawn", [])], urls: urls, keep: true)
      if E2EPrivacy.enabled {
        // The copied shared favorite set may already be full. Keep it intact and give only these new fixtures
        // their own cookie/profile scope, which also provides an empty favorite set across the relaunch.
        let workspace = try ctx.unwrap(UUID(uuidString: t.ws).flatMap(app.library.workspace(withID:)), "fixture workspace")
        app.actions.editWorkspace(workspace, ownProfile: true, userInitiated: false)
        ctx.expect(app.library.favorites(for: workspace).isEmpty, "the fixture has its own empty applet set")
      }
      let session = try ctx.unwrap(UUID(uuidString: t["session"]).flatMap(app.library.tab(withID:)), "session page")
      let drawn = try ctx.unwrap(UUID(uuidString: t["drawn"]).flatMap(app.library.tab(withID:)), "drawn page")

      app.actions.goToTab(drawn)
      try await ctx.waitUntil("the engine gives the icon the page drew (a data: URL)", timeout: 10) {
        drawn.liveState.faviconImage != nil && drawn.faviconURL?.scheme == "data"
      }
      try ctx.require(app.actions.makeFavorite(drawn), "pinned as an applet, like Slack")
      if E2EPrivacy.enabled {
        ctx.expectEqual(drawn.favoriteScope, .profile(try ctx.unwrap(UUID(uuidString: t.ws), "fixture workspace ID")),
                        "the fixture applet does not change the copied shared set")
      }

      app.actions.goToTab(session)
      try await ctx.waitUntil("the engine gives the icon only the page's session can fetch", timeout: 10) {
        session.liveState.faviconImage != nil && session.faviconURL?.path == "/favicon/session.png"
      }
      let icon = try ctx.unwrap(session.faviconURL, "icon URL")
      try await ctx.waitUntil("kept in the disk cache", timeout: 5) { FaviconLoader.shared.diskCache?.load(icon) != nil }
      ctx.expect(drawn.isFavorite && app.library.activeFavorite == nil, "the applet is pinned and not open (nothing loads it at the next launch)")
      try ctx.persistExpected(["faviconSessionPage": t["session"], "faviconSessionIcon": icon.absoluteString,
                               "faviconDrawnApplet": t["drawn"], "faviconWorkspace": t.ws])
    }
  }

  func addFaviconPersistVerifyTest(_ s: E2ESuite) {
    s.test("favicons: after relaunch both icons show before their pages load (the applet's tile; the cookie-only icon from the disk cache)",
           requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let exp = ctx.persistedExpected()
      let sessionID = try ctx.unwrap(exp["faviconSessionPage"].flatMap(UUID.init(uuidString:)), "phase-1 record (did persist-write run on this profile?)")
      let session = try ctx.unwrap(app.library.tab(withID: sessionID), "session page")
      let icon = try ctx.unwrap(exp["faviconSessionIcon"].flatMap(URL.init(string:)), "icon URL")
      let favorite = try ctx.unwrap(exp["faviconDrawnApplet"].flatMap(UUID.init(uuidString:)).flatMap(app.library.tab(withID:)), "applet")

      // The icon that needs the page's cookie: the page isn't loaded and the network can't give the icon.
      ctx.expect(!session.liveState.hasBrowser, "the page isn't loaded")
      ctx.expectEqual(session.faviconURL, icon, "its icon URL was saved with the page")
      let status = ((try? await URLSession.shared.data(from: icon))?.1 as? HTTPURLResponse)?.statusCode
      ctx.expectEqual(status, 403, "the icon can't be fetched without the page's cookie")
      let entry = FaviconLoader.shared.entry(for: icon)
      try await ctx.waitUntil("its icon, from the disk cache", timeout: 3) { entry.image != nil }
      let iconPixel = entry.image.flatMap(Self.centrePixel)
      ctx.expect(iconPixel?.close(to: .init(hex: "16a34a"), tolerance: 24) == true, "the page's own icon", "\(String(describing: iconPixel))")

      // The favorite that draws its icon (a data: URL): its tile shows it at once, without loading the favorite.
      ctx.expect(favorite.isFavorite && !favorite.liveState.hasBrowser, "the applet is pinned and not loaded")
      let index = try ctx.unwrap(app.library.favorites(in: .shared).firstIndex(of: favorite), "its place in the shared set")
      let shown = await ctx.poll(timeout: 2) { E2EViewFrames.frame("applets.tile.\(index)", in: w) != nil }
      if !shown, let ws = exp["faviconWorkspace"], let current = d.e2eCurrentWorkspaceID() {
        // A workspace that shows the shared set; the restored one is back for the next test (it checks it).
        await d.e2eSelectWorkspace(id: ws)
        ctx.onCleanup { await d.e2eSelectWorkspace(id: current) }
      }
      var tilePixel: E2ECapture.Pixel?
      try await ctx.waitUntil("its tile shows the icon the page drew", timeout: 5) {
        guard let frame = E2EViewFrames.frame("applets.tile.\(index)", in: w), let image = E2ECapture.windowImage(w) else { return false }
        tilePixel = E2ECapture.pixel(image, atTopLeftPoint: CGPoint(x: frame.midX, y: w.frame.height - frame.midY),
                                     scale: CGFloat(image.width) / w.frame.width)
        return tilePixel?.close(to: .init(hex: "7c3aed"), tolerance: 24) == true
      }
      ctx.expect(!favorite.liveState.hasBrowser, "…and the applet still isn't loaded", "tile centre \(String(describing: tilePixel))")
      ctx.capture(w, "favicons-after-relaunch")
    }
  }

  /// The colour at the centre of an icon.
  @MainActor private static func centrePixel(_ image: NSImage) -> E2ECapture.Pixel? {
    guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
    return E2ECapture.pixel(cgImage, atTopLeftPoint: CGPoint(x: cgImage.width / 2, y: cgImage.height / 2), scale: 1)
  }
}
