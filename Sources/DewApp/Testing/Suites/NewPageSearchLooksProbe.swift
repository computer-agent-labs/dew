#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The New Page's own search, captured: opened with ⌘T and shown focused and empty (`rest`: the picture clear), with
/// "github" typed and with "12*7" (an on-Mac answer; both under the typing frost), and with the last row highlighted
/// (`lastrow`: "sdasda" typed, ↓ to the end, its drop shadow whole under it), and with more rows than shown (`capped`:
/// 7 or more, the sixth, the last one visible, under the real pointer, its shadow whole), in light and dark on the
/// calm planet in Magic (the Mac's light or dark appearance), the calm clouds and dusk, and the loud D10 aurora (each picture's own
/// -light or -dark art). Then, on D10: a New Side Page's own search (a narrow pane: the rows' overhang goes first), a
/// narrow window, the window inactive behind a second one, an incognito workspace's New Page (the floating bar), and the
/// typing frost coming in under Reduce Motion (a 0.15 s crossfade). One window size, one fixture and one state for every
/// set. In a 2x run (`DEW_E2E_PIXEL_2X=1`) the window sits on a Retina screen and every capture is 2x. Explicit only.
///
/// Every "github" capture logs both cards' frames in points (`cards …`). Captures are named
/// `final-<state>-<appearance>-<picture>[-<where>]` (`final-typed-dark-D10`, `final-typed-light-D10-side`).
final class NewPageSearchLooksProbe: E2ESuiteProvider {
  /// The toggle's three modes (`NewPageModeToggle`), real keys through each: ⇥ to Ask, words written, ⇥ to Commands, ⇥
  /// back, in light and dark; each at rest and, for Ask, on its way in and out. The words' line, the toggle and the card's
  /// top stay where they are; the key typed right after ⇥ lands in the new mode's field.
  @MainActor
  private static func modes(_ ctx: E2EContext, inSide: Bool = false, width: CGFloat? = nil) async throws {
    let (d, w, _) = try await ctx.commandTrackShell()
    // At 2x on the host's Retina screen when the run asks for it (`DEW_E2E_PIXEL_2X=1`, design rule P1); nothing otherwise.
    try await PixelScreen.moveToTwoX(w, ctx)
    let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
    let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let saved = (scene: NewPageLook.pinnedScene, scheme: app.colorScheme)
    ctx.onCleanup {
      NewPageLook.pinnedScene = saved.scene
      app.colorScheme = saved.scheme
      system.env.modals.dismiss()
    }
    _ = try await ctx.workspace(d, "New Page modes", tree: [])
    let pageID = await d.e2eCreateTab(url: try ctx.fixture("/keyboard/typing.html"), workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
    try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, pageID) }
    @MainActor func find<T: NSView>(_ type: T.Type, in view: NSView? = nil) -> T? {
      guard let view = view ?? w.contentView else { return nil }
      if let hit = view as? T, !hit.isHiddenOrHasHiddenAncestor { return hit }
      for sub in view.subviews { if let hit = find(type, in: sub) { return hit } }
      return nil
    }
    @MainActor func frame(_ view: NSView?) -> CGRect { view.map { $0.convert($0.bounds, to: nil) } ?? .null }
    @MainActor func shown(_ id: String) -> CGRect? { E2EViewFrames.frame(id, in: w) }
    NewPageLook.pinnedScene = "calm-clouds"
    let before = w.frame
    if let width {
      w.setFrame(NSRect(x: before.minX, y: before.minY, width: width, height: before.height), display: true)
      await ctx.sleep(0.5)
    }
    ctx.onCleanup { w.setFrame(before, display: true) }
    let place = (inSide ? "-side" : "") + (width.map { "-\(Int($0))" } ?? "")
    for scheme in [ColorSchemeSetting.light, .dark] {
      let name = (scheme == .dark ? "dark" : "light") + place
      app.colorScheme = scheme
      await ctx.sleep(0.3)
      if inSide { system.env.newPageCommand(inSide: true) } else { await E2EInput.press("t", modifiers: .command, in: w) }
      let opened = await ctx.poll(timeout: 3) {
        system.env.isEmbeddedNewPageSearch(system.env.modals.modal) && find(NewPageSearchHost.self).map { $0.search != nil && $0.inSide == inSide } == true
      }
      guard opened, let host = find(NewPageSearchHost.self), let model = host.search?.model else {
        ctx.expect(false, "\(name): ⌘T opens the New Page's own search")
        continue
      }
      await ctx.sleep(0.8)
      ctx.expectEqual(model.newPageMode, .search, "\(name): it opens on Search")
      ctx.capture(w, "modes-\(name)-1-search")
      let toggle = frame(find(NewPageModeToggle.self)), card = host.cardFrames.field ?? .null
      ctx.log("\(name) search: pane \(host.bounds.width) card \(card) toggle \(toggle) hint \(String(describing: shown("newPageSearch.nextMode")))")
      // The bar and its toggle stay in the pane, clear of each other.
      @MainActor func expectFits(_ what: String) {
        guard let field = host.cardFrames.field else {
          ctx.expect(false, "\(name) \(what): the field's card")
          return
        }
        let bar = host.convert(field, to: nil), pane = frame(host), beside = frame(find(NewPageModeToggle.self))
        ctx.expect(pane.minX <= bar.minX && bar.maxX <= pane.maxX, "\(name) \(what): the bar is in its pane", "\(bar) in \(pane)")
        if !beside.isNull {
          ctx.expect(bar.maxX < beside.minX && beside.maxX <= pane.maxX, "\(name) \(what): the toggle beside it, in the pane", "\(beside) by \(bar)")
        }
      }
      expectFits("search")
      // The picked mode's key has its light along its top (design rule G2), wherever it slid.
      @MainActor func expectKeyLight(_ what: String) {
        ctx.expectEqual(find(NewPageModeToggle.self)?.keyLightDropForTesting, 0, "\(name) \(what): the key's light runs along its top")
      }
      expectKeyLight("search")
      ctx.expectEqual(shown("newPageSearch.nextMode") != nil, !inSide, "\(name): the ⇥ hint where the field has room for it")

      guard model.newPageModes.contains(.ask) else {
        ctx.expect(false, "\(name): Ask is on the toggle (\(model.newPageModes))")
        continue
      }
      // ⇥, and a key right after it.
      await E2EInput.press(.tab, in: w)
      await E2EInput.type("w", in: w)
      ctx.capture(w, "modes-\(name)-2-ask-on-its-way")
      let askField = w.firstResponder as? DewAgentFieldTextView
      ctx.expect(askField != nil, "\(name): ⇥ gives Ask's field the keyboard", "\(String(describing: w.firstResponder))")
      ctx.expectEqual(askField?.string, "w", "\(name): the key after ⇥ is Ask's")
      await ctx.sleep(0.8)
      ctx.expect(host.cardFrames.field?.minY == card.minY && (host.cardFrames.field?.height ?? 0) > card.height,
                 "\(name): the card grows down from where it was", "\(String(describing: host.cardFrames.field)) from \(card)")
      ctx.expectEqual(frame(find(NewPageModeToggle.self)), toggle, "\(name): the toggle stays where it was")
      ctx.expect(host.cardFrames.rows == nil, "\(name): nothing is listed under Ask")
      expectFits("ask")
      await E2EInput.type("hat can you do?", in: w)
      await ctx.sleep(0.4)
      ctx.capture(w, "modes-\(name)-3-ask-typed")
      await E2EInput.press("a", modifiers: .command, in: w)
      await E2EInput.press(.delete, in: w)
      await ctx.sleep(0.3)
      ctx.capture(w, "modes-\(name)-4-ask")
      expectKeyLight("ask")

      await E2EInput.press(.tab, in: w)
      ctx.capture(w, "modes-\(name)-5-ask-on-its-way-out")
      ctx.expectEqual(model.newPageMode, .commands, "\(name): ⇥ again goes to Commands")
      await ctx.sleep(0.8)
      ctx.capture(w, "modes-\(name)-6-commands")
      expectKeyLight("commands")
      ctx.expect(host.cardFrames.rows == nil && host.cardFrames.field?.height == card.height, "\(name): Commands is the bar alone until something is typed")
      await E2EInput.type("link", in: w)
      _ = await ctx.poll(timeout: 2) { model.searchText == "link" && host.cardFrames.rows != nil }
      ctx.expectEqual(model.searchText, "link", "\(name): the search's field has the keyboard back")
      ctx.expect(host.cardFrames.rows != nil, "\(name): its rows come with the words")
      expectFits("commands")
      await E2EInput.press("a", modifiers: .command, in: w)
      await E2EInput.press(.delete, in: w)
      await ctx.sleep(0.3)
      ctx.expect(host.cardFrames.rows == nil, "\(name): and go with them")
      // ⌘K lists every command, from there too.
      await E2EInput.press("k", modifiers: .command, in: w)
      _ = await ctx.poll(timeout: 2) { host.cardFrames.rows != nil }
      ctx.expect(model.newPageMode == .commands && host.cardFrames.rows != nil, "\(name): ⌘K opens the list")
      await ctx.sleep(0.5)
      ctx.capture(w, "modes-\(name)-6b-command-k")
      await E2EInput.press(.tab, in: w)
      ctx.expectEqual(model.newPageMode, .search, "\(name): and round to Search")
      await E2EInput.type("github", in: w)
      await ctx.sleep(0.8)
      ctx.expectEqual(frame(find(NewPageModeToggle.self)), toggle, "\(name): the toggle and the bar's width stay while a search is typed")
      ctx.expect(shown("newPageSearch.nextMode") == nil, "\(name): the ⇥ hint goes")
      ctx.capture(w, "modes-\(name)-7-search-typed")
      // More than fits: the words stop short of the well's end, as far in as they start.
      await E2EInput.type(String(repeating: "/a-long-address", count: 9), in: w)
      await ctx.sleep(0.4)
      let words = frame((w.firstResponder as? NSView)?.superview), well = host.convert(host.cardFrames.field ?? .null, to: nil).insetBy(dx: 4, dy: 4)
      ctx.expect(well.maxX - words.maxX >= 8 && abs((well.maxX - words.maxX) - (words.minX - well.minX)) <= 4,
                 "\(name): a long address ends as far in as it starts", "words \(words) in \(well)")
      ctx.capture(w, "modes-\(name)-8-long")
      for _ in 0..<4 where c.e2eIsCommandBarOpen { await E2EInput.press(.escape, in: w); await ctx.sleep(0.15) }
      system.env.modals.dismiss()
      if inSide, let side = app.currentWorkspace?.secondaryTab?.id.uuidString { await d.e2eCloseTab(id: side) }
      await d.e2eSelectTab(id: pageID)
      await ctx.sleep(0.3)
    }
  }

  override func suites() -> [E2ESuite] {
    [E2ESuite("new-page-looks", explicitOnly: true) { s in
      s.test("modes", timeout: 240, requires: [.shellDriver, .commandDriver, .captures, .foreground]) { ctx in
        try await Self.modes(ctx)
      }
      // In split screen: a pane half the window wide, then in a small window.
      s.test("modes in split screen", timeout: 240, requires: [.shellDriver, .commandDriver, .captures, .foreground]) { ctx in
        try await Self.modes(ctx, inSide: true)
      }
      s.test("modes in a narrow split screen", timeout: 240, requires: [.shellDriver, .commandDriver, .captures, .foreground]) { ctx in
        try await Self.modes(ctx, inSide: true, width: 900)
      }
      s.test("captures", timeout: 1500, requires: [.shellDriver, .commandDriver, .captures, .foreground]) { ctx in
        let (d, w, _) = try await ctx.commandTrackShell()
        let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
        let saved = (scene: NewPageLook.pinnedScene, scheme: app.colorScheme, appearance: NSApp.appearance,
                     reduceMotion: Motion.reduceMotionOverride)
        ctx.onCleanup {
          NewPageLook.pinnedScene = saved.scene
          app.colorScheme = saved.scheme
          NSApp.appearance = saved.appearance
          Motion.reduceMotionOverride = saved.reduceMotion
          system.env.modals.dismiss()
        }
        // One window size for every capture, on the run's Retina screen in a 2x run.
        let retina = await PixelScreen.twoX(ctx)
        let screen = retina ?? w.screen ?? NSScreen.main
        @MainActor func size(width: CGFloat?) async {
          guard let screen else { return }
          let visible = PixelScreen.area(screen)
          let size = NSSize(width: min(width ?? PixelModals.contentSize.width, visible.width - 40),
                            height: min(PixelModals.contentSize.height, visible.height - 40))
          let content = NSRect(x: visible.minX + 20, y: visible.maxY - 20 - size.height, width: size.width, height: size.height)
          let frame = w.frameRect(forContentRect: content)
          for _ in 0..<5 where w.frame != frame {
            w.setFrame(frame, display: true)
            await ctx.sleep(0.5)
          }
        }
        await size(width: nil)
        ctx.log("window content \(Int(w.contentLayoutRect.width))x\(Int(w.contentLayoutRect.height)), backing \(w.backingScaleFactor)x")
        // The fixture: a workspace of the test's own with one page to go back to.
        await c.e2eSeedHistory(count: 120)
        _ = try await ctx.workspace(d, "New Page search", tree: [])
        let pageID = await d.e2eCreateTab(url: try ctx.fixture("/keyboard/typing.html"), workspaceID: d.e2eCurrentWorkspaceID(), parentID: nil, select: true)
        try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, pageID) }
        // The pointer parked off the page's middle (no row under it).
        if let content = w.contentView {
          await E2EInput.move(to: NSPoint(x: content.bounds.maxX - 30, y: content.bounds.maxY - 30), in: w)
        }

        /// Closes whatever bar is open and gives the New Page up, back on the page.
        @MainActor func closeAll() async {
          for _ in 0..<4 where c.e2eIsCommandBarOpen || app.focusedTab?.isNewPage == true {
            await E2EInput.press(.escape, in: w)
            await ctx.sleep(0.15)
          }
          if c.e2eIsCommandBarOpen { system.env.modals.dismiss() }
          await d.e2eSelectTab(id: pageID)
          await ctx.sleep(0.3)
        }

        /// The theme and picture for one set of captures.
        @MainActor func theme(_ appearance: String, _ scene: String) async {
          NewPageLook.pinnedScene = scene
          NSApp.appearance = saved.appearance
          app.colorScheme = .system
          switch appearance {
          case "light": app.colorScheme = .light
          case "dark": app.colorScheme = .dark
          default:
            // Magic, in the Mac's light or dark appearance.
            NSApp.appearance = NSAppearance(named: appearance == "magic-dark" ? .darkAqua : .aqua)
            app.colorScheme = .magic
          }
          await ctx.sleep(0.4)
        }

        /// The New Page search with a session in the window (the focused pane's), and its page.
        @MainActor func pageSearch() -> (host: NewPageSearchHost, page: NewPage?)? {
          func find(_ view: NSView) -> NewPageSearchHost? {
            if let host = view as? NewPageSearchHost, host.search != nil, !host.isHiddenOrHasHiddenAncestor { return host }
            for sub in view.subviews { if let hit = find(sub) { return hit } }
            return nil
          }
          guard let content = w.contentView, let host = find(content) else { return nil }
          return (host, host.superview as? NewPage)
        }

        /// The typing frost is in or out, as `why` says it should be.
        @MainActor func expectFrost(_ on: Bool, _ why: String) async {
          let ok = await ctx.poll(timeout: 2) { pageSearch()?.page?.typingFrostOn == on }
          ctx.expect(ok, "\(why): the typing frost is \(on ? "in" : "out")")
        }

        /// The cards' frames in the window's points: the field card's height, both widths, the overhang each side.
        @MainActor func logCards(_ what: String) {
          guard let host = pageSearch()?.host else { return }
          let frames = host.cardFrames
          func r(_ f: CGRect?) -> String { f.map { "x \($0.minX) w \($0.width) y \($0.minY) h \($0.height)" } ?? "-" }
          var line = "\(what) cards: pane w \(host.bounds.width); field \(r(frames.field)); rows \(r(frames.rows))"
          if let f = frames.field, let rows = frames.rows {
            line += "; overhang left \(f.minX - rows.minX) right \(rows.maxX - f.maxX)"
            ctx.expect(abs((f.minX - rows.minX) - (rows.maxX - f.maxX)) < 0.5, "\(what): the rows reach past the field the same both sides")
            ctx.expect(rows.width >= f.width - 0.5, "\(what): the rows' card never narrower than the field card")
          }
          ctx.log(line)
        }

        /// ⌘T, and the New Page's own search up in this window.
        @MainActor func openNewPage(_ name: String) async -> Bool {
          await E2EInput.press("t", modifiers: .command, in: w)
          let opened = await ctx.poll(timeout: 3) { c.e2eIsCommandBarOpen }
          let embedded = system.env.isEmbeddedNewPageSearch(system.env.modals.modal)
          ctx.expect(opened && embedded, "\(name): ⌘T opens the New Page's own search")
          return opened
        }

        /// The real pointer moved onto `p` (window points), as a person's hover: two steps, since a row takes the highlight
        /// once the pointer has moved (`RestingPointer`).
        @MainActor func hover(_ p: NSPoint) async {
          let s = w.convertPoint(toScreen: p)
          let at = CGPoint(x: s.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - s.y)
          for dy: CGFloat in [-4, 0] {
            E2ERealInput.post(CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState), mouseType: .mouseMoved,
                    mouseCursorPosition: CGPoint(x: at.x, y: at.y + dy), mouseButton: .left))
            await ctx.sleep(0.12)
          }
        }

        /// Types `text` over whatever is in the field.
        @MainActor func type(_ text: String) async {
          await E2EInput.press("a", modifiers: .command, in: w)
          await E2EInput.type(text, in: w)
          _ = await ctx.poll(timeout: 2) { c.e2eCommandBarText == text }
        }

        // `name`: the appearance in the capture's name (the planet's Magic sets are named by the Mac's appearance).
        let sets: [(appearance: String, scene: String, tag: String, name: String)] = [
          ("magic-light", "calm-planet", "planet", "light"), ("magic-dark", "calm-planet", "planet", "dark"),
          ("light", "calm-clouds", "clouds", "light"), ("dark", "calm-clouds", "clouds", "dark"),
          ("light", "calm-dusk", "dusk", "light"), ("dark", "calm-dusk", "dusk", "dark"),
          ("light", "D10-aurora", "D10", "light"), ("dark", "D10-aurora", "D10", "dark"),
        ]
        var missing: [String] = []
        /// Nothing typed: the field alone, no rows' card under it, however many rows wait (history, open pages).
        @MainActor func expectNoRowsCard(_ name: String) {
          let found = pageSearch()
          let rows = found?.host.cardFrames.rows
          ctx.expect(found != nil && rows == nil, "\(name) at rest: no rows' card under the field",
                     found == nil ? "no New Page search found" : rows.map { "rows card \($0)" } ?? "")
        }
        // Modern's ⌘T at rest, with history waiting (no empty rows card under the field). The sets after it run in the
        // mode the run had.
        let savedMode = system.env.settings.settings.shortcutMappingMode
        system.env.setMappingMode(.modern)
        await ctx.sleep(0.3)
        await theme("light", "calm-clouds")
        if await openNewPage("modern") {
          await ctx.sleep(1.2)
          expectNoRowsCard("modern light-clouds")
          ctx.capture(w, "final-rest-modern-light-clouds")
        } else {
          missing.append("modern: no bar")
        }
        await closeAll()
        system.env.setMappingMode(savedMode)
        await ctx.sleep(0.3)
        for set in sets {
          await closeAll()
          await theme(set.appearance, set.scene)
          let name = "\(set.name)-\(set.tag)"
          if !(await openNewPage(name)) { missing.append("\(name): no bar") }
          // The glass's blur settled, the caret's blink aside.
          await ctx.sleep(1.2)
          await expectFrost(false, "\(name) focused, nothing typed")
          ctx.capture(w, "final-rest-\(name)")
          expectNoRowsCard(name)
          for (state, text) in [("typed", "github"), ("answer", "12*7")] {
            await type(text)
            await expectFrost(true, "\(name) \(state)")
            await ctx.sleep(1.0)
            ctx.capture(w, "final-\(state)-\(name)")
            if state == "typed" { logCards("\(name) typed") }
          }
          // The last row highlighted: its drop shadow whole under it.
          if let model = pageSearch()?.host.search?.model {
            await type("sdasda")
            await ctx.sleep(0.8)
            for _ in 0..<12 where model.highlightedIndex < model.flatOptions.count - 1 {
              await E2EInput.press(.downArrow, in: w)
              await ctx.sleep(0.15)
            }
            ctx.expect(model.highlightedIndex == model.flatOptions.count - 1 && model.flatOptions.count > 1,
                       "\(name): the last row is highlighted (\(model.highlightedIndex + 1) of \(model.flatOptions.count))")
            await ctx.sleep(1.0)
            ctx.capture(w, "final-lastrow-\(name)")
            // More rows than shown: the sixth, the last one visible, under the pointer, its drop shadow whole in the band
            // under it.
            var many = false
            for text in ["g", "a", "e"] where !many {
              await type(text)
              await ctx.sleep(0.8)
              many = model.flatOptions.count >= 7
            }
            if many, let host = pageSearch()?.host, let rows = host.cardFrames.rows {
              let sixth = CGPoint(x: rows.midX, y: rows.minY + NewPageSearchLook.Spec.pad + 5 * 45 + 22)
              await hover(host.convert(sixth, to: nil))
              let ok = await ctx.poll(timeout: 2) { model.highlightedIndex == 5 }
              ctx.expect(ok, "\(name): the sixth of \(model.flatOptions.count) rows highlighted under the pointer (\(model.highlightedIndex + 1))")
              await ctx.sleep(0.8)
              ctx.capture(w, "final-capped-\(name)")
              logCards("\(name) capped")
              await hover(NSPoint(x: 24, y: 24))
            } else {
              ctx.expect(false, "\(name): 7 or more rows to cap (\(model.flatOptions.count))")
            }
          }
          // Focus doesn't touch it: the field lets go of the keyboard while typed, then a click on the picture takes it back.
          w.makeFirstResponder(nil)
          await ctx.sleep(0.3)
          await expectFrost(true, "\(name) typed, the field not focused")
          pageSearch()?.host.refocus()
          await ctx.sleep(0.2)
          // Cleared: the picture clear again.
          await E2EInput.press("a", modifiers: .command, in: w)
          await E2EInput.press(.delete, in: w)
          _ = await ctx.poll(timeout: 2) { c.e2eCommandBarText == "" }
          await expectFrost(false, "\(name) cleared")
          guard set.tag == "D10" else { continue }

          // A narrow pane: a New Side Page beside the page, "github" typed in its own search.
          await closeAll()
          system.env.newPageCommand(inSide: true)
          let side = await ctx.poll(timeout: 3) { c.e2eIsCommandBarOpen && pageSearch()?.host.inSide == true }
          ctx.expect(side, "\(name): a New Side Page's own search opens")
          if side {
            await ctx.sleep(1.2)
            await E2EInput.type("github", in: w)
            _ = await ctx.poll(timeout: 2) { c.e2eCommandBarText == "github" }
            await ctx.sleep(1.0)
            ctx.capture(w, "final-typed-\(name)-side")
            logCards("\(name) side typed")
          }
          let sideTab = app.currentWorkspace?.secondaryTab?.id.uuidString
          system.env.modals.dismiss()
          if let sideTab { await d.e2eCloseTab(id: sideTab) }
          await closeAll()

          // A narrow window: the overhang shrinks first, the field keeps its width as long as it can.
          await size(width: 820)
          if await openNewPage("\(name) narrow") {
            await ctx.sleep(1.0)
            await type("github")
            await ctx.sleep(1.0)
            ctx.capture(w, "final-typed-\(name)-narrow")
            logCards("\(name) narrow typed")
          }
          await closeAll()
          await size(width: nil)

          // The window inactive behind a second one: what was typed, the frost and the glass stay.
          if await openNewPage("\(name) inactive") {
            await ctx.sleep(1.0)
            await type("github")
            await ctx.sleep(0.6)
            if let windows = app.services.windows {
              let first = windows.active
              system.env.run(.newWindow, keyboardShortcut: true)
              let opened = await ctx.poll(timeout: 4) { windows.open.count == 2 && windows.active !== first }
              ctx.expect(opened, "\(name): a second window opens in front")
              if opened, let second = windows.active, let w2 = second.window {
                await ctx.sleep(1.0)
                ctx.expect(pageSearch()?.page?.typingFrostOn == true, "\(name) inactive: the typing frost stays in")
                ctx.capture(w, "final-typed-\(name)-inactive")
                w2.close()
                _ = await ctx.poll(timeout: 4) { windows.open.count == 1 }
                w.makeKeyAndOrderFront(nil)
                await ctx.sleep(0.6)
              }
            }
          }
          await closeAll()

          // Reduce Motion: the typing frost comes in as a crossfade, sampled on its way in and captured once in.
          Motion.reduceMotionOverride = true
          if await openNewPage("\(name) Reduce Motion") {
            await ctx.sleep(1.0)
            await E2EInput.type("g", in: w)
            var samples: [Float] = []
            for _ in 0..<4 {
              await ctx.sleep(0.04)
              samples.append(pageSearch()?.page?.e2eTypingFrostOpacity ?? -1)
            }
            ctx.log("\(name) Reduce Motion: the typing frost's opacity every 40 ms \(samples.map { String(format: "%.2f", $0) })")
            await ctx.sleep(0.6)
            await expectFrost(true, "\(name) Reduce Motion typed")
            ctx.expect((pageSearch()?.page?.e2eTypingFrostOpacity ?? 0) > 0.99, "\(name) Reduce Motion: the frost all the way in")
            await type("github")
            await ctx.sleep(0.6)
            ctx.capture(w, "final-typed-\(name)-reducemotion")
          }
          await closeAll()
          Motion.reduceMotionOverride = saved.reduceMotion

          // An incognito workspace: its New Page has its own search too, on the incognito page (no picture); the hat
          // fades out while something is typed.
          if set.name == "light" {
            system.env.run(.createPrivateWorkspace, keyboardShortcut: true)
            _ = await ctx.poll(timeout: 3) { app.currentWorkspace?.isPrivate == true }
            await ctx.sleep(0.6)
            if !c.e2eIsCommandBarOpen {
              await E2EInput.press("t", modifiers: .command, in: w)
              _ = await ctx.poll(timeout: 3) { c.e2eIsCommandBarOpen }
            }
            ctx.expect(app.currentWorkspace?.isPrivate == true && c.e2eIsCommandBarOpen
                         && system.env.isEmbeddedNewPageSearch(system.env.modals.modal) && !system.env.floatingLazySearchShown,
                       "incognito: its New Page has its own search")
            await ctx.sleep(0.8)
            ctx.capture(w, "final-rest-\(name)-incognito")
            let incognito = pageSearch()?.host.superview as? IncognitoNewPage
            ctx.expect(incognito != nil, "incognito: the search is on the incognito page")
            await type("github")
            let faded = await ctx.poll(timeout: 2) { (incognito?.e2eHatOpacity ?? 1) < 0.01 }
            ctx.expect(faded, "incognito typed: the hat faded out")
            ctx.capture(w, "final-typed-\(name)-incognito")
            for _ in 0..<3 where c.e2eIsCommandBarOpen || app.currentWorkspace?.isPrivate == true {
              await E2EInput.press(.escape, in: w)
              await ctx.sleep(0.3)
            }
            await closeAll()
          }
        }
        await closeAll()
        ctx.expect(missing.isEmpty, "⌘T opened the New Page's own search for every capture", missing.joined(separator: " | "))
      }
    }]
  }
}
