#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Drawn symbols: a symbol drawn for the person is drawn as the SF Symbols beside
/// it are (`IconSpec.drawn`, `SymbolImages.drawn`): a bitmap in the same ink, at the context's size and
/// weight. Nothing in Dew names one yet (a command's icon will, with the icon field), so the test gives the top bar's
/// own buttons drawn icons directly and captures them beside Dew's built-ins, light and dark: `drawn-symbols-<look>-sf`
/// with each command's own symbol, `drawn-symbols-<look>-drawn` with the drawn ones.
extension UISuites {
  static let drawnSamples: [(name: String, svg: String)] = [
    ("Teapot", #"<svg viewBox="0 0 120 120"><path d="M34 46 H82 C88 62 88 80 76 92 H40 C28 80 28 62 34 46 Z" fill="none" stroke="black" stroke-width="8.5"/><path d="M46 46 C46 34 70 34 70 46" fill="none" stroke="black" stroke-width="8.5"/><circle cx="58" cy="24" r="5" fill="black"/><path d="M31 76 C22 72 16 64 12 50" fill="none" stroke="black" stroke-width="8.5"/><path d="M86 56 C106 54 106 80 82 82" fill="none" stroke="black" stroke-width="8.5"/></svg>"#),
    ("Sailboat", #"<svg viewBox="0 0 120 120"><g fill="none" stroke="black" stroke-width="8.5"><path d="M58 14 V74 H22 Z"/><path d="M68 26 C84 40 92 56 94 74 H68 Z"/><path d="M12 86 H108 L100 98 C98 102 95 104 90 104 H30 C25 104 22 102 20 98 Z"/></g></svg>"#),
    ("Ramen", #"<svg viewBox="0 0 120 120"><path d="M12 54 H108 A48 40 0 0 1 12 54 Z" fill="none" stroke="black" stroke-width="8.5"/><line x1="44" y1="107" x2="76" y2="107" stroke="black" stroke-width="8.5"/><line x1="46" y1="42" x2="98" y2="10" stroke="black" stroke-width="8.5"/><line x1="62" y1="42" x2="108" y2="23" stroke="black" stroke-width="8.5"/><path d="M24 42 q6 -8 0 -15 q-6 -8 0 -15" fill="none" stroke="black" stroke-width="6"/></svg>"#),
    ("Cactus", #"<svg viewBox="0 0 120 120"><g fill="none" stroke="black" stroke-width="8.5"><path d="M52 82 V24 C52 14 68 14 68 24 V82"/><path d="M52 62 H40 C33 62 30 58 30 51 V40"/><path d="M68 54 H80 C87 54 90 50 90 43 V34"/><path d="M32 82 H88 L83 104 H37 Z"/></g></svg>"#),
    ("Avocado", #"<svg viewBox="0 0 120 120"><g fill="none" stroke="black" stroke-width="8.5"><path d="M60 12 C74 12 80 26 84 40 C88 52 98 60 98 78 C98 96 82 108 60 108 C38 108 22 96 22 78 C22 60 32 52 36 40 C40 26 46 12 60 12 Z"/></g><circle cx="60" cy="78" r="15" fill="black"/></svg>"#),
    ("Lighthouse", #"<svg viewBox="0 0 120 120"><g fill="none" stroke="black" stroke-width="8.5"><path d="M46 58 L40 108 L80 108 L74 58"/><line x1="36" y1="56" x2="84" y2="56"/><path d="M45 56 V36 H75 V56"/><path d="M47 36 A13 13 0 0 1 73 36"/><line x1="31" y1="44" x2="17" y2="40"/><line x1="89" y1="44" x2="103" y2="40"/></g></svg>"#),
  ]

  func addDrawnSymbolsTests(_ s: E2ESuite) {
    s.test("drawn symbols: drawn as the SF Symbols beside them in the top bar, light and dark; one not here draws nothing",
           requires: [.shellDriver, .fixtures, .captures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let savedLayout = app.preferences.buttonLayout
      let scheme = app.colorScheme
      let frame = w.frame
      let drafts = UISuites.drawnSamples.map { DrawnSymbol(name: $0.name, svg: $0.svg, by: "dewAgent") }
      ctx.onCleanup {
        DrawnSymbolCatalog.removeDrafts(drafts.map(\.id))
        app.preferences.buttonLayout = savedLayout
        app.colorScheme = scheme
        w.setFrame(frame, display: true)
      }
      // At 2x on the host's Retina screen when the run asks for it (`DEW_E2E_PIXEL_2X=1`, design rule P1); nothing
      // otherwise.
      try await PixelScreen.moveToTwoX(w, ctx)
      w.setContentSize(NSSize(width: 1200, height: 760))
      // As many of the person's own buttons as the top bar takes, beside Dew's built-ins in their SF Symbols.
      let commands = Array(([.findText, .zoomIn, .lockMainPage, .newFolder] as [CommandID]).prefix(ButtonLayout.maxOwnButtons(in: .topBar)))
      var layout = ButtonLayout.standard
      for c in commands { ctx.expect(layout.add(c, to: .topBar), "\(c.rawValue) fits in the top bar") }
      app.preferences.buttonLayout = layout
      let ids = try await ctx.workspace(d, "Drawn", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      let tab = try ctx.unwrap(UUID(uuidString: ids["a"]).flatMap { app.library.tab(withID: $0) }, "page")
      try await ctx.clickSettledRow(d, w, ids["a"])
      // The page commands' buttons show only with a page shown.
      try await ctx.waitUntil("the page loaded", timeout: 10) { tab.liveState.loadState == .loaded(nil) }

      @MainActor func own() -> [TopBarButton] {
        var out: [TopBarButton] = []
        func walk(_ v: NSView) {
          if let b = v as? TopBarButton, b.accessibilityIdentifier().hasPrefix("topbar.own.") { out.append(b) }
          v.subviews.forEach(walk)
        }
        // From the window's frame view: the top bar isn't always inside the content view.
        (w.contentView?.superview ?? w.contentView).map(walk)
        return out.sorted { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
      }
      do {
        try await ctx.waitUntil("the command buttons in the top bar", timeout: 10) { own().count == commands.count }
      } catch {
        var ids: [String] = []
        @MainActor func walk(_ v: NSView) { if v is TopBarButton { ids.append(v.accessibilityIdentifier()) }; v.subviews.forEach(walk) }
        (w.contentView?.superview ?? w.contentView).map(walk)
        ctx.log("top bar buttons: \(ids); layout: \(app.preferences.buttonLayout.items(.topBar))")
        throw error
      }

      // A drawn icon at the top bar's size: the frame of a 16 pt symbol, never the 120-unit drawing scaled to its box.
      for draft in drafts { DrawnSymbolCatalog.addDraft(draft) }
      // Outlines are made off the main thread: wait for them, as a button redraws once one is.
      for draft in drafts { _ = await DrawnSymbolCatalog.outlineMade(draft.id, weight: NSFont.Weight.regular.rawValue) }
      let scale = w.backingScaleFactor
      for draft in drafts {
        let drawn = try ctx.unwrap(IconGlyph.draw(.drawn(DrawnSymbol.text(for: draft.id)),
                                                  .init(color: .labelColor, fontSize: Metrics.topBarSymbolSize, size: 0, height: 0),
                                                  cache: nil, offline: true, appearance: w.effectiveAppearance, scale: scale),
                                   "\(draft.name) drawn")
        let longer = max(drawn.frame.width, drawn.frame.height)
        ctx.expect((12...19).contains(longer), "\(draft.name) is a 16 pt symbol's size (\(drawn.frame.size))")
      }
      ctx.expect(IconGlyph.draw(.drawn(DrawnSymbol.text(for: UUID())), .init(color: .labelColor, fontSize: 16, size: 0, height: 0),
                                cache: nil, offline: true, appearance: w.effectiveAppearance, scale: scale) == nil,
                 "a symbol not here draws nothing, so the button keeps its own icon")

      // Each command's own symbol, light then dark; then the drawn ones, dark then light (a look's change redraws them).
      for look in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = look
        await ctx.sleep(0.4)
        ctx.capture(w, "drawn-symbols-\(look == .dark ? "dark" : "light")-sf")
      }
      for (b, draft) in zip(own(), drafts) { b.icon = .drawn(DrawnSymbol.text(for: draft.id)) }
      for look in [ColorSchemeSetting.dark, .light] {
        app.colorScheme = look
        await ctx.sleep(0.4)
        ctx.expect(own().allSatisfy { if case .drawn = $0.icon { true } else { false } }, "the drawn icons stay through the look's change")
        ctx.capture(w, "drawn-symbols-\(look == .dark ? "dark" : "light")-drawn")
      }
    }
  }
}
