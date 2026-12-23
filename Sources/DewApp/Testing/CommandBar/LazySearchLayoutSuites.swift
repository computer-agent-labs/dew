#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

private struct Key { var hostLayouts: Int; var hostMs: Double; var rootLayouts: Int; var rootMs: Double }

/// Lazy Search's height in row steps and its shadow from the card's own frame (part of the `cmd` suite). Opens Lazy
/// Search over a page (Space's command; ⌘T's is the New Page's own search, not this card) and types 20 letters, 10 a
/// second, logging per key the modal host's and the root's layout passes and their time. Run it with and without
/// `DEW_LAZY_SEARCH_LAYOUT_EVERY_KEY=1` and compare the two runs' `lazysearch_typing.*` metrics. Then, the results
/// settled: the list is as tall as its rows (capped on a whole row) and, with the switch off, the shadow sits round the
/// card's glass (the card less its 1 pt rim inset). Captures `lazysearch-typing-final`.
extension CommandTrackSuites {
  static func lazySearchLayoutTests(_ s: E2ESuite) {
    s.test("command bar: typing 20 letters in Lazy Search lays out per key only what changed; the list and shadow fit the results",
           timeout: 90, requires: [.shellDriver, .commandDriver, .fixtures, .realEngine, .foreground]) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let everyKey = LazySearchView.layoutEveryKey
      ctx.log(everyKey ? "the list measures its rows on every update (DEW_LAZY_SEARCH_LAYOUT_EVERY_KEY=1)"
                       : "the list's height is worked out from its rows; the card draws its own shadow")
      let pageID = await d.e2eCreateTab(url: try ctx.fixture("/nav/a.html"), workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, pageID) }
      try await UISuites().windowAtRest(ctx, "page settled", in: w)
      defer { system.env.modals.dismiss() }

      system.run(.lazySearch)
      try await ctx.waitUntil("Lazy Search open", timeout: 3) { system.currentLazySearchModel != nil }
      try await ctx.waitUntil("the bar's field focused", timeout: 3) {
        w.firstResponder.map(CommandBarFieldRegistry.isCommandBarFieldEditor) == true
      }
      let model = try ctx.unwrap(system.currentLazySearchModel, "Lazy Search")
      try await UISuites().windowAtRest(ctx, "Lazy Search open and settled", in: w)

      var keys: [Key] = []
      let text = "openthenewsreadermode"
      for character in text.prefix(20) {
        let host0 = (CommandModalHostingView.layouts, CommandModalHostingView.layoutMs)
        let root0 = (SidebarCellCounters.rootLayouts, SidebarCellCounters.rootLayoutMs)
        await E2EInput.press(character, in: w)
        await ctx.sleep(0.1)   // intentional 10 keys/s typing cadence for per-key layout metrics
        keys.append(Key(hostLayouts: CommandModalHostingView.layouts - host0.0, hostMs: CommandModalHostingView.layoutMs - host0.1,
                        rootLayouts: SidebarCellCounters.rootLayouts - root0.0, rootMs: SidebarCellCounters.rootLayoutMs - root0.1))
      }
      ctx.expectEqual(model.searchText, String(text.prefix(20)), "every letter reached the field")
      for (i, k) in keys.enumerated() {
        ctx.log(String(format: "key %d: host layouts %d (%.1f ms), root layouts %d (%.1f ms)", i + 1, k.hostLayouts, k.hostMs,
                       k.rootLayouts, k.rootMs))
      }
      ctx.metric("lazysearch_typing.host_layouts_per_key", samples: keys.map { Double($0.hostLayouts) }, unit: "count")
      ctx.metric("lazysearch_typing.host_layout_ms_per_key", samples: keys.map(\.hostMs))
      ctx.metric("lazysearch_typing.root_layouts_per_key", samples: keys.map { Double($0.rootLayouts) }, unit: "count")
      ctx.metric("lazysearch_typing.root_layout_ms_per_key", samples: keys.map(\.rootMs))

      // The results settled: the list and the shadow fit them.
      _ = try await ctx.waitUntilSteady("results settled", timeout: 5, interval: 0.05, consecutiveReads: 3) {
        model.flatOptions.map(\.id)
      }
      try await UISuites().windowAtRest(ctx, "Lazy Search card settled", in: w)
      system.modalHostingView?.layoutSubtreeIfNeeded()
      let headers = LazySearchView.showsHeaders(model.filter)
      let cap = LazySearchView.snappedMaxHeight(model.sections, headers: headers).height
      let list = try ctx.unwrap(Self.lazySearchListScrollView(system), "the list's scroll view")
      let content = list.documentView?.frame.height ?? 0
      let expected = min(LazySearchView.rowsHeight(model.sections, headers: headers) ?? content, cap)
      ctx.log(String(format: "%d rows: list %.1f pt, content %.1f pt, expected %.1f pt (cap %.1f)", model.flatOptions.count,
                     list.frame.height, content, expected, cap))
      ctx.expect(abs(list.frame.height - expected) <= 0.5, "the list is as tall as its rows, capped on a whole row",
                 String(format: "%.1f vs %.1f", list.frame.height, expected))
      ctx.expect(abs(min(content, cap) - list.frame.height) <= 0.5, "the worked-out height matches the measured rows",
                 String(format: "content %.1f, list %.1f", content, list.frame.height))
      let card = try ctx.unwrap(E2EViewFrames.frame("lazySearch.card", in: w), "the card's frame")
      if !everyKey, LiquidGlass.isAvailable {
        let shadow = try ctx.unwrap(E2EViewFrames.frame("lazySearch.shadow", in: w), "the card's own shadow")
        let glass = card.insetBy(dx: 1, dy: 1)
        ctx.expect(abs(shadow.minX - glass.minX) <= 0.5 && abs(shadow.minY - glass.minY) <= 0.5
                     && abs(shadow.width - glass.width) <= 0.5 && abs(shadow.height - glass.height) <= 0.5,
                   "the shadow sits round the card's glass", "shadow \(shadow), glass \(glass)")
      } else {
        ctx.expect(E2EViewFrames.frame("lazySearch.shadow", in: w) == nil, "only the layer's shadow is drawn (switch on, or macOS before 26)")
      }
      // A capture to compare both runs by eye: the shadow's band under the card.
      if let image = ctx.capture(w, "lazysearch-typing-final") {
        let scale = CGFloat(image.width) / w.frame.width
        let near = E2ERegion(image, NSRect(x: card.midX - 60, y: card.minY - 6, width: 120, height: 4), windowHeight: w.frame.height, scale: scale)
        let far = E2ERegion(image, NSRect(x: card.midX - 60, y: card.minY - 48, width: 120, height: 4), windowHeight: w.frame.height, scale: scale)
        ctx.log("under the card: \(near?.dominant.description ?? "-") near, \(far?.dominant.description ?? "-") past the shadow")
      }
    }
  }

  /// Lazy Search's list: the visible scroll view in the modal layer with the tallest content.
  @MainActor static func lazySearchListScrollView(_ system: CommandSystem) -> NSScrollView? {
    guard let host = system.modalHostingView else { return nil }
    var found: [NSScrollView] = []
    func walk(_ view: NSView) {
      if let scroll = view as? NSScrollView, !scroll.isHiddenOrHasHiddenAncestor { found.append(scroll) }
      view.subviews.forEach(walk)
    }
    walk(host)
    return found.max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
  }
}
