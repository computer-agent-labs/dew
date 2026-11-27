#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

private final class Turns { var lines: [String] = []; var places: [String] = []; var last = "" }

/// The find bar sits right under the page's toolbar band and reads as part of it. A page's top is sampled a few seconds
/// after it shows, while the band already has its `theme-color`; the palette has no title-bar colour from that, so a bar
/// on the palette's colours would come out in the frame's look (or the previous page's) until the sample. The
/// palette's state before a sample is set directly, so the test doesn't race the sample. Read from a
/// window capture: the bar's fill, its field and its Done button.
extension UISuites {
  func addFindBarTests(_ s: E2ESuite) {
    s.test("find bar: before the page's top is sampled it has the band's look", requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
      if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let palette = app.palette
      let previousScheme = app.preferences.colorScheme, previousSystem = palette.systemIsDark
      defer {
        palette.systemIsDark = previousSystem
        app.preferences.colorScheme = previousScheme
        app.updatePalette()
      }
      app.preferences.colorScheme = .magic
      app.updatePalette()

      @MainActor func open(_ path: String) async throws -> (tab: BrowserTab, browser: any BrowserHandle) {
        let ids = try await ctx.workspace(d, "Find \(path)", tree: [("t", [])], urls: [try ctx.fixture(path)])
        let tabID = try ctx.unwrap(ids["t"], "tab")
        try await ctx.clickRow(d, w, tabID)
        let browser = try await ctx.readyBrowser(d, w, tabID)
        let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tabID), "tab id")), "tab")
        try await ctx.waitUntil("the band has the page's colour", timeout: 8) { tab.liveState.toolbarAppearance != nil }
        return (tab, browser)
      }

      /// Window coordinates (bottom-left origin); the bar is about 50 pt tall from the page's top, its Done button 60 pt
      /// wide and 10 pt in from the right, the field left of it (and of the arrows, once there's a result). Strips clear
      /// of the labels.
      @MainActor func check(_ name: String, browser: any BrowserHandle, light: Bool) throws {
        let image = try ctx.unwrap(ctx.capture(w, name), "window capture")
        let scale = CGFloat(image.width) / w.frame.width, height = w.frame.height
        let page = browser.view.convert(browser.view.bounds, to: nil)
        let y = page.maxY - 28
        func region(_ x: CGFloat, _ width: CGFloat) -> E2ECapture.Pixel? {
          E2ERegion(image, NSRect(x: x, y: y, width: width, height: 8), windowHeight: height, scale: scale)?.dominant
        }
        let parts = [("bar", region(page.minX + 24, 200)), ("field", region(page.maxX - 190, 20)), ("Done", region(page.maxX - 67, 5))]
        for (part, pixel) in parts {
          let pixel = try ctx.unwrap(pixel, "\(name): \(part) region")
          let lightness = (pixel.r + pixel.g + pixel.b) / 3
          ctx.log("\(name): \(part) \(pixel)")
          ctx.expect(light ? lightness > 190 : lightness < 110, "\(name): the \(part) is \(light ? "light" : "dark"), like the band", pixel.description)
        }
      }

      @MainActor func withBar(_ tab: BrowserTab, _ body: () async throws -> Void) async rethrows {
        tab.liveState.isFinding = true
        defer { tab.liveState.isFinding = false }
        await ctx.sleep(0.6)
        try await body()
      }

      // A dark Mac, a light page.
      palette.systemIsDark = true
      let cream = try await open("/theme/cream.html")
      let creamTheme = PageColors(themeColor: RGBA(r: 1, g: 253 / 255, b: 246 / 255))
      try await withBar(cream.tab) {
        // Fresh from a New Page: no colours held, the title bar follows the Mac.
        palette.apply(page: nil)
        palette.apply(page: creamTheme)
        ctx.expect(palette.titleBarColorScheme == nil, "the palette has no title-bar colour before the sample")
        await ctx.sleep(0.3)
        try check("light page on a dark Mac before the sample", browser: cream.browser, light: true)
        // From a dark page: its colours are held until this page's arrive.
        palette.apply(page: PageColors(sampledTop: RGBA(r: 0.08, g: 0.09, b: 0.11)))
        palette.apply(page: creamTheme)
        ctx.expect(palette.titleBarColorScheme == .dark, "the palette holds the dark page's title bar before the sample")
        await ctx.sleep(0.3)
        try check("light page after a dark one before the sample", browser: cream.browser, light: true)
        app.updatePalette()
        await ctx.sleep(0.3)
        try check("light page on a dark Mac", browser: cream.browser, light: true)
      }

      // A light Mac, a dark page.
      palette.systemIsDark = false
      let night = try await open("/theme/night.html")
      try await withBar(night.tab) {
        palette.apply(page: nil)
        palette.apply(page: PageColors(themeColor: RGBA(r: 20 / 255, g: 22 / 255, b: 28 / 255)))
        await ctx.sleep(0.3)
        try check("dark page on a light Mac before the sample", browser: night.browser, light: false)
        app.updatePalette()
        await ctx.sleep(0.3)
        try check("dark page on a light Mac", browser: night.browser, light: false)
      }
    }

    // The bug this guards: ⌘F brought the bar in in two movements, the field jumping. The field is right-aligned
    // with Done, and ‹ › came in between them only once the bar's search answered (⌘F opens on the Find pasteboard's
    // words or the page's last search), so the field moved left by their width a few frames after the bar showed; Done
    // took them away as the bar left, and the field moved right. The field's place against Done is read at every
    // run-loop turn from ⌘F until the count is in, through a second ⌘F, and through Done until the bar is gone: one
    // place throughout. With window captures (`--in-process-gpu`) the bar's top is kept as a frame strip for review.
    s.test("find bar: ⌘F, a second ⌘F and Done move the bar as one piece: the field keeps its place in it", timeout: 60,
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let ids = try await ctx.workspace(d, "Find motion", tree: [("t", [])], urls: [try ctx.fixture("/find/words.html")])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      let browser = try await ctx.readyBrowser(d, w, tabID)
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tabID), "tab id")), "tab")
      let live = tab.liveState
      ctx.onCleanup {
        live.isFinding = false
        live.findQuery = ""
      }
      let id = tab.id.uuidString
      @MainActor func field() -> NSRect? { E2EViewFrames.frame("findBar.field.\(id)", in: w) }
      @MainActor func done() -> NSRect? { E2EViewFrames.frame("findBar.done.\(id)", in: w) }
      let captures = E2ECapture.isAvailable && ctx.runner.options.inProcessGPU
      let content = try ctx.unwrap(w.contentView, "content view")
      let page = browser.view.convert(browser.view.bounds, to: nil)
      // The pane's top: the band and the bar under it.
      let strip = NSRect(x: page.minX, y: content.bounds.height - 150, width: page.width, height: 150)

      /// The field's place against Done (its gap to Done, its width, its middle's height from Done's) at every run-loop
      /// turn while `action`'s motion runs, logged where it changes.
      @MainActor func measure(_ what: String, seconds: TimeInterval, until settled: @escaping @MainActor () -> Bool,
                              _ action: () -> Void) async throws {
        let turns = Turns()
        let t0 = ProcessInfo.processInfo.systemUptime
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.allActivities.rawValue, true, 0) { _, _ in
          MainActor.assumeIsolated {
            let f = field(), dn = done()
            let line = String(format: "field %@ | Done %@", f.map { String(format: "%.1f…%.1f y %.1f", $0.minX, $0.maxX, $0.minY) } ?? "-",
                              dn.map { String(format: "%.1f…%.1f y %.1f", $0.minX, $0.maxX, $0.minY) } ?? "-")
            guard line != turns.last else { return }
            turns.last = line
            turns.lines.append(String(format: "%6.1fms ", (ProcessInfo.processInfo.systemUptime - t0) * 1000) + line)
            if let f, let dn {
              let place = String(format: "gap %.1f, width %.1f, dy %.1f", dn.minX - f.maxX, f.width, f.midY - dn.midY)
              if turns.places.last != place { turns.places.append(place) }
            }
          }
        }
        let sampler = captures ? E2EScreenSampler(window: w, rect: strip, keepsImages: true) : nil
        await ctx.sleep(0.1)
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        action()
        try await ctx.waitUntil("\(what): settled", timeout: 5) { settled() }
        let left = seconds - (ProcessInfo.processInfo.systemUptime - t0)
        if left > 0 { await ctx.sleep(left) }
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
        let samples = sampler?.stop() ?? []
        ctx.attach(Data(turns.lines.joined(separator: "\n").utf8), name: "\(what)-turns.txt", allowedWhenPrivate: true)
        var kept = 0
        for sample in samples {
          guard let image = sample.image, kept < 40, let png = E2ECapture.pngData(image) else { continue }
          kept += 1
          ctx.attach(png, name: String(format: "%@-%02d-%.0fms.png", what, kept, (sample.time - t0) * 1000))
        }
        ctx.log("\(what): \(turns.lines.count) changes, \(samples.count) frames; the field's places against Done: \(turns.places)")
        ctx.expect(!turns.places.isEmpty, "\(what): the field and Done were seen")
        ctx.expect(turns.places.count <= 1, "\(what): the field keeps one place in the bar", turns.places.joined(separator: " → "))
      }

      let previousScheme = app.preferences.colorScheme
      defer {
        app.preferences.colorScheme = previousScheme
        app.updatePalette()
      }
      for scheme in [ColorSchemeSetting.light, .dark] {
        app.preferences.colorScheme = scheme
        app.updatePalette()
        await ctx.sleep(0.5)
        // ⌘F (Edit › Find…) on the page's last search: the bar comes in and searches it.
        live.findQuery = "lantern"
        try await measure("\(scheme)-open", seconds: 1.0, until: { live.findResult?.isFinal == true && live.findResult?.matchCount == 3 }) {
          delegate.findInPage(nil)
        }
        // ⌘F again with the bar open: the keys back to the field, nothing moves.
        try await measure("\(scheme)-again", seconds: 0.6, until: { true }) { delegate.findInPage(nil) }
        // Done (Esc does the same): the bar leaves with the field in its place.
        let doneFrame = try ctx.unwrap(done(), "Done")
        try await measure("\(scheme)-done", seconds: 0.8, until: { !live.isFinding && done() == nil }) {
          Task { await E2EInput.click(at: NSPoint(x: doneFrame.midX, y: doneFrame.midY), in: w) }
        }
      }
    }

    // ⌘F with a query already in the field (the Find pasteboard's, or the page's last search) showed it and searched
    // nothing, so Return did nothing; Done left the count, which showed again, stale, on the next ⌘F.
    s.test("find bar: opened with a query it searches at once; Done ends the search and its count", requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ids = try await ctx.workspace(d, "Find words", tree: [("t", [])], urls: [try ctx.fixture("/find/words.html")])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      _ = try await ctx.readyBrowser(d, w, tabID)
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tabID), "tab id")), "tab")
      let live = tab.liveState
      ctx.onCleanup {
        live.isFinding = false
        live.findQuery = ""
      }
      @MainActor func done() -> NSRect? { E2EViewFrames.frame("findBar.done.\(tab.id.uuidString)", in: w) }

      // As ⌘F does with a query in the field.
      live.findQuery = "lantern"
      live.isFinding = true
      try await ctx.waitUntil("the bar searched its query as it opened", timeout: 5) {
        live.findResult?.isFinal == true && live.findResult?.matchCount == 3 && done() != nil
      }
      ctx.expect(FindInPageCopy.matchLabel(for: live.findResult) == "1 of 3 matches", "the count", "\(String(describing: live.findResult))")

      let doneFrame = try ctx.unwrap(done(), "Done")
      await E2EInput.click(at: NSPoint(x: doneFrame.midX, y: doneFrame.midY), in: w)
      try await ctx.waitUntil("Done closed the bar and its count", timeout: 3) { !live.isFinding && done() == nil }
      ctx.expect(live.findResult == nil, "no count kept for the next ⌘F")
      await ctx.sleep(0.5)
      ctx.expect(live.findResult == nil, "nothing searched after Done")

      // Opened again: the page's last search, searched again.
      live.isFinding = true
      try await ctx.waitUntil("opened again, the query is searched again", timeout: 5) {
        live.findResult?.isFinal == true && live.findResult?.matchCount == 3
      }
    }

    // Return in the field did nothing (found on Steam's account preferences, any page did it): ending the field's
    // editing set its text again, which started the debounced search from the top, so Return searched again (left
    // unanswered for the same text) instead of stepping. The count is the page's: the match it names is the one shown.
    s.test("find bar: Return and › step to the next match, ⇧Return to the previous; the page shows the match counted", timeout: 60,
           requires: [.shellDriver, .fixtures, .realEngine, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ids = try await ctx.workspace(d, "Find steps", tree: [("t", [])], urls: [try ctx.fixture("/find/far.html")])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      let browser = try await ctx.readyBrowser(d, w, tabID)
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tabID), "tab id")), "tab")
      let live = tab.liveState
      // The bar opens on the Find pasteboard's words: none, so the field holds only what's typed.
      let pasteboard = NSPasteboard(name: .find), saved = pasteboard.string(forType: .string)
      ctx.onCleanup {
        live.isFinding = false
        live.findQuery = ""
        pasteboard.clearContents()
        if let saved { pasteboard.setString(saved, forType: .string) }
      }
      pasteboard.clearContents()
      live.findQuery = ""
      browser.focusContent()
      await E2EInput.press("f", modifiers: .command, in: w)
      try await ctx.waitUntil("the bar opened", timeout: 3) { live.isFinding }
      await ctx.sleep(0.3)
      await E2EInput.type("beacon", in: w)

      @MainActor func on(_ ordinal: Int, _ what: String, shot: String) async throws {
        try await ctx.waitUntil("\(what): \(ordinal) of 3", timeout: 3) {
          live.findResult?.isFinal == true && live.findResult?.matchCount == 3 && live.findResult?.activeMatchOrdinal == ordinal
        }
        let shown = await ctx.poll(timeout: 3, interval: 0.1) {
          (try? await ctx.js(browser, "(r => r.top >= 0 && r.bottom <= innerHeight)(document.getElementById('m\(ordinal)').getBoundingClientRect())").bool) == true
        }
        ctx.expect(shown, "\(what): the page shows match \(ordinal)")
        _ = ctx.capture(w, "find-bar-\(shot)")
      }
      try await on(1, "typed", shot: "typed")
      await E2EInput.press(.returnKey, in: w)
      try await on(2, "Return", shot: "return")
      await E2EInput.press(.returnKey, in: w)
      try await on(3, "Return again", shot: "return-again")
      await E2EInput.press(.returnKey, modifiers: .shift, in: w)
      try await on(2, "⇧Return", shot: "shift-return")
      let next = try ctx.unwrap(E2EViewFrames.frame("findBar.next.\(tab.id.uuidString)", in: w), "the › button")
      await E2EInput.click(at: NSPoint(x: next.midX, y: next.midY), in: w)
      try await on(3, "›", shot: "next-button")
    }

    s.test("find bar: ⇧⌘G with the bar closed goes to the previous match, the last", requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let ids = try await ctx.workspace(d, "Find previous", tree: [("t", [])], urls: [try ctx.fixture("/find/words.html")])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      _ = try await ctx.readyBrowser(d, w, tabID)
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tabID), "tab id")), "tab")
      let live = tab.liveState
      ctx.onCleanup {
        live.isFinding = false
        live.findQuery = ""
      }
      @MainActor func done() -> NSRect? { E2EViewFrames.frame("findBar.done.\(tab.id.uuidString)", in: w) }

      live.findQuery = "lantern"
      live.isFinding = true
      try await ctx.waitUntil("the bar searched", timeout: 5) { live.findResult?.isFinal == true && live.findResult?.matchCount == 3 && done() != nil }
      let doneFrame = try ctx.unwrap(done(), "Done")
      await E2EInput.click(at: NSPoint(x: doneFrame.midX, y: doneFrame.midY), in: w)
      try await ctx.waitUntil("Done closed the bar", timeout: 3) { !live.isFinding && done() == nil }

      // Edit › Find › Find Previous (⇧⌘G): the bar opens on the match before the first, the last.
      delegate.findPrevious(nil)
      let onLast = await ctx.poll(timeout: 5) {
        live.isFinding && live.findResult?.isFinal == true && live.findResult?.activeMatchOrdinal == 3
      }
      try ctx.require(onLast, "the bar opened on the last match", "open \(live.isFinding), \(String(describing: live.findResult))")
      await ctx.sleep(0.5)
      ctx.expect(FindInPageCopy.matchLabel(for: live.findResult) == "3 of 3 matches", "no search from the top over the step",
                 "\(String(describing: live.findResult))")
    }

    s.test("find bar: switching between two pages with their bars open leaves the keys in the page", timeout: 60,
           requires: [.shellDriver, .fixtures, .realEngine, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let words = try ctx.fixture("/find/words.html")
      let ids = try await ctx.workspace(d, "Find two pages", tree: [("a", []), ("b", [])], urls: [words, words])
      let aID = try ctx.unwrap(ids["a"], "a"), bID = try ctx.unwrap(ids["b"], "b")
      @MainActor func tab(_ id: String) throws -> BrowserTab {
        try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: id), "tab id")), "tab")
      }
      let a = try tab(aID), b = try tab(bID)
      ctx.onCleanup {
        for t in [a, b] { t.liveState.isFinding = false; t.liveState.findQuery = "" }
      }
      @MainActor func fieldHasKeys() -> Bool { (w.firstResponder as? NSTextView)?.isFieldEditor == true }

      // Each page's bar opened with ⌘F, A's twice: their ⌘F counts differ.
      try await ctx.clickRow(d, w, aID)
      _ = try await ctx.readyBrowser(d, w, aID)
      a.liveState.findQuery = "lantern"
      app.startFind(a.id)
      app.startFind(a.id)
      try await ctx.clickRow(d, w, bID)
      _ = try await ctx.readyBrowser(d, w, bID)
      b.liveState.findQuery = "second"
      app.startFind(b.id)
      try await ctx.waitUntil("B's bar searched", timeout: 5) { b.liveState.findResult?.isFinal == true }

      try await ctx.clickRow(d, w, aID)
      let browserA = try await ctx.readyBrowser(d, w, aID)
      browserA.focusContent()
      try await ctx.waitUntil("A's page has the keys", timeout: 3) { !fieldHasKeys() }

      try await ctx.clickRow(d, w, bID)
      _ = try await ctx.readyBrowser(d, w, bID)
      await ctx.sleep(0.5)
      ctx.expect(!fieldHasKeys(), "B's find field didn't take the keys",
                 w.firstResponder.map { String(describing: type(of: $0)) } ?? "none")
    }

    // ⌘W with the find field typing (⌘W didn't work there): the field is typed in like
    // the page's own, so Dew's ⌘ shortcuts it doesn't use still run, under both mappings (Modern's ⌘W runs as one a
    // page's field passes on, Traditional's before the field, as Chrome's). ⌘A stays the field's. The page's bar goes
    // with the page, and the next page's bar isn't open. Real keys into the field: the app in front.
    s.test("find bar: ⌘W from its field is done with the page, under both mappings; ⌘A selects the field's text", timeout: 60,
           requires: [.shellDriver, .fixtures, .realEngine, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let words = try ctx.fixture("/find/words.html")
      let ids = try await ctx.workspace(d, "Find then done", tree: [("a", []), ("b", []), ("c", [])], urls: [words, words, words])
      @MainActor func tab(_ key: String) throws -> BrowserTab {
        try ctx.unwrap(UUID(uuidString: ids[key]).flatMap { app.library.tab(withID: $0) }, "tab \(key)")
      }
      let a = try tab("a"), b = try tab("b"), c = try tab("c")
      let mode = system.env.shortcuts.mappingMode
      let pasteboard = NSPasteboard(name: .find), saved = pasteboard.string(forType: .string)
      ctx.onCleanup {
        system.env.setMappingMode(mode)
        for t in [a, b, c] { t.liveState.isFinding = false; t.liveState.findQuery = "" }
        pasteboard.clearContents()
        if let saved { pasteboard.setString(saved, forType: .string) }
      }
      pasteboard.clearContents()
      @MainActor func fieldEditor() -> NSTextView? { (w.firstResponder as? NSTextView).flatMap { $0.isFieldEditor ? $0 : nil } }

      /// `page`'s bar opened with ⌘F from its page, "lantern" typed in its field, then ⌘W there.
      @MainActor func doneFromField(_ page: BrowserTab, _ key: String, mapping: ShortcutMappingMode) async throws {
        system.env.setMappingMode(mapping)
        try await ctx.clickRow(d, w, try ctx.unwrap(ids[key], key))
        let browser = try await ctx.readyBrowser(d, w, try ctx.unwrap(ids[key], key))
        page.liveState.findQuery = ""
        pasteboard.clearContents()  // the bar opens on its words: an empty field
        browser.focusContent()
        try await ctx.waitUntil("\(key): its page has the keys", timeout: 3) { system.resolver.snapshot(for: w).isWebContent }
        await E2EInput.press("f", modifiers: .command, in: w)
        try await ctx.waitUntil("\(key): ⌘F opened the bar, its field typing", timeout: 3) { page.liveState.isFinding && fieldEditor() != nil }
        await ctx.sleep(0.3)
        await E2EInput.type("lantern", in: w)
        try await ctx.waitUntil("\(key): found", timeout: 4) { page.liveState.findResult?.isFinal == true }
        _ = ctx.capture(w, "find-bar-cmd-w-\(mapping.rawValue)-before")
        await E2EInput.press("w", modifiers: .command, in: w)
        await ctx.sleep(0.6)
        _ = ctx.capture(w, "find-bar-cmd-w-\(mapping.rawValue)-after")
        try await ctx.waitUntil("\(mapping): ⌘W in the field was done with \(key)", timeout: 3) { page.liveState.pendingDeletion }
        try await ctx.waitUntil("\(mapping): its bar went with it", timeout: 3) {
          !page.liveState.isFinding && E2EViewFrames.frame("findBar.done.\(page.id.uuidString)", in: w) == nil
        }
        ctx.expect(E2EViewFrames.frame("findBar", in: w) == nil, "\(mapping): no find bar over the next page")
      }

      // ⌘A in the field selects its text (the Edit menu's), and leaves the page alone.
      try await ctx.clickRow(d, w, try ctx.unwrap(ids["a"], "a"))
      let browserA = try await ctx.readyBrowser(d, w, try ctx.unwrap(ids["a"], "a"))
      browserA.focusContent()
      try await ctx.waitUntil("a: its page has the keys", timeout: 3) { system.resolver.snapshot(for: w).isWebContent }
      await E2EInput.press("f", modifiers: .command, in: w)
      try await ctx.waitUntil("⌘F opened a's bar, its field typing", timeout: 3) { a.liveState.isFinding && fieldEditor() != nil }
      await ctx.sleep(0.3)
      await E2EInput.type("lantern", in: w)
      await E2EInput.press("a", modifiers: .command, in: w)
      try await ctx.waitUntil("⌘A selected the field's text", timeout: 2) { fieldEditor()?.selectedRange().length == 7 }
      ctx.expect(!a.liveState.pendingDeletion && a.liveState.isFinding, "⌘A left the page and its bar alone")
      a.liveState.isFinding = false

      try await doneFromField(a, "a", mapping: .modern)

      // ⌘Z in the next page's find field undoes its typing, and with none left does nothing: never Dew's undo, which
      // would bring back the page ⌘W was done with.
      try await ctx.clickRow(d, w, try ctx.unwrap(ids["b"], "b"))
      let browserB = try await ctx.readyBrowser(d, w, try ctx.unwrap(ids["b"], "b"))
      b.liveState.findQuery = ""
      pasteboard.clearContents()
      browserB.focusContent()
      try await ctx.waitUntil("b: its page has the keys", timeout: 3) { system.resolver.snapshot(for: w).isWebContent }
      await E2EInput.press("f", modifiers: .command, in: w)
      try await ctx.waitUntil("⌘F opened b's bar, its field typing", timeout: 3) { b.liveState.isFinding && fieldEditor() != nil }
      await ctx.sleep(0.3)
      await E2EInput.type("lantern", in: w)
      try await ctx.waitUntil("typed", timeout: 2) { fieldEditor()?.string == "lantern" }
      await E2EInput.press("z", modifiers: .command, in: w)
      try await ctx.waitUntil("⌘Z undid the field's typing", timeout: 2) { fieldEditor()?.string != "lantern" }
      await E2EInput.press("z", modifiers: .command, in: w)
      await E2EInput.press("z", modifiers: .command, in: w)
      await ctx.sleep(0.5)
      ctx.expect(b.workspace?.tabs.contains { $0 === a } != true, "⌘Z left the page ⌘W was done with closed")
      ctx.expect(b.liveState.isFinding && fieldEditor() != nil, "b's bar and field stay")
      b.liveState.isFinding = false

      try await doneFromField(b, "b", mapping: .traditional)
      ctx.expect(!c.liveState.pendingDeletion, "the page after them is still there")
    }

    // Split view: the side page's find field acts on the side page, as the side page's own field does. ⌘W from it is
    // done with the side page, not the main one (the find field had no pane: Dew's commands took the main page).
    s.test("find bar: ⌘W from a side page's find field is done with the side page", timeout: 60,
           requires: [.shellDriver, .fixtures, .realEngine, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let panel = app.rightPanel
      let (wasType, wasShowing) = (panel.sideViewType, panel.showing)
      let words = try ctx.fixture("/find/words.html")
      let ids = try await ctx.workspace(d, "Find side page", tree: [("main", [])], urls: [words])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ids.ws }, "workspace")
      await d.e2eSelectWorkspace(id: ids.ws)
      let mainID = ids["main"]
      let main = try ctx.unwrap(UUID(uuidString: mainID).flatMap { app.library.tab(withID: $0) }, "main page")
      _ = try await ctx.readyBrowser(d, w, mainID)
      let side = try ctx.unwrap(app.actions.createTab(in: workspace, url: words, switchToTab: true, displayInSideView: true), "side page")
      let mode = system.env.shortcuts.mappingMode
      let pasteboard = NSPasteboard(name: .find), saved = pasteboard.string(forType: .string)
      ctx.onCleanup {
        system.env.setMappingMode(mode)
        for t in [main, side] { t.liveState.isFinding = false; t.liveState.findQuery = "" }
        workspace.liveState.focusedOn = .primary
        if panel.showing { app.toggleSplitScreen() }
        panel.sideViewType = wasType
        if wasShowing { panel.showing = true }
        pasteboard.clearContents()
        if let saved { pasteboard.setString(saved, forType: .string) }
      }
      system.env.setMappingMode(.modern)
      pasteboard.clearContents()
      try await ctx.waitUntil("the split screen shows the side page", timeout: 10) {
        panel.showing && d.e2eBrowser(tabID: side.id.uuidString)?.view.window === w
      }
      let sideBrowser = try ctx.unwrap(d.e2eBrowser(tabID: side.id.uuidString), "the side page's browser")
      try await ctx.waitUntil("the side page loaded", timeout: 20) { !sideBrowser.state.isLoading && sideBrowser.state.url != nil }
      try await ctx.waitForJS(sideBrowser, "window.__ready === true", timeout: 20)
      sideBrowser.focusContent()
      try await ctx.waitUntil("the side page has the keys", timeout: 3) { system.resolver.snapshot(for: w).responder == .webContent(.secondary) }
      await E2EInput.press("f", modifiers: .command, in: w)
      try await ctx.waitUntil("⌘F opened the side page's bar, its field typing", timeout: 3) {
        side.liveState.isFinding && system.resolver.snapshot(for: w).responder == .findField
      }
      ctx.expect(!main.liveState.isFinding, "not the main page's bar")
      await ctx.sleep(0.3)
      await E2EInput.type("lantern", in: w)
      try await ctx.waitUntil("found on the side page", timeout: 4) { side.liveState.findResult?.isFinal == true }
      ctx.expectEqual(app.focusedArea, .secondary, "the find field's pane is the side page's")
      _ = ctx.capture(w, "find-bar-side-cmd-w-before")
      await E2EInput.press("w", modifiers: .command, in: w)
      try await ctx.waitUntil("⌘W was done with the side page", timeout: 3) { side.liveState.pendingDeletion }
      _ = ctx.capture(w, "find-bar-side-cmd-w-after")
      ctx.expect(!main.liveState.pendingDeletion, "the main page is still there")
      ctx.expect(!side.liveState.isFinding, "the side page's bar went with it")
    }
  }
}
