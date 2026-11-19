import AppKit
import DewCore
import SwiftUI

/// Suggestions: the command bar's one quiet row (⏎ takes it, its ✕ is Not now, ⌘⏎ Never), a site's in its site menu,
/// one a day, and Settings' switch. A test maker offers them here, worded as the real makers' are
/// (`UISuggestionMakersTests`).
extension UISuites {
  func addSuggestionsTests(_ s: E2ESuite) {
    s.test("suggestions: one quiet row on the empty command bar, a site's in its site menu, one a day, Not now and Never, and Settings' switch",
           timeout: 60, requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let suggestions = try ctx.unwrap(app.services.suggestions, "suggestions")
      let commands = try ctx.unwrap(app.commandSystem, "commands")
      let env = commands.env
      final class Maker: SuggestionMaker {
        var offers: [Suggestion] = []
        var taken: [String] = []
        var kinds: [String] { ["address-in-title-bar", "site-notifications"] }
        func suggestions(from log: SuggestionLog, at date: Date) -> [Suggestion] { offers }
      }
      let maker = Maker()
      maker.offers = [
        Suggestion(id: "address-in-title-bar", kind: "address-in-title-bar", title: "Show the address in the title bar?",
                   detail: "You checked a page's address on 3 days this week", actionTitle: "Show address", icon: "link") { [weak maker] in
          maker?.taken.append("address-in-title-bar")
        },
        Suggestion(id: "site-notifications|example.com", kind: "site-notifications", title: "Stop notifications from example.com?",
                   detail: "You dismissed them unread on 3 days", actionTitle: "Stop them", icon: "bell.slash",
                   place: .site("example.com")) { [weak maker] in maker?.taken.append("site-notifications") },
      ]
      var day = 0
      suggestions.now = { Date().addingTimeInterval(Double(day) * 86_400) }
      suggestions.reset()
      suggestions.add(maker)
      let wasOn = app.preferences.suggestions
      ctx.onCleanup {
        env.modals.dismiss()
        suggestions.remove(maker)
        suggestions.reset()
        suggestions.now = { Date() }
        app.setBoolPreference(.suggestions, wasOn)
      }
      app.setBoolPreference(.suggestions, true)

      // The empty bar: the suggestion under its first row, quiet; the highlight starts on that first row.
      let bar = try LazySearchClimbBar(ctx: ctx, window: w)
      try await bar.open()
      try await ctx.waitUntil("the suggestion's row on top", timeout: 3) {
        bar.model?.flatOptions.contains { $0.action == .suggestion(id: "address-in-title-bar") } == true
      }
      let at = try ctx.unwrap(bar.model?.flatOptions.firstIndex { $0.action == .suggestion(id: "address-in-title-bar") }, "its row")
      ctx.expect(at > 0 && bar.model?.highlightedIndex == 0, "never first: ⏎ still does what the first row does")
      ctx.expectEqual(bar.model?.flatOptions[at].verb, "Show address", "what ⏎ does on it")
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "suggestion-command-bar")
      // Typing: gone.
      try await bar.type("exa")
      ctx.expect(bar.model?.flatOptions.contains { if case .suggestion = $0.action { true } else { false } } == false, "no row while typing")
      bar.close()

      // The same day, the site's isn't offered: one a day.
      ctx.expect(suggestions.offer(at: .site("example.com")) == nil, "one a day")

      // Its ✕: Not now, gone for good.
      try await bar.open()
      let row = try ctx.unwrap(bar.model?.flatOptions.first { if case .suggestion = $0.action { true } else { false } }, "the row")
      bar.model?.dismissSuggestion(row)
      try await ctx.waitUntil("Not now: gone", timeout: 3) {
        bar.model?.flatOptions.contains { if case .suggestion = $0.action { true } else { false } } == false
      }
      ctx.expect(suggestions.memory.done.contains("address-in-title-bar"), "it doesn't come back")
      bar.close()

      // The next day, the site's, in its site menu: Not now, Never, and its button.
      day = 1
      let menu = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 350, height: 640), styleMask: [.borderless], backing: .buffered, defer: false)
      menu.isReleasedWhenClosed = false
      ctx.env.registerOwnWindow(menu)
      ctx.onCleanup { menu.orderOut(nil) }
      let url = try ctx.unwrap(URL(string: "https://example.com/"), "url")
      menu.contentView = NSHostingView(rootView: commands.sitePreferencesPopover(host: url.host(), pageURL: url, tabID: nil)
        .environment(app.palette).background(Color(nsColor: .windowBackgroundColor)))
      menu.orderFront(nil)
      _ = try await ctx.visibleControl("sitePreferences.suggestion.take", in: menu, "the site's suggestion")
      ctx.expectEqual(suggestions.memory.shownID, "site-notifications|example.com", "the site menu's is the day's one")
      try await E2EWindowHelpers.captureBothAppearances(ctx, menu, "suggestion-site-menu")
      let take = try await ctx.visibleControl("sitePreferences.suggestion.take", in: menu, "Stop them")
      await E2EInput.click(at: NSPoint(x: take.midX, y: take.midY), in: menu)
      try await ctx.waitUntil("taken", timeout: 3) { maker.taken == ["site-notifications"] }

      // The switch: off, none.
      day = 2
      maker.offers.append(Suggestion(id: "later", kind: "later", title: "Later?", actionTitle: "Do it") {})
      env.modals.present(.accountPreferences(.general))
      _ = try await ctx.visibleControl("preferences.toggle.Suggestions", in: w, "the Suggestions switch")
      ctx.capture(w, "suggestion-switch")
      app.setBoolPreference(.suggestions, false)
      ctx.expect(suggestions.offer(at: .commandBar) == nil, "off: none")
    }

    // The wiring: History's and Lazy Search's Remove (`AppState.removeHistory`) reaches `pagesLeftHistory`.
    s.test("suggestions: removing a site's last page from history forgets what Dew saw of it; a site whose name holds it stays",
           timeout: 30, requires: [.shellDriver]) { ctx in
      _ = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let suggestions = try ctx.unwrap(app.services.suggestions, "suggestions")
      // Two sites of our own; the kept one's name holds the other's, so history's rough cut by text finds both.
      let tag = "suggestions-forget-\(Int(Date().timeIntervalSince1970))"
      let gone = try ctx.unwrap(URL(string: "https://\(tag).example/a"), "gone")
      let kept = try ctx.unwrap(URL(string: "https://kept-\(tag).example/a"), "kept")
      let goneSite = try ctx.unwrap(SuggestionSignal.host(of: gone), "gone's site")
      let keptSite = try ctx.unwrap(SuggestionSignal.host(of: kept), "kept's site")
      for url in [gone, kept] {
        try await app.history.recordVisit(.init(url: url, title: "Suggestions E2E page", visitTime: Date()))
      }
      suggestions.record(SuggestionSignal("zoomed", goneSite))
      suggestions.record(SuggestionSignal("zoomed", keptSite))
      ctx.onCleanup {
        _ = try? await app.history.remove(urls: [gone, kept])
        suggestions.forget(sites: [goneSite, keptSite])
        await app.historyIndex.reload(from: app.history)
      }
      let zoomed = { Set(suggestions.memory.log.signals(of: "zoomed").map(\.subject)) }
      ctx.expect(zoomed().isSuperset(of: [goneSite, keptSite]), "both sites' signals recorded")

      app.removeHistory(urls: [gone], pages: 1, title: "Suggestions E2E page") {}
      try await ctx.waitUntil("the removed site's signals gone", timeout: 5) { !zoomed().contains(goneSite) }
      ctx.expect(zoomed().contains(keptSite), "the site still in history keeps its signals")
      let goneItem = try await app.history.item(for: gone)
      ctx.expect(goneItem == nil, "the page left history")
    }
  }
}
