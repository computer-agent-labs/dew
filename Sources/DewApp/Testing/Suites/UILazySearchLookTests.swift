#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Lazy Search's look for review (design rules K24 and G9): the command bar open over a page, its highlighted row and
/// its floating panel's shadow, in light and in dark (`lazy-search-look-light` / `-dark`). Run only when named
/// (`scripts/run-e2e.sh lazy-search-look`): pictures for review, before and after a change to either.
final class UILazySearchLookSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("lazy-search-look", explicitOnly: true) { s in
      s.summary = "Lazy Search over a page: its highlighted row and its shadow, light and dark, for review"
      s.test("lazy search look", timeout: 300, requires: [.shellDriver, .fixtures]) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let tree = try await ctx.workspace(d, "Lazy Search look", tree: [("page", [])], urls: [try ctx.fixture("/nav/a.html")])
        try await ctx.clickRow(d, w, tree["page"])
        _ = try await ctx.readyBrowser(d, w, tree["page"])
        let env = try ctx.unwrap(app.commandSystem?.env, "the command system")

        // A window the size of a laptop screen (or the largest this screen allows), put back after.
        let frameBefore = w.frame
        ctx.onCleanup { w.setFrame(frameBefore, display: true) }
        let screen = (w.screen ?? NSScreen.main)?.visibleFrame ?? frameBefore
        let size = NSSize(width: min(1440, screen.width), height: min(900, screen.height))
        w.setFrame(NSRect(x: screen.minX + (screen.width - size.width) / 2, y: screen.minY + (screen.height - size.height) / 2,
                            width: size.width, height: size.height), display: true)

        ctx.onCleanup { env.modals.dismiss() }
        env.modals.present(.lazySearch(LazySearchRequest(filter: .command)))
        await ctx.sleep(1.2)
        try await E2EWindowHelpers.captureBothAppearances(ctx, w, "lazy-search-look")
      }
    }]
  }
}
