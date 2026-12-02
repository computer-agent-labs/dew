#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Pages waiting for the tour after Set Up kept across a quit (`ExtensionPagesAfterTour`): two launches on one profile,
/// `scripts/run-e2e.sh extension-pages-relaunch` (explicit only, with Tips on: `--hints` for each launch).
/// - extension-pages-held: Set Up ends with the tour to come; the probe extension opens a page by itself, which waits;
///   "From folders on your Mac" waits too. Dew quits through its own quit (a quit Apple event, as the Dock sends): the
///   engine closes the waiting page as it shuts down.
/// - extension-pages-back: relaunched, the tour picks up and nothing has come yet; once it's over the page comes back by
///   its address, behind, and the folder page opens in front.
final class ExtensionPagesRelaunchE2ESuites: E2ESuiteProvider {
  static let pageName = "extension-welcome-kept"
  static let folderExtensionID = String(repeating: "e", count: 32)

  override func suites() -> [E2ESuite] {
    let shell: Set<E2ERequirement> = [.shellDriver, .fixtures, .realEngine]
    return [
      E2ESuite("extension-pages-held", explicitOnly: true) { s in
        s.summary = "Kept extension pages phase 1: a page an extension opens by itself waits for the tour; Dew quits."
        s.test("extension pages kept: one waits for the tour as Dew quits (phase 1)", timeout: 120, requires: shell) { ctx in
          let (d, w) = try await ctx.shell()
          let (app, hints, pages) = try Self.ready(ctx)
          let extensions = try ctx.unwrap(app.commandSystem?.extensions, "extensions system")
          _ = try await ctx.probeExtension()
          app.setBoolPreference(.enableNudges, true)
          let a = try await ctx.workspace(d, "Extension pages kept", tree: [("page", [])], urls: [try ctx.fixture("/tab", ["n": "kept"])],
                                          keep: true)
          await d.e2eSelectWorkspace(id: a.ws)
          try await ctx.clickRow(d, w, a["page"])
          let b = try await ctx.readyBrowser(d, w, a["page"])
          _ = try await ctx.waitForJS(b, "document.documentElement.getAttribute('data-dewprobe') === 'cs-ran'", timeout: 15)
          // An import found an extension from a folder, not in Dew (kept on disk for the next launch).
          extensions.unpackedRecord = UnpackedExtensionsRecord(entries: [.init(
            id: Self.folderExtensionID, name: "Fixture Kept Tool", folder: "/nonexistent/fixture-kept-tool", browser: "Arc",
            manifest: nil, isEnabled: true, icon: nil)])
          extensions.unpackedStore.save(extensions.unpackedRecord)
          extensions.unpackedOffer = nil

          pages.setupStarted()
          // Set Up's end as `OnboardingSystem.finish` has it: done on disk (an automated profile never went through it),
          // so the next launch knows Set Up is over and only the tour holds.
          let setup = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.onboarding, "setup")
          setup.store.markCompleted()
          pages.setupEnded(tourComes: true)
          hints.startOverForTests()
          ctx.expect(hints.setupFinished(cohort: .fresh, tour: true), "the tour starts")
          pages.tourStartAnswered()
          try await ctx.waitUntil("the tour runs", timeout: 5) { hints.isTourRunning }

          let url = try ctx.fixture("/tab", ["n": Self.pageName])
          _ = try await ctx.js(b, "(window.postMessage({type: 'dewprobe-request', what: 'open-tab', url: '\(url.absoluteString)'}, '*'), true)")
          try await ctx.waitUntil("the extension's page waits, its address kept", timeout: 15) {
            pages.savedPages.contains { $0.url == url }
          }
          ctx.expect(!app.library.workspaces.flatMap(\.tabs).contains { $0.url == url }, "not a page")
          ctx.expect(!app.library.workspaces.flatMap(\.tabs).contains { DewPage.page($0.url) == .unpackedExtensions }, "no folder page")
          ctx.expect(pages.isArmed, "still waiting for the tour as Dew quits")
          // Quit as the Dock and scripts do (a quit Apple event): Dew's own quit path, in the background.
          ctx.runner.requestRealQuit(.appleEvent(reason: nil))
        }
      },
      E2ESuite("extension-pages-back", explicitOnly: true) { s in
        s.summary = "Kept extension pages phase 2: relaunched, the page waits for the tour, then comes back with the folder page."
        s.test("extension pages kept: back by address once the tour is over, the folder page in front (phase 2)",
               timeout: 120, requires: shell) { ctx in
          _ = try await ctx.shell()
          let (app, hints, pages) = try Self.ready(ctx)
          let extensions = try ctx.unwrap(app.commandSystem?.extensions, "extensions system")
          @MainActor func kept() -> [BrowserTab] {
            app.library.workspaces.flatMap(\.tabs).filter { $0.url?.absoluteString.contains(Self.pageName) == true }
          }
          ctx.onCleanup {
            app.defaults.removeObject(forKey: ExtensionPagesAfterTour.armedKey)
            app.defaults.removeObject(forKey: ExtensionPagesAfterTour.savedKey)
            extensions.unpackedRecord = UnpackedExtensionsRecord()
            extensions.unpackedStore.save(extensions.unpackedRecord)
          }
          ctx.expect(pages.isArmed, "the quit kept the hold")
          ctx.expect(pages.savedPages.contains { $0.url.absoluteString.contains(Self.pageName) }, "and the waiting page's address",
                     "\(pages.savedPages.map(\.url.absoluteString))")
          try await ctx.waitUntil("the tour picked up", timeout: 10) { hints.isTourRunning }
          await ctx.sleep(1)
          ctx.expect(kept().isEmpty, "nothing comes while the tour runs")
          ctx.expect(!app.library.workspaces.flatMap(\.tabs).contains { DewPage.page($0.url) == .unpackedExtensions }, "no folder page yet")

          hints.send(.tourSkip)
          try await ctx.waitUntil("the folder page in front once the tour is over", timeout: 10) {
            !hints.isTourRunning && app.mainPaneTab?.dewPage == .unpackedExtensions
          }
          ctx.expectEqual(kept().count, 1, "the page back by its address, once")
          ctx.expect(!pages.isArmed && pages.savedPages.isEmpty, "nothing kept for later")
        }
      },
    ]
  }

  @MainActor static func ready(_ ctx: E2EContext) throws -> (AppState, HintSystem, ExtensionPagesAfterTour) {
    let app = try ctx.unwrap(E2EDew.app, "app")
    let hints = try ctx.unwrap(app.hints, "Tips")
    if !hints.isEnabled { throw E2ESkip(description: "Tips are off in this run: run with --extra \"--hints\"") }
    return (app, hints, try ctx.unwrap(app.services.extensionPagesAfterTour, "extension pages after the tour"))
  }
}
