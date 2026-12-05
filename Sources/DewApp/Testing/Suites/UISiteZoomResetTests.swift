#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A site's zoom from Website settings, reset while none of its pages is open, is off on the next visit: Chromium keeps
/// a zoom per host, and Dew takes back the level it set itself (`SiteZoomsFromSettings`). A person's own ⌘+ stays on
/// the site's other pages, as Chromium keeps it.
extension UISuites {
  func addSiteZoomResetTests(_ s: E2ESuite) {
    s.test("site zoom: a reset made while the site's pages are closed holds on the next visit",
           timeout: 90, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      _ = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let commands = try ctx.unwrap(app.commandSystem, "commands")
      let url = try ctx.fixture("/engine/basic.html", ["zoom": "reset"])
      let host = try ctx.unwrap(PagePreference.normalizedHost(url.host()), "fixture host")
      ctx.log("fixture host \(host); default row zoom \(app.library.defaultPagePreference.zoomFactor.map { "\($0)" } ?? "nil")")
      if let factor = app.library.defaultPagePreference.zoomFactor, abs(factor - 1) > 0.0001 {
        try ctx.skip("the default row has a zoom of its own (\(factor))")
      }
      @MainActor func editor() throws -> SitePreferenceEditor {
        try ctx.unwrap(commands.sitePreferenceEditor(host: host, privateProfile: nil), "the site's editor")
      }
      @MainActor func open() async throws -> (UUID, any BrowserHandle) {
        let workspace = try ctx.unwrap(app.currentWorkspace, "current workspace")
        let tab = try ctx.unwrap(app.actions.createTab(in: workspace, url: url, switchToTab: true, placement: .end), "a new page")
        app.actions.goToTab(tab)
        var handle: (any BrowserHandle)?
        try await ctx.waitUntil("the fixture loaded", timeout: 20) {
          handle = app.runtime.browser(for: tab)
          guard let h = handle else { return false }
          return !h.state.isLoading && h.state.url != nil && h.state.progress >= 1
        }
        return (tab.id, try ctx.unwrap(handle, "the page's browser"))
      }
      @MainActor func close(_ id: UUID) async throws {
        app.closeTab(id, source: .app, stackUndo: false, userInitiated: false, canUndo: false)
        try await ctx.waitUntil("the page closed", timeout: 10) { app.library.tab(withID: id) == nil }
      }
      let level150 = Foundation.log(1.5) / Foundation.log(1.2)

      // 1. Zoom the site to 150% from its settings while its page is open: Chromium stores it for the host.
      let (first, page) = try await open()
      ctx.onCleanup {
        // Leave no per-host zoom behind for later tests: a page at level 0 writes 100% for the host.
        if let opened = try? await open() {
          opened.1.setZoomLevel(0)
          try? await ctx.waitUntil("the host back at 100%", timeout: 5) { abs(opened.1.state.zoomLevel) < 0.01 }
          try? await close(opened.0)
        }
        try? editor().setZoomFactor(nil)
      }
      try editor().setZoomPercent(150)
      try await ctx.waitUntil("the open page at 150%", timeout: 5) { abs(page.state.zoomLevel - level150) < 0.01 }
      try await close(first)

      // 2. Reset the site's row in Settings with no page of it open.
      try editor().reset()
      let rowZoom = try editor().zoomFactorSetting
      ctx.expect(rowZoom == nil, "the row has no zoom of its own after Reset")

      // 3. Visit again: 100% expected.
      let (_, again) = try await open()
      // The page takes its host's level as it loads, and a level Dew set is taken back as it's reported: wait for that
      // (the record let go, the page at 100 %), not for a new page's 0 before its host's level comes.
      let pageHost = url.host()
      try? await ctx.waitUntil("Dew's level taken back", timeout: 5) {
        app.runtime.siteZoomsFromSettings.level(for: pageHost, profile: again.profile) == nil && abs(again.state.zoomLevel) < 0.01
      }
      let level = again.state.zoomLevel
      let percent = Int((pow(1.2, level) * 100).rounded())
      ctx.metric("zoom.after_reset_level", level, unit: "level")
      ctx.log("after Reset, the next visit shows \(percent)% (level \(level))")
      ctx.expect(abs(level) < 0.01, "a reset site opens at 100%", "\(percent)%")
    }

    s.test("site zoom: a person's own zoom stays on the site's next page",
           timeout: 90, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      _ = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      if let factor = app.library.defaultPagePreference.zoomFactor, abs(factor - 1) > 0.0001 {
        try ctx.skip("the default row has a zoom of its own (\(factor))")
      }
      @MainActor func open(_ url: URL) async throws -> (UUID, any BrowserHandle) {
        let workspace = try ctx.unwrap(app.currentWorkspace, "current workspace")
        let tab = try ctx.unwrap(app.actions.createTab(in: workspace, url: url, switchToTab: true, placement: .end), "a new page")
        app.actions.goToTab(tab)
        var handle: (any BrowserHandle)?
        try await ctx.waitUntil("the fixture loaded", timeout: 20) {
          handle = app.runtime.browser(for: tab)
          guard let h = handle else { return false }
          return !h.state.isLoading && h.state.url != nil && h.state.progress >= 1
        }
        return (tab.id, try ctx.unwrap(handle, "the page's browser"))
      }
      @MainActor func close(_ id: UUID) async throws {
        app.closeTab(id, source: .app, stackUndo: false, userInitiated: false, canUndo: false)
        try await ctx.waitUntil("the page closed", timeout: 10) { app.library.tab(withID: id) == nil }
      }
      let first = try ctx.fixture("/engine/basic.html", ["zoom": "own-1"])
      let (id, page) = try await open(first)
      ctx.onCleanup {
        if let opened = try? await open(first) {
          opened.1.setZoomLevel(0)
          try? await ctx.waitUntil("the host back at 100%", timeout: 5) { abs(opened.1.state.zoomLevel) < 0.01 }
          try? await close(opened.0)
        }
      }
      env.run(.zoomIn)
      try await ctx.waitUntil("⌘+ zoomed the page", timeout: 5) { page.state.zoomLevel > 0.1 }
      let zoomed = page.state.zoomLevel
      try await close(id)
      // Another page of the same site: Chromium's memory of the person's zoom holds.
      let (_, next) = try await open(try ctx.fixture("/engine/basic.html", ["zoom": "own-2"]))
      try? await ctx.waitUntil("the site's level on its next page", timeout: 5) { abs(next.state.zoomLevel - zoomed) < 0.01 }
      ctx.log("⌘+ level \(zoomed); the site's next page \(next.state.zoomLevel)")
      ctx.expect(abs(next.state.zoomLevel - zoomed) < 0.01, "the person's zoom stays", "\(next.state.zoomLevel)")
    }
  }
}
