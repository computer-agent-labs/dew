#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

private struct Pass { var time: TimeInterval; var card: Bool; var indexesMade: Bool? }

private final class Passes { var list: [Pass] = [] }

private struct Reading { var snapshotMs: Double; var indexesMs: Double?; var commit: Double?; var frame: Double?; var madeAtCommit: Bool?; var madeNextPass: Bool? }

/// ⌘K and Space over a page with 1700 pages (20 workspaces × 85, not loaded) and 3000 history entries (part of the `cmd`
/// suite). The opening's snapshot leaves its pages' search indexes (`tabByID`, `tabCandidates`, `tabEntryIndex`,
/// Shelves' open pages) for right after the card's first commit (`LazySearchSnapshot.buildsTabIndexesLater`); with
/// `DEW_COMMAND_OPEN_OLD=1` they're worked out in the snapshot, before the card, as before. Both arms in one run (the
/// switch flipped in process). Per arm and opener:
/// - the card's commit (the main run loop's first commit with the opening's field in its window) has them not yet worked
///   out (new) / worked out (old); new: they're worked out before the next pass;
/// - the bar lists the same rows, empty and typed, in both arms. The bar's clock (`env.now`) stays at one time while they
///   are taken: they are ~18 s apart, and a row's "done … ago" label or Paste and go's 5 minutes would otherwise turn
///   between them;
/// - logs the snapshot's main-thread time in the opening's own turn, the indexes' time after the commit, the commit point
///   and the first window capture that has the card, from the key. Not a timing score: a reading for timing work.
extension CommandTrackSuites {
  static func commandBarOpenIndexesTests(_ s: E2ESuite) {
    let web: Set<E2ERequirement> = [.shellDriver, .commandDriver, .fixtures, .realEngine]

    s.test("command bar: with 1700 pages, ⌘K and Space show the card before the pages' search indexes, worked out right after; same lists (DEW_COMMAND_OPEN_OLD=1 arm too)",
           timeout: 240, requires: web.union([.foreground, .inProcessGPU, .captures])) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let laterWas = LazySearchSnapshot.buildsTabIndexesLater
      let historyWas = system.env.syntheticHistory
      let nowWas = system.env.now
      var made: [String] = []
      for i in 0..<20 {
        let ws = await d.e2eCreateWorkspace(title: "E2E Open \(i)")
        made.append(ws)
        let urls = try (0..<85).map { j in try ctx.fixture("/tab", ["n": "w\(i)p\(j) notes roadmap \(j % 17)"]) }
        _ = await d.e2eCreateTabs(urls: urls, parents: Array(repeating: nil, count: urls.count), workspaceID: ws)
      }
      await c.e2eSeedHistory(count: 3000)
      let front = await d.e2eCreateWorkspace(title: "E2E Open front")
      made.append(front)
      let workspacesMade = made
      ctx.onCleanup {
        LazySearchSnapshot.buildsTabIndexesLater = laterWas
        system.env.syntheticHistory = historyWas
        system.env.now = nowWas
        for id in workspacesMade { await d.e2eDeleteWorkspace(id: id) }
      }
      await d.e2eSelectWorkspace(id: front)
      let pageID = await d.e2eCreateTab(url: try ctx.fixture("/keyboard/typing.html"), workspaceID: front, parentID: nil, select: true)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, pageID) }
      let b = try ctx.unwrap(d.e2eBrowser(tabID: pageID), "page browser")
      _ = try await ctx.waitForJS(b, "document.readyState === 'complete' && !!document.body", timeout: 10)
      ctx.log("pages: \(system.env.context.tabs.count)")

      @MainActor func pageMiddle() -> NSPoint {
        let v = b.view
        return v.convert(NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil)
      }
      @MainActor func closeBar() async throws {
        if c.e2eIsCommandBarOpen { await E2EInput.press(.escape, in: w) }
        try await ctx.waitUntil("the command bar closed", timeout: 3) { !c.e2eIsCommandBarOpen }
      }
      @MainActor func toPage() async throws {
        try await closeBar()
        await d.e2eSelectTab(id: pageID)
        try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, pageID) }
        // The page has the keyboard: Space over a page opens Lazy Search.
        await E2EInput.click(at: pageMiddle(), in: w)
        await ctx.sleep(0.4)
      }

      // Where the card shows: its field's row.
      try await toPage()
      await E2EInput.press("k", modifiers: .command, in: w)
      try await ctx.waitUntil("the bar's field", timeout: 3) { CommandBarFieldRegistry.field?.window === w }
      let field = try ctx.unwrap(CommandBarFieldRegistry.field.map { $0.convert($0.bounds, to: nil) }, "the field's frame")
      let cardRegion = NSRect(x: field.minX, y: field.minY - 40, width: field.width, height: field.height + 40)

      var readings: [String: [Reading]] = [:]
      var lists: [String: [String]] = [:]
      // One time for every list: rows' ages ("done a few seconds ago" / "1 minute ago") and Paste and go (a copy seen in
      // the last 5 minutes) read the bar's clock, so both arms' lists read the same one.
      let pinned = system.env.now()
      system.env.now = { pinned }

      for later in [true, false] {
        LazySearchSnapshot.buildsTabIndexesLater = later
        let arm = later ? "card first" : "old (DEW_COMMAND_OPEN_OLD=1)"
        for opener in ["⌘K", "Space"] {
          for press in 0..<6 {
            try await toPage()
            let passes = Passes()
            let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
            // Just before Core Animation's commit (2,000,000): is the card's field in the window, and are the indexes made.
            let observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, 1_999_000) { _, _ in
              MainActor.assumeIsolated {
                let modals = system.env.modals
                let card = CommandBarFieldRegistry.field.map { $0.commandBarSession == modals.modalID && $0.window === w } ?? false
                passes.list.append(Pass(time: ProcessInfo.processInfo.systemUptime, card: card,
                                        indexesMade: system.currentLazySearchModel?.snapshot.tabIndexesMade))
              }
            }!
            let sampler = E2EScreenSampler(window: w, rect: cardRegion)
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            try await ctx.firstCapture(sampler, settle: 0.1)
            let events = opener == "⌘K" ? Self.keyEvents("k", modifiers: .command, in: w) : Self.keyEvents(.space, in: w)
            for event in events { E2EInput.dispatch(event) }
            try await ctx.waitUntil("\(arm) \(opener): the bar open", timeout: 3) { c.e2eIsCommandBarOpen }
            await ctx.sleep(0.4)
            CFRunLoopObserverInvalidate(observer)
            let frames = sampler?.stop() ?? []
            let model = try ctx.unwrap(system.currentLazySearchModel, "the bar's model")
            let opening = try ctx.unwrap(system.monitor.lastCommandBarOpening, "the opening")
            let key = opening.keyTimestamp
            func ms(_ t: TimeInterval?) -> Double? { t.map { ($0 - key) * 1000 } }
            let cardPass = passes.list.firstIndex { $0.card && $0.time >= key }
            let atCommit = cardPass.flatMap { passes.list[$0].indexesMade }
            let nextPass = cardPass.flatMap { passes.list.indices.contains($0 + 1) ? passes.list[$0 + 1].indexesMade : nil }
            let frame = E2EScreenSampler.firstChange(in: frames, before: key)
            let r = Reading(snapshotMs: model.snapshotMs, indexesMs: model.snapshotIndexesMs, commit: ms(opening.commitPoint),
                            frame: ms(frame), madeAtCommit: atCommit, madeNextPass: nextPass)
            if press > 0 { readings["\(later) \(opener)", default: []].append(r) }   // the first: a warm-up
            func f(_ x: Double?) -> String { x.map { String(format: "%.1f", $0) } ?? "-" }
            ctx.log("\(arm) \(opener) #\(press): snapshot in the key's turn \(f(r.snapshotMs)) ms, indexes after the commit \(f(r.indexesMs)) ms, "
                    + "commit point \(f(r.commit)), first frame with the card \(f(r.frame)); made at the card's commit \(atCommit.map(String.init) ?? "-"), "
                    + "by the next pass \(nextPass.map(String.init) ?? "-")")
            if press == 0 {
              lists["\(later) \(opener) empty"] = model.flatOptions.map { "\($0.id)|\($0.title)|\($0.subtitle ?? "")" }
              model.searchText = "w3p1 notes"
              lists["\(later) \(opener) typed"] = model.flatOptions.map { "\($0.id)|\($0.title)|\($0.subtitle ?? "")" }
              ctx.expect(model.snapshot.tabIndexesMade, "\(arm) \(opener): typing reads them")
            }
          }
        }
      }
      try await closeBar()

      for opener in ["⌘K", "Space"] {
        let new = readings["true \(opener)"] ?? [], old = readings["false \(opener)"] ?? []
        ctx.expect(!new.isEmpty && new.allSatisfy { $0.madeAtCommit == false }, "card first, \(opener): the card's commit didn't wait for the pages' indexes",
                   new.map { String(describing: $0.madeAtCommit) }.joined(separator: ","))
        ctx.expect(new.allSatisfy { $0.madeNextPass == true && $0.indexesMs != nil }, "card first, \(opener): worked out right after it, before the next pass",
                   new.map { String(describing: $0.madeNextPass) }.joined(separator: ","))
        ctx.expect(!old.isEmpty && old.allSatisfy { $0.madeAtCommit == true }, "old, \(opener): worked out in the snapshot, before the card",
                   old.map { String(describing: $0.madeAtCommit) }.joined(separator: ","))
        func median(_ xs: [Double]) -> Double { let s = xs.sorted(); return s.isEmpty ? .nan : s[s.count / 2] }
        let n = median(new.map(\.snapshotMs)), o = median(old.map(\.snapshotMs))
        ctx.expect(n < o, "\(opener): the snapshot takes less of the key's turn card first", String(format: "%.1f vs %.1f ms", n, o))
        ctx.metric("open.\(opener == "⌘K" ? "cmdK" : "space").snapshotInTurn.cardFirst", n)
        ctx.metric("open.\(opener == "⌘K" ? "cmdK" : "space").snapshotInTurn.old", o)
        ctx.log(String(format: "%@ medians: snapshot in the key's turn %.1f (card first) vs %.1f ms (old); indexes after the commit %.1f ms; "
                       + "first frame with the card %.1f vs %.1f ms; commit point %.1f vs %.1f ms", opener, n, o,
                       median(new.compactMap(\.indexesMs)), median(new.compactMap(\.frame)), median(old.compactMap(\.frame)),
                       median(new.compactMap(\.commit)), median(old.compactMap(\.commit))))
        for kind in ["empty", "typed"] {
          // Paste and go is listed when the Mac's clipboard changed in the 5 minutes before the pinned time (an earlier
          // case copied something): in both arms or in neither.
          ctx.log("\(opener), \(kind): Paste and go listed: card first \((lists["true \(opener) \(kind)"] ?? []).contains { $0.hasPrefix("Paste|go|") }), "
                  + "old \((lists["false \(opener) \(kind)"] ?? []).contains { $0.hasPrefix("Paste|go|") })")
          ctx.expectEqual(lists["true \(opener) \(kind)"] ?? [], lists["false \(opener) \(kind)"] ?? [], "\(opener), \(kind): the same rows in both arms")
        }
      }
    }
  }
}
