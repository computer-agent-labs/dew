#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// History (⌘Y): the clock, no ⌥ Replace, "Search history", rows with the site and the time, Remove (⌥⌘⌫, or ⌘⌫
/// with nothing typed before the caret; the picked rows, "Remove all N results") with Undo, and Esc letting the picks
/// go before it closes History. Captures in light and dark.
extension UISuites {
  func addHistoryTests(_ s: E2ESuite) {
    s.test("history: the clock, Split Screen only, rows with the site; ⌘⌫ / ⌥⌘⌫, picks and Remove all, each with Undo",
           timeout: 90, requires: [.shellDriver, .foreground, .commandDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let previousScheme = app.preferences.colorScheme
      defer { app.colorScheme = previousScheme }

      // Three pages of our own, the newest first, so the search below finds exactly them.
      let tag = "history-e2e-\(Int(Date().timeIntervalSince1970))"
      let urls = ["one", "two", "three"].map { URL(string: "https://\(tag).example/\($0)?from=dew")! }
      for (i, url) in urls.enumerated().reversed() {
        try await app.history.recordVisit(.init(url: url, title: "History E2E page \(i + 1)", visitTime: Date().addingTimeInterval(-Double(i))))
      }
      // Two look-alike pages (same title and site, two addresses): one row.
      let twin = "twins-\(Int(Date().timeIntervalSince1970))"
      let twins = ["a", "b"].map { URL(string: "https://\(twin).example/\($0)")! }
      for (i, url) in twins.enumerated() {
        try await app.history.recordVisit(.init(url: url, title: "History E2E twin", visitTime: Date().addingTimeInterval(-10 - Double(i))))
      }
      await app.historyIndex.reload(from: app.history)

      @MainActor func open() async throws -> LazySearchModel {
        env.modals.present(.lazySearch(LazySearchRequest(filter: .history)))
        try await ctx.waitUntil("History open", timeout: 3) { app.commandSystem?.currentLazySearchModel?.filter == .history }
        try await ctx.waitUntil("the field has the keys", timeout: 3) { w.firstResponder is NSTextView }
        return try ctx.unwrap(app.commandSystem?.currentLazySearchModel, "History's model")
      }
      @MainActor func titles(_ model: LazySearchModel) -> [String] { model.flatOptions.map(\.title) }
      @MainActor func inHistory(_ url: URL) async -> Bool { (try? await app.history.item(for: url)) != nil }

      // 1. How it opens, on the real profile's history: light, then dark.
      app.colorScheme = .light
      var model = try await open()
      ctx.expectEqual(model.headerIcon, .symbol("clock"), "History's clock in the header, not the magnifying glass")
      ctx.expectEqual(model.modifierChips, [.side], "⇧ Split Screen only: no ⌥ Replace")
      ctx.expectEqual(model.placeholder, "Search history", "placeholder")
      ctx.expectEqual(model.verb(for: model.selectedOption), "Open", "verb")
      ctx.expectEqual(model.sections.first?.title, "Today", "day header")
      ctx.expectEqual(model.flatOptions.first?.style, .history, "History rows")
      await ctx.sleep(0.5)
      ctx.capture(w, "history-open-light")
      model.highlightedIndex = 2
      await ctx.sleep(0.3)
      ctx.capture(w, "history-row-light")
      env.modals.dismiss()
      app.colorScheme = .dark
      model = try await open()
      await ctx.sleep(0.5)
      ctx.capture(w, "history-open-dark")
      model.highlightedIndex = 2
      await ctx.sleep(0.3)
      ctx.capture(w, "history-row-dark")

      // As if typed: the caret at the end (or at `caret`), nothing selected. Set from the model, the field takes the text
      // all selected (a text field's new value while it edits), and ⌘⌫ with text selected deletes it, as in any field.
      @MainActor func search(_ text: String, in model: LazySearchModel, caret: Int? = nil) async {
        model.searchText = text
        _ = await ctx.poll(timeout: 2) { CommandBarFieldRegistry.field?.stringValue == text }
        guard let editor = CommandBarFieldRegistry.field?.currentEditor() else { return }
        editor.selectedRange = NSRange(location: caret ?? (text as NSString).length, length: 0)
      }

      // 2. With the search typed, ⌘⌫ is the field's: the line goes, the page stays.
      await search(tag, in: model)
      try await ctx.waitUntil("the search finds our three pages", timeout: 3) { model.flatOptions.count == 3 }
      model.highlightedIndex = 1
      await E2EInput.press(.delete, modifiers: .command, in: w)
      try? await ctx.waitUntil("⌘⌫ after typed text: the line is gone", timeout: 3) { model.searchText.isEmpty }
      ctx.expectEqual(model.searchText, "", "⌘⌫ after typed text: the line is gone")
      let stays = await inHistory(urls[1])
      try ctx.require(stays, "⌘⌫ after typed text: the highlighted page stays in history")

      // The caret at the start of the search: ⌘⌫ removes the highlighted page at once; the toast's Undo brings it back,
      // in the list too.
      await search(tag, in: model, caret: 0)
      try await ctx.waitUntil("the search finds our three pages, by address", timeout: 3) { model.flatOptions.count == 3 }
      ctx.expectEqual(model.flatOptions.first?.subtitle, "\(tag).example", "the site after the title")
      ctx.expectEqual(model.historyResultURLs.count, 3, "Remove all 3 results")
      await ctx.sleep(0.3)
      ctx.capture(w, "history-search-dark")
      model.highlightedIndex = 1
      await E2EInput.press(.delete, modifiers: .command, in: w)
      try await ctx.waitUntil("⌘⌫: the page leaves the list", timeout: 3) { titles(model) == ["History E2E page 1", "History E2E page 3"] }
      try await ctx.waitUntil("⌘⌫: and history", timeout: 3) { !(await inHistory(urls[1])) }
      ctx.expectEqual(model.searchText, tag, "⌘⌫ at the start doesn't delete the typed text")
      try await ctx.waitUntil("the Undo toast", timeout: 3) { app.toasts.toasts.contains { $0.title == "Removed from history" } }
      let toast = try ctx.unwrap(app.toasts.toasts.first { $0.title == "Removed from history" }, "the Undo toast")
      ctx.expectEqual(toast.text, "History E2E page 2", "the toast names the page")
      ctx.expectEqual(toast.action?.title, "Undo", "Undo on the toast")
      await ctx.sleep(0.3)
      ctx.capture(w, "history-removed-toast-dark")
      app.toasts.performAction(id: toast.id)
      try await ctx.waitUntil("Undo: back in history", timeout: 3) { await inHistory(urls[1]) }
      try await ctx.waitUntil("Undo: back in the open list", timeout: 3) { model.flatOptions.count == 3 }

      // 3. Picks: the box picks, ⇧-click adds the range, Esc lets them go before it closes History.
      model.toggleHistoryPick(urls[0])
      ctx.expect(model.isPickingHistory, "the box picks the page")
      ctx.expectEqual(model.modifierChips, [], "the header shows the picks instead of Split Screen")
      model.toggleHistoryPick(urls[2])
      await ctx.sleep(0.3)
      ctx.capture(w, "history-picking-dark")
      // Remove's key and its tip, the pointer over it: ⌥⌘⌫ (⌘⌫ deletes the typed search).
      if let remove = E2EViewFrames.frame("lazySearch.historyRemovePicked", in: w) {
        await E2EInput.hover(to: NSPoint(x: remove.midX, y: remove.midY), in: w)
        await ctx.sleep(1.5)
        ctx.capture(w, "history-pick-remove-hint-dark")
        await E2EInput.hover(to: NSPoint(x: remove.midX, y: remove.minY - 120), in: w)
      } else {
        ctx.expect(false, "the pick bar's Remove")
      }
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("Esc: the picks go", timeout: 2) { !model.isPickingHistory }
      ctx.expect(env.modals.modal?.isLazySearch == true, "the first Esc leaves History open")

      // 4. Picked pages go together with ⌥⌘⌫, the search typed; one Undo brings both back.
      model.toggleHistoryPick(urls[0])
      model.toggleHistoryPick(urls[2])
      await E2EInput.press(.delete, modifiers: [.command, .option], in: w)
      try await ctx.waitUntil("⌥⌘⌫ with picks: both leave the list", timeout: 3) { titles(model) == ["History E2E page 2"] }
      ctx.expectEqual(model.searchText, tag, "⌥⌘⌫ keeps the typed text")
      try await ctx.waitUntil("their toast", timeout: 3) { app.toasts.toasts.contains { $0.title == "Removed 2 pages from history" } }
      let both = try ctx.unwrap(app.toasts.toasts.first { $0.title == "Removed 2 pages from history" }, "their toast")
      app.toasts.performAction(id: both.id)
      try await ctx.waitUntil("Undo: both back", timeout: 3) { model.flatOptions.count == 3 }

      // 5. Remove all results: every page the search finds.
      app.colorScheme = .light
      await ctx.sleep(0.4)
      ctx.capture(w, "history-search-light")
      model.removeAllHistoryResults()
      // With no history rows left, Hindsight's "Search page text" row can show (its Set up while it's off).
      try await ctx.waitUntil("Remove all: no history rows left", timeout: 3) { !model.flatOptions.contains { $0.style == .history } }
      try await ctx.waitUntil("Remove all: none left in history", timeout: 3) {
        for url in urls { if await inHistory(url) { return false } }
        return true
      }

      // 6. Look-alikes share a row, and removing it removes both addresses.
      await search(twin, in: model)
      try await ctx.waitUntil("the twins show as one row", timeout: 3) { titles(model) == ["History E2E twin"] }
      ctx.expectEqual(model.historyResultCount, 1, "Remove all counts rows: 1 result")
      await E2EInput.press(.delete, modifiers: [.command, .option], in: w)
      try await ctx.waitUntil("⌥⌘⌫ on the row: both addresses leave history", timeout: 3) {
        let first = await inHistory(twins[0]), second = await inHistory(twins[1])
        return !first && !second
      }
      ctx.expect(app.toasts.toasts.contains { $0.title == "Removed from history" }, "the toast counts one page")

      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("Esc with nothing picked closes History", timeout: 2) { env.modals.modal == nil }
    }

    // Full-size frames of the close-up and of Undo, with their times, for clips.
    s.test("history clip: a removed row slides out to the right, then the rows under it close up; Undo reverses it",
           timeout: 60, requires: [.shellDriver, .foreground, .commandDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let previousScheme = app.preferences.colorScheme
      defer { app.colorScheme = previousScheme }
      app.colorScheme = .light
      let tag = "history-clip-\(Int(Date().timeIntervalSince1970))"
      for (i, name) in ["one", "two", "three"].enumerated().reversed() {
        try await app.history.recordVisit(.init(url: URL(string: "https://\(tag).example/\(name)")!, title: "History clip page \(i + 1)",
                                                visitTime: Date().addingTimeInterval(-Double(i))))
      }
      await app.historyIndex.reload(from: app.history)
      env.modals.present(.lazySearch(LazySearchRequest(filter: .history)))
      try await ctx.waitUntil("History open", timeout: 3) { app.commandSystem?.currentLazySearchModel?.filter == .history }
      try await ctx.waitUntil("the field has the keys", timeout: 3) { w.firstResponder is NSTextView }
      let model = try ctx.unwrap(app.commandSystem?.currentLazySearchModel, "History's model")
      let row = try ctx.unwrap(model.flatOptions.firstIndex { $0.title == "History clip page 2" }, "the page to remove")
      model.highlightedIndex = row
      await ctx.sleep(0.8)

      @MainActor func keep(_ frames: [HistoryClipFrame], _ name: String) {
        for (i, frame) in frames.enumerated() {
          guard let png = WindowServerCapture.pngData(frame.image) else { continue }
          ctx.attach(png, name: String(format: "%@-%03d-%04dms.png", name, i, frame.ms), allowedWhenPrivate: E2EPrivacy.keepsCaptures)
        }
        ctx.log("\(name): \(frames.count) frames over \(frames.last?.ms ?? 0) ms")
      }

      // The app's own frame pacing first, with nothing recording (a recording competes for the window server): a
      // display link's intervals over each animation (slide 0.3 s, then the gap 0.3 s; Undo the same, reversed).
      let view = try ctx.unwrap(w.contentView, "the window's view")
      @MainActor func paced(_ name: String, _ act: () async -> Void) async {
        let timer = E2EFrameTimer()
        timer.start(on: view)
        await act()
        await ctx.sleep(1.0)
        timer.stop()
        timer.record(into: ctx, prefix: name)
        let s = timer.summary()
        ctx.log(String(format: "%@ pacing: %d frames, p50 %.1f ms, p95 %.1f ms, max %.1f ms, %d hitches (refresh %.1f ms)",
                       name, s.frames, s.p50, s.p95, s.max, s.hitches, s.refreshMs))
        // When each hitch ended, from the action: which step of the animation (or what after it) held the main thread.
        var at = 0.0
        var hitches: [String] = []
        for interval in timer.intervalsMs {
          at += interval
          if interval > s.refreshMs * 1.5 { hitches.append(String(format: "%.0f ms at %.0f", interval, at)) }
        }
        ctx.log("\(name) hitches: \(hitches.joined(separator: ", "))")
      }
      await paced("history.remove") { await E2EInput.press(.delete, modifiers: .command, in: w) }
      ctx.log(String(format: "history.remove: dropping the row took %.1f ms on the main thread", model.lastHistoryEditMs))
      try await ctx.waitUntil("the Undo toast", timeout: 3) { app.toasts.toasts.contains { $0.title == "Removed from history" } }
      let firstToast = try ctx.unwrap(app.toasts.toasts.first { $0.title == "Removed from history" }, "the Undo toast")
      await paced("history.undo") { app.toasts.performAction(id: firstToast.id) }
      ctx.log(String(format: "history.undo: putting the row back took %.1f ms on the main thread", model.lastHistoryEditMs))
      try await ctx.waitUntil("Undo: the row is back", timeout: 3) { model.flatOptions.contains { $0.title == "History clip page 2" } }
      model.highlightedIndex = try ctx.unwrap(model.flatOptions.firstIndex { $0.title == "History clip page 2" }, "the page again")
      await ctx.sleep(0.6)

      // Then the clips: ⌘⌫ 150 ms into a 1.4 s recording of just the card.
      let number = w.windowNumber
      let screenHeight = NSScreen.screens.first?.frame.height ?? w.frame.maxY
      let f = w.frame
      let card = CGRect(x: f.minX + f.width * 0.257, y: screenHeight - f.maxY + f.height * 0.30, width: f.width * 0.486, height: f.height * 0.68)
      // Both clips the same length, the action 150 ms in, so they compare side by side.
      async let removing = HistoryClipFrame.record(windowNumber: number, rect: card, seconds: 1.2)
      await ctx.sleep(0.15)
      await E2EInput.press(.delete, modifiers: .command, in: w)
      let removeFrames = await removing
      ctx.expect(!model.flatOptions.contains { $0.title == "History clip page 2" }, "the row is gone")
      ctx.expect(removeFrames.count >= 10, "enough frames for a clip", "\(removeFrames.count)")

      // Undo from the toast, the same way.
      try await ctx.waitUntil("the Undo toast", timeout: 3) { app.toasts.toasts.contains { $0.title == "Removed from history" } }
      let toast = try ctx.unwrap(app.toasts.toasts.first { $0.title == "Removed from history" }, "the Undo toast")
      app.toasts.update(id: toast.id) { $0.sticky = true }   // held: it goes by itself 1.5 s after it came, near the Undo below
      ctx.onCleanup { app.toasts.dismiss(id: toast.id) }
      async let undoing = HistoryClipFrame.record(windowNumber: number, rect: card, seconds: 1.2)
      await ctx.sleep(0.15)
      app.toasts.performAction(id: toast.id)
      let undoFrames = await undoing
      try await ctx.waitUntil("Undo: the row is back", timeout: 3) { model.flatOptions.contains { $0.title == "History clip page 2" } }
      // Saved after both recordings: saving takes seconds, longer than the Undo toast stays.
      keep(removeFrames, "clip-remove")
      keep(undoFrames, "clip-undo")
      env.modals.dismiss()
    }
  }
}

/// A frame of a History clip: our own window, captured off the main thread, and its time.
struct HistoryClipFrame: @unchecked Sendable {
  let ms: Int
  let image: CGImage

  private typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

  /// Captures `rect` (screen points, top-left origin) of `windowNumber` as fast as it can for `seconds`: only the card,
  /// so each grab is small and quick (whole-window grabs came every 25-50 ms, unevenly: jittery clips).
  nonisolated static func record(windowNumber: Int, rect: CGRect, seconds: Double) async -> [HistoryClipFrame] {
    await withCheckedContinuation { continuation in
      Thread.detachNewThread {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return continuation.resume(returning: []) }
        let fn = unsafeBitCast(sym, to: CreateImage.self)
        var frames: [HistoryClipFrame] = []
        let start = Date()
        while Date().timeIntervalSince(start) < seconds {
          // kCGWindowListOptionIncludingWindow, kCGWindowImageBoundsIgnoreFraming | kCGWindowImageBestResolution
          guard let image = fn(rect, 1 << 3, UInt32(windowNumber), 1 | 1 << 3)?.takeRetainedValue() else { continue }
          frames.append(HistoryClipFrame(ms: Int(Date().timeIntervalSince(start) * 1000), image: image))
        }
        continuation.resume(returning: frames)
      }
    }
  }
}
