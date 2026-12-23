#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Dogfood follow-ups (part of the `cmd` suite): an address with
/// a port goes to it (one whose host doesn't resolve shows the error card; a host Chromium refuses is searched), the list
/// stays inside the panel, and
/// Duplicate page on a favorite makes a page. Typed through the field editor and run as commands, so background mode
/// runs them.
extension CommandTrackSuites {
  static func commandBarDogfoodTests(_ s: E2ESuite) {
    let web: Set<E2ERequirement> = [.shellDriver, .commandDriver, .fixtures, .realEngine]

    s.test("command bar: an address with a port goes to it; a host that doesn't resolve shows the error card", timeout: 60,
           requires: web) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      _ = try await ctx.workspace(d, "Go to port", tree: [("start", [])])
      let page = try ctx.fixture("/find/many.html")
      let port = try ctx.unwrap(page.port, "the fixture server's port")
      let typedHost = "\(page.host ?? "127.0.0.1"):\(port)/find/many.html"

      @MainActor func typeInBar(_ text: String) async throws -> LazySearchModel {
        if system.currentLazySearchModel == nil { system.env.presentLazySearch() }
        try await ctx.waitUntil("Lazy Search open", timeout: 3) { system.currentLazySearchModel != nil }
        let model = try ctx.unwrap(system.currentLazySearchModel, "Lazy Search")
        try await ctx.waitUntil("the bar's field focused", timeout: 3) {
          w.firstResponder.map(CommandBarFieldRegistry.isCommandBarFieldEditor) == true
        }
        let editor = try ctx.unwrap(w.firstResponder as? NSTextView, "the field editor")
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
        do {
          try await ctx.waitUntil("\"\(text)\" typed", timeout: 3) { model.searchText == text }
        } catch {
          ctx.log("the bar has \"\(model.searchText)\", its field \"\(editor.string)\"")
          throw error
        }
        ctx.log("\(text): first row \(model.flatOptions.first.map { "\($0.action)" } ?? "none"), sections \(model.sections.map(\.title))")
        return model
      }

      @MainActor func goTo(_ text: String) async throws -> BrowserTab {
        let model = try await typeInBar(text)
        guard case .goTo = model.flatOptions.first?.action else { try ctx.fail("Go to is the first row for \(text)") }
        ctx.expect(model.isGoToHighlighted, "Go to is highlighted, so Return goes to it")
        let before = d.e2eActiveTabID()
        model.choose(at: model.highlightedIndex)   // Return
        try await ctx.waitUntil("a page for \(text)", timeout: 5) { d.e2eActiveTabID() != nil && d.e2eActiveTabID() != before }
        let id = try ctx.unwrap(d.e2eActiveTabID().flatMap(UUID.init(uuidString:)), "the new page")
        return try ctx.unwrap(app.library.tab(withID: id), "the new page")
      }

      try await ctx.step("an IP and port: Go to, and the page loads") {
        let tab = try await goTo(typedHost)
        ctx.expectEqual(tab.url?.absoluteString, "http://\(typedHost)", "the address, with http://")
        try await ctx.waitUntil("the page loaded", timeout: 10) { tab.liveState.loadState == .loaded(nil) }
        ctx.expect(tab.liveState.loadState.error == nil, "no error")
      }

      try await ctx.step("a host ending in a number that isn't an IP address: no Go to (Chromium refuses it), Search") {
        let model = try await typeInBar("tab\(typedHost)")
        ctx.expect(!model.flatOptions.contains { if case .goTo = $0.action { return true } else { return false } }, "no Go to row")
        guard case .search = model.flatOptions.first?.action else { try ctx.fail("Search is the first row") }
        try await UISuites().windowAtRest(ctx, "search row settled", in: w)
        ctx.capture(w, "search-row")
        // The bar stays open: the next steps type over it.
      }

      try await ctx.step("a time: no Go to, Search (shorthand IPv4 such as 10 isn't an address)") {
        let model = try await typeInBar("10:30")
        ctx.expect(!model.flatOptions.contains { if case .goTo = $0.action { return true } else { return false } }, "no Go to row")
        guard case .search = model.flatOptions.first?.action else { try ctx.fail("Search is the first row") }
      }

      // "site:reddit.com" mustn't lead as Go to and open a blank page; "example.com " mustn't search Google.
      // (Expectations, not failures: the captures are the before/after pair.)
      try await ctx.step("a word and a colon: Search first, no Go to") {
        let model = try await typeInBar("site:reddit.com")
        ctx.expect(!model.flatOptions.contains { if case .goTo = $0.action { return true } else { return false } }, "no Go to row")
        if case .search = model.flatOptions.first?.action {} else { ctx.expect(false, "Search is the first row") }
        try await UISuites().windowAtRest(ctx, "word colon row settled", in: w)
        ctx.capture(w, "word-colon-searches")
      }

      try await ctx.step("an address with a space after it: Go to first") {
        let model = try await typeInBar("example.com ")
        if case .goTo = model.flatOptions.first?.action {} else { ctx.expect(false, "Go to is the first row") }
        try await UISuites().windowAtRest(ctx, "address space row settled", in: w)
        ctx.capture(w, "address-space-goes-to")
      }

      try await ctx.step("a host that doesn't resolve, with a port: Go to, and the error card") {
        let host = "dew-e2e-does-not-exist.invalid:\(port)/find/many.html"
        let tab = try await goTo(host)
        ctx.expectEqual(tab.url?.absoluteString, "http://\(host)", "the address, with http://")
        try await ctx.waitUntil("the error card", timeout: 15) { tab.liveState.loadState.error != nil }
        ctx.expectEqual(tab.liveState.loadState.error?.code, -105, "the name didn't resolve")
        try await UISuites().windowAtRest(ctx, "error card settled", in: w)
        ctx.capture(w, "go-to-unresolved-host")
      }
    }

    s.test("command bar: rows past the bottom stay inside the panel (capture)", timeout: 60, requires: web) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      _ = try await ctx.workspace(d, "Panel clip", tree: [("one", [])])
      system.env.presentLazySearch()
      try await ctx.waitUntil("Lazy Search open", timeout: 3) { system.currentLazySearchModel != nil }
      let model = try ctx.unwrap(system.currentLazySearchModel, "Lazy Search")
      // Every command (⌘K's list): more rows than the panel holds, most with keycaps.
      model.filter = .command
      try await ctx.waitUntil("the command list", timeout: 5) { model.flatOptions.count >= 20 }
      ctx.log("\(model.flatOptions.count) rows")
      try await UISuites().windowAtRest(ctx, "command list settled", in: w)
      ctx.capture(w, "command-bar-list-clipped")
      // ⌫ back to the empty bar: its first row is highlighted, not the commands' fifth.
      model.highlightedIndex = 4
      model.stepBack()
      try await ctx.waitUntil("the empty bar", timeout: 3) { model.filter == nil }
      ctx.expectEqual(model.highlightedIndex, 0, "the first row")
      try await UISuites().windowAtRest(ctx, "empty bar settled", in: w)
      ctx.capture(w, "back-from-commands-highlight")
      system.env.modals.dismiss()
      try await ctx.waitUntil("Lazy Search closed", timeout: 3) { system.currentLazySearchModel == nil }
    }

    s.test("command bar: Duplicate page on an applet makes a page in the workspace in front", timeout: 60,
           requires: web) { ctx in
      let (d, _, _) = try await ctx.commandTrackShell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      UISuites.isolatePrivateFavoriteFixtures(ctx, app)
      let before = Set(app.library.allFavorites.map(\.id))
      ctx.onCleanup { UISuites.removeFavorites(app, except: before) }
      let tree = try await ctx.workspace(d, "Duplicate applet", tree: [("page", [])])
      let workspace = try ctx.unwrap(UUID(uuidString: tree.ws).flatMap(app.library.workspace(withID:)), "workspace")
      try ctx.require(app.actions.favoritePlacesLeft >= 1, "a free applet place")
      let url = try ctx.fixture("/tab", ["n": "applet"])
      let favorite = try ctx.unwrap(app.actions.addFavorite(url: url), "applet")
      try await ctx.waitUntil("the applet shows", timeout: 5) { d.e2eActiveTabID() == favorite.id.uuidString }
      let pagesBefore = workspace.tabs.map(\.id)

      system.env.run(.duplicateMainPage)
      try await ctx.waitUntil("a copy in the workspace", timeout: 3) { workspace.tabs.count == pagesBefore.count + 1 }
      let copy = try ctx.unwrap(workspace.tabs.first { !pagesBefore.contains($0.id) }, "the copy")
      ctx.expectEqual(copy.url, url, "the applet's address")
      ctx.expect(!copy.isFavorite, "a page, not another applet")
      ctx.expect(favorite.isFavorite, "the applet stays")
      ctx.log("copy at \(workspace.tabs.firstIndex(of: copy) ?? -1) of \(workspace.tabs.count)")
    }
  }
}
