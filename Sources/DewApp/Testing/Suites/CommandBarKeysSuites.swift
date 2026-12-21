#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import ApplicationServices
import DewCore
import QuartzCore

private struct Reading { var layOut: Double; var commit: Double?; var frame: Double? }

/// The "command bar: key caps drawn in one pass" suite: the key caps drawn in one pass (`KeyStripLayer`,
/// `CommandBarKeys`) against the layers a key they replace (`DEW_COMMAND_ROWS_OLD=1`, `BarKeycap`, flipped in process:
/// both arms in one run). Part of the `cmd` suite: - Same pictures: the card in ⌘K and Space, dark and light, at rest
/// (the first row highlighted), with the highlight two rows down, under the pointer (its ✕), and with ⇧ held (the Split
/// chip's key down and tinted): under 1 % of the card's pixels differ by more than 8 levels. - Same VoiceOver tree: the
/// card's accessibility elements (role, label, value, identifier) are the same. - Same keys: ↓ ↓ ↑ highlight the same
/// rows; Tab does the same; Return on a typed address goes to it. - Logs the card's layout in the key's handler, its
/// commit point and its first frame, and one ⌘K row's keys laid out alone, per arm. Not a timing score: a reading to
/// compare the arms. The rows differ between the arms only in their key strip (`BarKeys`), so it makes a new strip of
/// the row's keys each time, not a whole `LazySearchRow`.
extension CommandTrackSuites {
  static func commandBarKeysTests(_ s: E2ESuite) {
    let web: Set<E2ERequirement> = [.shellDriver, .commandDriver, .fixtures, .realEngine]

    s.test("command bar: key caps drawn in one pass look, read and work as the views did, and lay a row out sooner (DEW_COMMAND_ROWS_OLD=1 arm too)",
           timeout: 420, requires: web.union([.foreground, .inProcessGPU, .captures])) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let drawnWas = CommandBarKeys.drawn
      let appearanceWas = NSApp.appearance
      ctx.onCleanup {
        CommandBarKeys.drawn = drawnWas
        NSApp.appearance = appearanceWas
        LazySearchRow.forceHover = false
      }
      let front = try await ctx.workspace(d, "Bar keys", tree: [("page", [])], urls: [try ctx.fixture("/perf/shell-static.html", ["n": "keys"])])
      let pageID = try ctx.unwrap(front.byName["page"], "the page")
      await d.e2eSelectTab(id: pageID)
      _ = try await ctx.readyBrowser(d, w, pageID)

      @MainActor func pageMiddle() -> NSPoint {
        guard let v = d.e2eBrowser(tabID: pageID)?.view, v.window === w else { return NSPoint(x: w.frame.width * 0.66, y: w.frame.height / 2) }
        return v.convert(NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil)
      }
      @MainActor func closeBar() async throws {
        if c.e2eIsCommandBarOpen { await E2EInput.press(.escape, in: w) }
        try await ctx.waitUntil("the command bar closed", timeout: 3) { !c.e2eIsCommandBarOpen }
      }
      @MainActor func toPage() async throws {
        try await closeBar()
        if !ctx.isDisplayed(d, w, pageID) {
          await d.e2eSelectTab(id: pageID)
          try await ctx.waitUntil("the page shown", timeout: 5) { ctx.isDisplayed(d, w, pageID) }
        }
        // The page has the keyboard: Space over a page opens Lazy Search.
        if system.resolver.snapshot(for: w).responder != .webContent(.primary) {
          await E2EInput.click(at: pageMiddle(), in: w)
          _ = await ctx.poll(timeout: 1, interval: 0.02) { system.resolver.snapshot(for: w).responder == .webContent(.primary) }
        }
      }
      @MainActor func open(_ opener: String) async throws -> LazySearchModel {
        try await toPage()
        if opener == "⌘K" { await E2EInput.press("k", modifiers: .command, in: w) } else { await E2EInput.press(.space, in: w) }
        try await ctx.waitUntil("\(opener): the bar open", timeout: 3) { c.e2eIsCommandBarOpen && system.currentLazySearchModel != nil }
        try await ctx.waitUntil("\(opener): the bar's field focused", timeout: 3) {
          w.firstResponder.map(CommandBarFieldRegistry.isCommandBarFieldEditor) == true
        }
        return try ctx.unwrap(system.currentLazySearchModel, "the bar's model")
      }
      @MainActor func card() throws -> NSRect {
        try ctx.unwrap(UIAnchors.frame("commandBar.panel", in: w), "the card's frame")
      }
      func arm(_ drawn: Bool) -> String { drawn ? "drawn" : "views (DEW_COMMAND_ROWS_OLD=1)" }

      // MARK: Pictures

      var pictures: [String: E2ERegion] = [:]
      var cardRects: [String: NSRect] = [:]
      for (look, lookName) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
        NSApp.appearance = NSAppearance(named: look)
        await ctx.sleep(0.35)
        for opener in ["⌘K", "Space"] {
          for drawn in [true, false] {
            CommandBarKeys.drawn = drawn
            try await ctx.step("\(lookName), \(opener), \(arm(drawn)): pictures") {
              @MainActor func shot(_ state: String) async throws {
                await ctx.sleep(0.2)
                let rect = try card()
                // The settled picture: two captures 0.08 s apart the same. On a loaded Mac the highlight's move can still
                // be on its way after ↓ ↓ (dark Space down: 31.5 % apart, the highlight a row off in one arm).
                @MainActor func region() throws -> E2ERegion {
                  try ctx.unwrap(E2ERegion(try ctx.unwrap(E2ECapture.windowImage(w), "a window capture"), rect,
                                           windowHeight: w.frame.height, scale: w.backingScaleFactor), "the card's pixels")
                }
                var picture = try region()
                for _ in 0..<25 {
                  await ctx.sleep(0.08)
                  let next = try region()
                  defer { picture = next }
                  if next.fractionDiffering(from: picture, by: 2) == 0 { break }
                }
                let key = "\(lookName) \(opener) \(state)"
                if drawn { cardRects[key] = rect } else if let other = cardRects[key] {
                  ctx.expectEqual(NSStringFromRect(rect), NSStringFromRect(other), "\(key): the card is where it was and as big")
                }
                pictures["\(key) \(drawn)"] = picture
                if E2EShots.enabled {
                  ctx.capture(w, "keys-\(lookName)-\(opener == "⌘K" ? "cmdk" : "space")-\(state)-\(drawn ? "drawn" : "views")")
                }
              }
              LazySearchRow.forceHover = false
              let model = try await open(opener)
              try await shot("rest")
              // The highlight two rows down: rows above it at rest, one highlighted.
              await E2EInput.press(.downArrow, in: w)
              await E2EInput.press(.downArrow, in: w)
              try await ctx.waitUntil("two rows down", timeout: 2) { model.highlightedIndex == 2 }
              try await shot("down")
              // ⇧ held: the Split chip's key goes down, tinted.
              if let e = E2EInput.flagsChanged(.shift, keyCode: 56, in: w) { E2EInput.dispatch(e) }
              try await shot("shift")
              if let e = E2EInput.flagsChanged([], keyCode: 56, in: w) { E2EInput.dispatch(e) }
              try await closeBar()
              // The pointer on the highlighted row (its ✕).
              LazySearchRow.forceHover = true
              _ = try await open(opener)
              try await shot("pointer")
              LazySearchRow.forceHover = false
              try await closeBar()
            }
          }
        }
      }
      NSApp.appearance = appearanceWas
      for (key, _) in cardRects.sorted(by: { $0.key < $1.key }) {
        guard let new = pictures["\(key) true"], let old = pictures["\(key) false"] else {
          ctx.expect(false, "\(key): both arms captured")
          continue
        }
        let differ = new.fractionDiffering(from: old, by: 8)
        let faint = new.fractionDiffering(from: old, by: 2)
        ctx.log(String(format: "%@: %.3f %% of the card's pixels differ by more than 8 levels (%.3f %% by more than 2)", key, differ * 100, faint * 100))
        ctx.expect(differ < 0.01, "\(key): the same picture in both arms", String(format: "%.3f %%", differ * 100))
      }

      // MARK: VoiceOver tree and keys

      /// The card's accessibility elements in tree order: role, subrole, title, label, value, identifier.
      @MainActor func axTree() throws -> [String] {
        let rect = try card()
        let screen = w.convertToScreen(rect)
        let top = NSScreen.screens.first?.frame.maxY ?? screen.maxY
        let area = CGRect(x: screen.minX, y: top - screen.maxY, width: screen.width, height: screen.height).insetBy(dx: -2, dy: -2)
        var lines: [String] = []
        func string(_ e: AXUIElement, _ attribute: String) -> String {
          var v: CFTypeRef?
          guard AXUIElementCopyAttributeValue(e, attribute as CFString, &v) == .success, let v else { return "" }
          // A row's age ("– 1 minute ago", "– done 1 minute ago", "– 1 minute ago in Agent hub") is read when each arm's
          // card is, and a slow run read it on either side of the minute ("a few seconds ago" in one arm): the same row
          // either way, so the age itself is left out.
          if let s = v as? String {
            guard s.hasPrefix("– ") else { return s }
            return s.replacingOccurrences(of: #"(a few seconds|an? [a-z]+|\d+ [a-z]+) ago"#, with: "(its age)", options: .regularExpression)
          }
          if let n = v as? NSNumber { return n.stringValue }
          return ""
        }
        func frame(_ e: AXUIElement) -> CGRect? {
          var p: CFTypeRef?, s: CFTypeRef?
          guard AXUIElementCopyAttributeValue(e, kAXPositionAttribute as CFString, &p) == .success,
                AXUIElementCopyAttributeValue(e, kAXSizeAttribute as CFString, &s) == .success, let p, let s,
                CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
          var point = CGPoint.zero, size = CGSize.zero
          AXValueGetValue(p as! AXValue, .cgPoint, &point)   // swiftlint:disable:this force_cast
          AXValueGetValue(s as! AXValue, .cgSize, &size)     // swiftlint:disable:this force_cast
          return CGRect(origin: point, size: size)
        }
        var visited = 0
        func walk(_ e: AXUIElement, _ depth: Int) {
          visited += 1
          guard depth < 60, visited < 20000 else { return }
          let f = frame(e)
          if let f, !f.intersects(area) { return }
          if let f, area.contains(CGPoint(x: f.midX, y: f.midY)) {
            lines.append([kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute,
                          kAXIdentifierAttribute].map { string(e, $0 as String) }.joined(separator: " | "))
          }
          var kids: CFTypeRef?
          guard AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &kids) == .success, let list = kids as? [AXUIElement] else { return }
          for k in list { walk(k, depth + 1) }
        }
        // The main window only (a toast or another panel over the card isn't the card).
        var windows: CFTypeRef?
        let appElement = AXUIElementCreateApplication(getpid())
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windows) == .success,
              let list = windows as? [AXUIElement] else { return [] }
        let windowArea = CGRect(x: w.frame.minX, y: top - w.frame.maxY, width: w.frame.width, height: w.frame.height)
        for window in list where frame(window).map({ abs($0.minX - windowArea.minX) < 1 && abs($0.minY - windowArea.minY) < 1 && abs($0.width - windowArea.width) < 1 }) == true {
          walk(window, 0)
        }
        return lines
      }

      var trees: [String: [String]] = [:]
      var keys: [String: [String]] = [:]
      for opener in ["⌘K", "Space"] {
        for drawn in [true, false] {
          CommandBarKeys.drawn = drawn
          try await ctx.step("\(opener), \(arm(drawn)): VoiceOver tree and keys") {
            let model = try await open(opener)
            await ctx.sleep(0.15)
            // Read twice: the first read makes the elements made on request, the second has them all.
            _ = try axTree()
            await ctx.sleep(0.1)
            trees["\(opener) \(drawn)"] = try axTree()
            var seen: [String] = []
            for key in [WindowInput.Key.downArrow, .downArrow, .upArrow] {
              let before = model.highlightedIndex
              await E2EInput.press(key, in: w)
              _ = await ctx.poll(timeout: 1, interval: 0.02) { model.highlightedIndex != before }
              let index = model.highlightedIndex
              ctx.expectEqual(model.selectedOption?.id, model.flatOptions.indices.contains(index) ? model.flatOptions[index].id : nil,
                              "\(opener), \(arm(drawn)): the highlighted row is the selected one")
              seen.append("\(index)")
            }
            await E2EInput.press(.tab, in: w)
            await ctx.sleep(0.15)
            seen.append("tab: \(c.e2eIsCommandBarOpen) \(String(describing: system.currentLazySearchModel?.filter)) \"\(system.currentLazySearchModel?.searchText ?? "")\"")
            keys["\(opener) \(drawn)"] = seen
            try await closeBar()
          }
        }
      }
      for drawn in [true, false] {
        CommandBarKeys.drawn = drawn
        try await ctx.step("\(arm(drawn)): Return on a typed address goes to it") {
          let target = try ctx.fixture("/perf/shell-static.html", ["n": drawn ? "return-drawn" : "return-views"])
          let model = try await open("Space")
          let editor = try ctx.unwrap(w.firstResponder as? NSTextView, "the field editor")
          editor.selectAll(nil)
          editor.insertText(target.absoluteString, replacementRange: editor.selectedRange())
          try await ctx.waitUntil("the address typed", timeout: 3) { model.searchText == target.absoluteString }
          await ctx.sleep(0.3)
          await E2EInput.press(.returnKey, in: w)
          try await ctx.waitUntil("\(arm(drawn)): Return went to the address", timeout: 8) {
            let tab = d.e2eActiveTabID().flatMap(UUID.init(uuidString:)).flatMap { app.library.tab(withID: $0) }
            return tab?.url?.absoluteString.contains(drawn ? "n=return-drawn" : "n=return-views") == true
          }
          try await closeBar()
          await d.e2eSelectTab(id: pageID)
          _ = try await ctx.readyBrowser(d, w, pageID)
        }
      }
      for opener in ["⌘K", "Space"] {
        let new = trees["\(opener) true"] ?? [], old = trees["\(opener) false"] ?? []
        ctx.log("\(opener): \(new.count) accessibility elements on the card (drawn), \(old.count) (views)")
        ctx.expect(!old.isEmpty, "\(opener): the card has accessibility elements")
        ctx.expectEqual(new, old, "\(opener): the same VoiceOver tree in both arms")
        ctx.expectEqual(keys["\(opener) true"] ?? [], keys["\(opener) false"] ?? [], "\(opener): ↓ ↓ ↑ and Tab do the same in both arms")
      }

      // MARK: Timing (a reading, not a score)

      let region = try ctx.unwrap(cardRects.values.first, "the card's frame")
      var readings: [String: [Reading]] = [:]
      for press in 0..<8 {
        for opener in ["⌘K", "Space"] {
          for drawn in [press % 2 == 0, press % 2 != 0] {
            CommandBarKeys.drawn = drawn
            try await toPage()
            let sampler = E2EScreenSampler(window: w, rect: NSRect(x: region.minX, y: region.maxY - 100, width: region.width, height: 100))
            await ctx.sleep(0.05)
            if opener == "⌘K" { await E2EInput.press("k", modifiers: .command, in: w) } else { await E2EInput.press(.space, in: w) }
            try await ctx.waitUntil("\(opener): the bar open", timeout: 3) { c.e2eIsCommandBarOpen }
            await ctx.sleep(0.2)
            let frames = sampler?.stop() ?? []
            let opening = try ctx.unwrap(system.monitor.lastCommandBarOpening, "the opening")
            let key = opening.keyTimestamp
            let r = Reading(layOut: (opening.layOutDuration ?? .nan) * 1000, commit: opening.commitPoint.map { ($0 - key) * 1000 },
                            frame: E2EScreenSampler.firstChange(in: frames, before: key).map { ($0 - key) * 1000 })
            if press > 0 { readings["\(opener) \(drawn)", default: []].append(r) }   // the first: a warm-up
          }
        }
      }
      try await closeBar()
      func median(_ xs: [Double]) -> Double { let s = xs.filter { !$0.isNaN }.sorted(); return s.isEmpty ? .nan : s[s.count / 2] }
      for opener in ["⌘K", "Space"] {
        let new = readings["\(opener) true"] ?? [], old = readings["\(opener) false"] ?? []
        let (n, o) = (median(new.map(\.layOut)), median(old.map(\.layOut)))
        let slug = opener == "⌘K" ? "cmdK" : "space"
        ctx.metric("open.\(slug).cardLayout.drawn", n)
        ctx.metric("open.\(slug).cardLayout.views", o)
        ctx.log(String(format: "%@ medians (n = %d / %d): the card's layout in the key's handler %.1f (drawn) vs %.1f ms (views); commit point %.1f vs %.1f; first frame %.1f vs %.1f ms",
                       opener, new.count, old.count, n, o, median(new.compactMap(\.commit)), median(old.compactMap(\.commit)),
                       median(new.compactMap(\.frame)), median(old.compactMap(\.frame))))
        // Measured, not checked: seven card medians move about 10 ms from run to run on the test Macs (⌘K drawn 38, 53 and
        // 102 ms on one host, the arms' order flipping each time), more than drawing the keys saves on a card (4 to 6 ms on a
        // quiet host). The saving is checked on one row below, 10 samples an arm.
      }

      // One ⌘K row's keys laid out alone (a new strip each time, the part of a row that differs), per arm.
      let model = try await open("⌘K")
      let option = try ctx.unwrap(model.flatOptions.first { ($0.keycaps?.filter { $0 != "tab" }.count ?? 0) >= 2 }
                                    ?? model.flatOptions.first { !($0.keycaps ?? []).isEmpty }, "a ⌘K row with keys")
      let tokens = LazySearch.rowKeycaps(option)
      let appearance = w.effectiveAppearance, scale = w.backingScaleFactor
      var rowMs: [Bool: [Double]] = [:]
      for i in 0..<24 {
        let drawn = i % 2 == 0
        CommandBarKeys.drawn = drawn
        let t0 = CACurrentMediaTime()
        let strip = BarKeys()
        CATransaction.begin()
        strip.update(tokens, emphasized: false, appearance: appearance, scale: scale)
        strip.place(at: .zero)
        strip.layer.layoutIfNeeded()
        CATransaction.commit()
        let ms = (CACurrentMediaTime() - t0) * 1000
        if i >= 4 { rowMs[drawn, default: []].append(ms) }
      }
      try await closeBar()
      ctx.log(String(format: "one ⌘K row's %d keys laid out alone: %.2f (drawn) vs %.2f ms (layers)", tokens.count,
                     median(rowMs[true] ?? []), median(rowMs[false] ?? [])))
      ctx.metric("row.cmdK.layout.drawn", median(rowMs[true] ?? []))
      ctx.metric("row.cmdK.layout.views", median(rowMs[false] ?? []))
      ctx.expect(median(rowMs[true] ?? []) < median(rowMs[false] ?? []), "⌘K: a row's keys lay out quicker drawn",
                 String(format: "%.2f vs %.2f ms", median(rowMs[true] ?? []), median(rowMs[false] ?? [])))
    }
  }
}
