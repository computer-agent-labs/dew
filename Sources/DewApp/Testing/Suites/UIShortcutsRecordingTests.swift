#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Settings › Shortcuts while recording keys. Dew froze there on 2026-11-17 (build 118): the main thread
/// never left one update, the Shortcuts list measuring and placing its rows over and over. The spec records new,
/// replacing, duplicate and clashing keys and cancels with Esc while the pointer sweeps the rows, their edges and the
/// "Recording shortcut…" popover and the list scrolls so rows come and go, in both shortcut styles. A watchdog ends the
/// run if the main thread stops answering: an endless update never returns to the test to time out.
extension UISuites {
  func addShortcutsRecordingTests(_ s: E2ESuite) {
    s.test("shortcuts: recording keys in Settings › Shortcuts (new, replace, duplicate, a clash, Esc) while the pointer sweeps the rows and the popover and the list scrolls keeps the app answering",
           timeout: 300, requires: [.shellDriver, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      // Clicks on Settings' controls and the recorded keys need the app in front (`clickSettingsSwitch` specs too).
      try await ctx.env.ensureForeground(w)
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      let store = env.shortcuts
      let settings = env.settings
      let saved = settings.settings
      ctx.onCleanup {
        env.keyboard.recording = nil
        env.modals.dismiss()
        settings.settings = saved
        store.rebuild()
      }
      let watchdog = MainThreadWatchdog(stallLimit: 10, output: ctx.artifactDirectory)
      watchdog.start()
      defer { watchdog.stop() }

      env.modals.present(.accountPreferences(.shortcuts))
      try await ctx.waitUntil("the Shortcuts list", timeout: 5) { UIAnchors.frame("preferences.shortcuts.list", in: w) != nil }
      let list = try ctx.unwrap(UIAnchors.frame("preferences.shortcuts.list", in: w), "the list")
      let center = NSPoint(x: list.midX, y: list.midY)
      ctx.log("list \(list)")

      /// The commands' rows wholly in sight in the list, top first (window points are y up).
      @MainActor func rows() -> [(id: CommandID, frame: NSRect)] {
        UIAnchors.ids(prefix: "preferences.shortcuts.row.", in: w).compactMap { anchor in
          guard let frame = UIAnchors.frame(anchor, in: w), list.insetBy(dx: -1, dy: 1).contains(frame) else { return nil }
          return (CommandID(String(anchor.dropFirst("preferences.shortcuts.row.".count))), frame)
        }
        .sorted { $0.frame.maxY > $1.frame.maxY }
      }
      @MainActor func row(_ id: CommandID) throws -> NSRect { try ctx.unwrap(rows().first { $0.id == id }?.frame, "\(id.rawValue)'s row") }
      @MainActor func keys(_ id: CommandID, _ index: Int) -> NSRect? { UIAnchors.frame("preferences.shortcuts.keys.\(id.rawValue).\(index)", in: w) }
      @MainActor func popoverShown() -> Bool { NSApp.windows.contains { $0 !== w && $0.isVisible && $0.className.contains("Popover") } }
      /// The list at rest: the rows in sight and their frames the same 0.1 s apart. A smooth scroll's momentum goes on
      /// after its last event, longer under load; a row read before it stops can be out of the list by the click.
      @MainActor func listAtRest() async throws {
        var last: [String]?
        try await ctx.waitUntil("the list at rest", timeout: 3, poll: 0.1) {
          let now = rows().map { "\($0.id.rawValue) \($0.frame)" }
          defer { last = now }
          return now == last
        }
      }

      /// Answering: the longest the main thread went without a heartbeat during `label`'s step stays short.
      @MainActor func step(_ label: String, _ body: () async throws -> Void) async throws {
        watchdog.step = label
        watchdog.resetLongest()
        try await body()
        await ctx.sleep(0.3)
        let longest = watchdog.longest
        ctx.log("\(label): longest main-thread gap \(Int(longest * 1000)) ms")
        watchdog.note("\(label): longest main-thread gap \(Int(longest * 1000)) ms")
        ctx.expect(longest < 2, "\(label): the app keeps answering", "main thread blocked \(String(format: "%.1f", longest)) s")
      }

      /// The pointer over the row, its keys and where the popover hangs below them, back and forth in small steps.
      @MainActor func sweep(_ row: NSRect, around box: NSRect) async {
        let xs = stride(from: max(row.minX + 4, box.minX - 160), through: min(row.maxX - 2, box.maxX + 24), by: 20).map { $0 }
        let ys = stride(from: row.maxY + 30, through: max(list.minY + 2, row.minY - 110), by: -14).map { $0 }
        for (i, y) in ys.enumerated() {
          for x in (i.isMultiple(of: 2) ? xs : xs.reversed()) {
            await E2EInput.move(to: NSPoint(x: x, y: y), in: w)
          }
        }
        // And the row's edges, where the remove buttons and Revert to Default come and go.
        for x in stride(from: box.maxX + 6, through: box.minX - 140, by: -6) {
          await E2EInput.move(to: NSPoint(x: x, y: row.midY), in: w)
          await E2EInput.move(to: NSPoint(x: x, y: row.minY - 1), in: w)
          await E2EInput.move(to: NSPoint(x: x, y: row.maxY + 1), in: w)
        }
      }

      /// The list scrolls under a still pointer: rows are built and taken down, the recording row among them.
      @MainActor func scrollList(at point: NSPoint) async {
        await E2EInput.smoothScroll(dy: -500, at: point, in: w, duration: 0.6)
        await E2EInput.smoothScroll(dy: 800, at: point, in: w, duration: 0.6)
        await E2EInput.smoothScroll(dy: -300, at: point, in: w, duration: 0.4)
      }
      /// Back to the commands' first rows (the Options group scrolled out of sight).
      @MainActor func toFirstRows() async throws {
        await E2EInput.smoothScroll(dy: 4000, at: center, in: w, duration: 0.3)
        await E2EInput.smoothScroll(dy: -(list.height * 0.9), at: center, in: w, duration: 0.3)
        try await ctx.waitUntil("rows in sight", timeout: 5) { rows().count >= 3 }
      }

      /// Scrolls the list from its first rows down a third of it at a time until `id`'s row is wholly in sight.
      @MainActor func bringIntoSight(_ id: CommandID) async throws {
        if rows().contains(where: { $0.id == id }) { return }
        try await toFirstRows()
        for _ in 0..<40 where !rows().contains(where: { $0.id == id }) {
          await E2EInput.smoothScroll(dy: -(list.height / 3), at: center, in: w, duration: 0.15)
          await ctx.sleep(0.1)
        }
        try await ctx.waitUntil("\(id.rawValue)'s row in sight", timeout: 2) { rows().contains { $0.id == id } }
      }

      /// Presses keys for the recording; when a key doesn't reach Dew's pipeline, records them as it does.
      @MainActor func press(_ character: Character, _ modifiers: NSEvent.ModifierFlags, record shortcut: Shortcut) async {
        await E2EInput.press(character, modifiers: modifiers, in: w)
        if (try? await ctx.waitUntil("the key ends the recording", timeout: 1.5) { env.keyboard.recording == nil }) == nil,
           let recording = env.keyboard.recording {
          ctx.log("the key didn't reach the pipeline here: recorded as the pipeline does")
          store.update(shortcut, replacing: recording.shortcut, for: recording.id)
          env.keyboard.recording = nil
        }
      }
      @MainActor func escape() async {
        await E2EInput.press(.escape, in: w)
        if (try? await ctx.waitUntil("Esc ends the recording", timeout: 1.5) { env.keyboard.recording == nil }) == nil {
          ctx.log("Esc didn't reach the pipeline here: cancelled as the pipeline does")
          env.keyboard.recording = nil
        }
      }
      /// Clicks a keys box and waits for its recording and popover. The pointer goes onto the row first: hovered, the row
      /// shows its remove buttons and its keys move left.
      @MainActor func record(_ id: CommandID, _ index: Int) async throws -> NSRect {
        try await listAtRest()
        let frame = try row(id)
        await E2EInput.hover(to: NSPoint(x: frame.midX, y: frame.midY), in: w)
        await ctx.sleep(0.2)
        var box = try ctx.unwrap(keys(id, index), "\(id.rawValue)'s keys \(index)")
        for attempt in 1...2 {
          await E2EInput.hover(to: NSPoint(x: box.midX, y: box.midY), in: w)
          await ctx.sleep(0.15)
          box = try ctx.unwrap(keys(id, index), "\(id.rawValue)'s keys \(index)")
          await E2EInput.click(at: NSPoint(x: box.midX, y: box.midY), in: w)
          if (try? await ctx.waitUntil("recording \(id.rawValue)'s keys \(index)", timeout: 2) { env.keyboard.recording?.id == id }) != nil { break }
          ctx.log("click \(attempt) on \(id.rawValue)'s keys \(index) at \(box) started no recording: recording \(String(describing: env.keyboard.recording)), "
                  + "popover \(popoverShown()), keys now \(String(describing: keys(id, index))), row \(String(describing: rows().first { $0.id == id }?.frame)), "
                  + "key window \(w.isKeyWindow), active \(NSApp.isActive), modal \(String(describing: env.modals.modal))")
        }
        try await ctx.waitUntil("recording \(id.rawValue)'s keys \(index)", timeout: 1) { env.keyboard.recording?.id == id }
        try await ctx.waitUntil("the Recording shortcut popover", timeout: 3) { popoverShown() }
        return box
      }
      let combo: NSEvent.ModifierFlags = [.control, .option, .shift]
      func shortcut(_ c: Character) -> Shortcut { Shortcut(ShortcutKey(c), [.control, .option, .shift]) }

      try await step("scroll before recording") { await scrollList(at: center) }
      try await toFirstRows()

      // A command with two shortcuts, changed from its default: its row shows Revert to Default and a remove button per
      // shortcut on hover, so its first keys move as the row goes active and back.
      let candidates = rows()
      // In the list's top half (the popover hangs below its keys), not its first row (the list's edge).
      let upper = candidates.dropFirst().dropLast(candidates.count / 2)
      let target = try ctx.unwrap(upper.first { !store.shortcuts(for: $0.id).isEmpty } ?? upper.first, "a row with keys")
      let id = target.id
      store.setShortcuts(Array(store.shortcuts(for: id).prefix(1)) + [shortcut("8")], for: id)
      try await ctx.waitUntil("the row's second keys", timeout: 3) { keys(id, 1) != nil }
      ctx.log("row \(id.rawValue): \(store.shortcuts(for: id).map(\.glyphDescription)), \(rows().count) rows in sight")

      try await step("hover the row") {
        // Off the list first (the scroll left the pointer over it, maybe on this row), onto the tabs above it.
        await E2EInput.hover(to: NSPoint(x: list.midX, y: list.maxY + 40), in: w)
        await ctx.sleep(0.3)
        let resting = try ctx.unwrap(keys(id, 0), "first keys")
        let frame = try row(id)
        // The run's first hover: a second and third move if the first didn't reach the row.
        for dx: CGFloat in [0, 6, -6] {
          await E2EInput.hover(to: NSPoint(x: frame.midX + dx, y: frame.midY), in: w)
          if (try? await ctx.waitUntil("the hovered row's buttons move its first keys", timeout: 1.5) {
            (keys(id, 0)?.minX ?? resting.minX) < resting.minX - 4
          }) != nil { break }
          let target = w.convertPoint(toScreen: NSPoint(x: frame.midX + dx, y: frame.midY))
          let under = NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)
          ctx.log("hover \(dx) didn't reach the row: pointer \(NSEvent.mouseLocation), target \(target), window there \(under) (Dew's \(w.windowNumber)), "
                  + "key \(w.isKeyWindow), active \(NSApp.isActive), keys \(String(describing: keys(id, 0))) resting \(resting)")
          _ = ctx.capture(w, "hover-missed-\(Int(dx))")
        }
        try await ctx.waitUntil("the hovered row's buttons move its first keys", timeout: 1) { (keys(id, 0)?.minX ?? resting.minX) < resting.minX - 4 }
        await sweep(frame, around: resting)
      }

      try await step("record over the first keys") {
        let box = try await record(id, 0)
        _ = ctx.capture(w, "shortcuts-recording")
        // With the popover, its own window.
        await ctx.sleep(0.4)
        let popover = NSApp.windows.first { $0 !== w && $0.isVisible && $0.className.contains("Popover") }
        if let image = E2ECapture.screenImage(in: w.convertToScreen(list).union(popover?.frame ?? .zero).insetBy(dx: -12, dy: -12)),
           let png = E2ECapture.pngData(image) {
          ctx.attach(png, name: "shortcuts-recording-popover.png", allowedWhenPrivate: E2EPrivacy.keepsCaptures)
        }
        await sweep(try row(id), around: box)
        await scrollList(at: NSPoint(x: box.midX - 60, y: box.midY))
        await press("7", combo, record: shortcut("7"))
      }
      ctx.expect(store.shortcuts(for: id).contains(shortcut("7")), "the new keys replace the first", "\(store.shortcuts(for: id).map(\.glyphDescription))")

      // Duplicate (the row's menu): an empty box after the keys records an added shortcut.
      try await toFirstRows()
      try await step("duplicate") {
        env.keyboard.recording = (id, nil)
        try await ctx.waitUntil("the empty box", timeout: 3) { keys(id, store.shortcuts(for: id).count) != nil }
        let box = try ctx.unwrap(keys(id, store.shortcuts(for: id).count), "the empty box")
        try await ctx.waitUntil("the Recording shortcut popover", timeout: 3) { popoverShown() }
        await sweep(try row(id), around: box)
        await scrollList(at: NSPoint(x: box.midX - 60, y: box.midY))
        await press("6", combo, record: shortcut("6"))
      }
      ctx.expect(store.shortcuts(for: id).contains(shortcut("6")), "Duplicate adds the keys", "\(store.shortcuts(for: id).map(\.glyphDescription))")

      // A key another command has: the row gets the warning sign, the footer says keys are shared, the list is shorter.
      try await toFirstRows()
      try await step("record a key another command has") {
        let clash = try ctx.unwrap(store.standardMapping.entries.first { $0.id != id && $0.shortcuts.contains(Shortcut("j")) }, "a command with J")
        _ = try await record(id, 0)
        await press("j", [], record: Shortcut("j"))
        try await ctx.waitUntil("J is shared with \(clash.id.rawValue)", timeout: 3) { store.conflictingShortcuts.contains(Shortcut("j")) }
        let box = try ctx.unwrap(keys(id, 0), "the clashing keys")
        await sweep(try row(id), around: box)
        await scrollList(at: center)
        try await toFirstRows()
        _ = try await record(id, 0)
        await sweep(try row(id), around: try ctx.unwrap(keys(id, 0), "the clashing keys"))
        await press("4", combo, record: shortcut("4"))
        try await ctx.waitUntil("no key shared", timeout: 3) { !store.conflictingShortcuts.contains(Shortcut("j")) }
      }

      // Rows built and taken down a few points at a time under a pointer that hovers rows while one records.
      try await toFirstRows()
      try await step("slow scroll while recording") {
        env.keyboard.recording = (id, nil)
        try await ctx.waitUntil("the Recording shortcut popover", timeout: 3) { popoverShown() }
        for direction: CGFloat in [-1, 1] {
          for i in 0..<150 {
            E2EInput.scroll(dy: 4 * direction, at: center, in: w)
            if i.isMultiple(of: 5) {
              await E2EInput.move(to: NSPoint(x: list.minX + 60 + CGFloat(i % 40) * 4, y: center.y + CGFloat(i % 7) * 6 - 18), in: w)
            }
            await E2EInput.settle(0.016)
          }
        }
        await escape()
      }

      // Every row's edges and the hairlines between them while one records.
      try await toFirstRows()
      try await step("row edges while recording") {
        _ = try await record(id, 0)
        for (_, frame) in rows() {
          for x in [frame.minX + 30, frame.midX, frame.maxX - 90, frame.maxX - 30] {
            for y in [frame.maxY + 1, frame.maxY, frame.maxY - 1, frame.minY + 1, frame.minY, frame.minY - 1] {
              await E2EInput.move(to: NSPoint(x: x, y: y), in: w)
            }
          }
        }
        await escape()
      }

      // Esc keeps the keys as they were.
      try await toFirstRows()
      try await step("Esc") {
        let before = store.shortcuts(for: id)
        let box = try await record(id, before.count - 1)
        await sweep(try row(id), around: box)
        await escape()
        ctx.expect(store.shortcuts(for: id) == before, "Esc keeps the keys", "\(store.shortcuts(for: id).map(\.glyphDescription))")
      }

      // A command with no keys, further down: its one empty box records a new shortcut, in the Classic style too.
      for mode in [ShortcutMappingMode.modern, .classic] {
        try await step("record a new shortcut lower in the list (\(mode))") {
          if store.mappingMode != mode { env.setMappingMode(mode) }
          try await toFirstRows()
          await E2EInput.smoothScroll(dy: -(list.height * 1.5), at: center, in: w, duration: 0.4)
          try await ctx.waitUntil("rows after scrolling", timeout: 3) { rows().count >= 2 }
          try await listAtRest()
          let lower = rows().dropLast(rows().count / 3)
          let empty = try ctx.unwrap(lower.last { store.shortcuts(for: $0.id).isEmpty } ?? lower.last, "a row")
          if !store.shortcuts(for: empty.id).isEmpty { store.setShortcuts([], for: empty.id) }
          try await ctx.waitUntil("its empty box", timeout: 3) { keys(empty.id, 0) != nil }
          let box = try await record(empty.id, 0)
          await sweep(try row(empty.id), around: box)
          await scrollList(at: NSPoint(x: box.midX - 60, y: box.midY))
          // A row the list takes down closes its popover, and the recording with it: either way the two agree.
          await ctx.sleep(0.3)
          ctx.expect(popoverShown() == (env.keyboard.recording != nil), "the popover shows while the recording goes on, and only then (\(mode))",
                     "popover \(popoverShown()), recording \(String(describing: env.keyboard.recording))")
          if env.keyboard.recording == nil {
            ctx.log("the recording ended as its row left the list (\(mode)): recording again")
            try await bringIntoSight(empty.id)
            _ = try await record(empty.id, 0)
          }
          let key: Character = mode == .modern ? "5" : "3"
          await press(key, combo, record: shortcut(key))
          ctx.expect(store.shortcuts(for: empty.id) == [shortcut(key)], "the new keys are the command's (\(mode))",
                     "\(store.shortcuts(for: empty.id).map(\.glyphDescription))")
        }
      }
      ctx.expect(env.keyboard.recording == nil, "nothing records at the end")

      // VoiceOver reads the rows in the list's order, also rows that came into sight after the ones below them: one jump
      // far down, then back up a little (the AppKit app makes a row as the list reaches it). The AppKit app only: its views
      // are the accessibility tree; today's app (SwiftUI) builds its tree only for an assistive client, so a walk in
      // process reads nothing there, and its `LazyVStack` orders its own rows.
      if E2EMotionFrames.isTwin {
        try await step("rows in reading order after a jump down and a scroll back up") {
          try await toFirstRows()
          E2EInput.scroll(dy: -(list.height * 3), at: center, in: w)
          try await listAtRest()
          E2EInput.scroll(dy: list.height * 0.8, at: center, in: w)
          try await listAtRest()
          let titles = Set(env.shortcutSettingsCommands().map(\.row.title))
          let sight = w.convertToScreen(list)
          var read: [(title: String, top: CGFloat)] = []
          @MainActor func walk(_ element: any NSAccessibilityProtocol, depth: Int) {
            guard depth < 40 else { return }
            let text = (element.accessibilityValue() as? String) ?? element.accessibilityLabel() ?? ""
            let frame = element.accessibilityFrame()
            if titles.contains(text), sight.contains(NSPoint(x: frame.midX, y: frame.midY)) { read.append((text, frame.maxY)) }
            for child in element.accessibilityChildren() ?? [] {
              if let child = child as? any NSAccessibilityProtocol { walk(child, depth: depth + 1) }
            }
          }
          if let content = w.contentView { walk(content, depth: 0) }
          ctx.log("read \(read.count) command titles in the list")
          let inOrder = zip(read, read.dropFirst()).allSatisfy { $0.top > $1.top }
          ctx.expect(read.count >= 3 && inOrder, "the rows read top to bottom", "\(read.count) read, tops \(read.map { Int($0.top) })")
        }
      } else {
        ctx.log("reading order: AppKit app only (today's SwiftUI builds its accessibility tree only for an assistive client)")
      }
    }

    // Delete workspace on ⇧⌘W, searched "delete" with Show conflicts on, once showed one red row and nothing
    // saying what it clashed with. The row names the other command whatever the list shows.
    s.test("shortcuts: a clashing row in Settings › Shortcuts names the command with the same keys", requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      let store = env.shortcuts
      let saved = env.settings.settings
      let appearance = NSApp.appearance
      ctx.onCleanup {
        env.modals.dismiss()
        env.settings.settings = saved
        store.rebuild()
        NSApp.appearance = appearance
      }
      NSApp.appearance = NSAppearance(named: .aqua)
      let closeWindow = Shortcut("w", [.command, .shift])
      store.setShortcuts([closeWindow], for: .deleteWorkspace)
      ctx.expect(store.commands(sharing: closeWindow, with: .deleteWorkspace) == [.closeWindow], "⇧⌘W is Close window's too")

      env.modals.present(.accountPreferences(.shortcuts))
      try await ctx.waitUntil("the Shortcuts list", timeout: 5) { UIAnchors.frame("preferences.shortcuts.list", in: w) != nil }
      let list = try ctx.unwrap(UIAnchors.frame("preferences.shortcuts.list", in: w), "the list")
      let rowAnchor = "preferences.shortcuts.row.\(CommandID.deleteWorkspace.rawValue)"
      @MainActor func rowInSight() -> NSRect? {
        UIAnchors.frame(rowAnchor, in: w).flatMap { list.insetBy(dx: -1, dy: 1).contains($0) ? $0 : nil }
      }
      for _ in 0..<40 where rowInSight() == nil {
        await E2EInput.smoothScroll(dy: -(list.height / 3), at: NSPoint(x: list.midX, y: list.midY), in: w, duration: 0.15)
        await ctx.sleep(0.1)
      }
      try await ctx.waitUntil("Delete workspace's row in sight", timeout: 2) { rowInSight() != nil }
      let row = try ctx.unwrap(rowInSight(), "Delete workspace's row")
      await ctx.sleep(0.5)
      if let image = E2ECapture.screenImage(in: w.convertToScreen(row.insetBy(dx: -8, dy: -40))), let png = E2ECapture.pngData(image) {
        ctx.attach(png, name: "shortcuts-clash-row.png", allowedWhenPrivate: E2EPrivacy.keepsCaptures)
      }
      _ = ctx.capture(w, "shortcuts-clash")
      ctx.expect(UIAnchors.frame("preferences.shortcuts.clash.\(CommandID.deleteWorkspace.rawValue)", in: w) != nil, "the row names Close window")
    }

    // Every letter typed in Search shortcuts lands: the AppKit page built its search row again on each letter, which took
    // the field out of the window and the keys from it after the first one.
    s.test("shortcuts: typing in Search shortcuts keeps the keys in the field, every letter lands and filters the list",
           requires: [.shellDriver, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      try await ctx.env.ensureForeground(w)
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      ctx.onCleanup { env.modals.dismiss() }
      env.modals.present(.accountPreferences(.shortcuts))
      try await ctx.waitUntil("the search field", timeout: 5) { UIAnchors.frame("preferences.shortcuts.search", in: w) != nil }
      let field = try ctx.unwrap(UIAnchors.frame("preferences.shortcuts.search", in: w), "the search field")
      await E2EInput.click(at: NSPoint(x: field.minX + 40, y: field.midY), in: w)
      @MainActor func typed() -> String? { (w.firstResponder as? NSTextView)?.string }
      try await ctx.waitUntil("the field has the keys", timeout: 2) { typed() != nil }
      await E2EInput.type("close", in: w, interval: 0.15)
      try await ctx.waitUntil("all five letters in the field", timeout: 2) { typed() == "close" }
      ctx.expect(typed() == "close", "every letter lands in the field", "the field has \(typed().map { "\"\($0)\"" } ?? "no keys")")
      // Filtered: every row in sight matches "close" (the list is lazy, so a count before and after says nothing: the
      // Options group fills most of the first screen).
      let prefix = "preferences.shortcuts.row."
      let commands = Dictionary(env.shortcutSettingsCommands().map { ($0.id.rawValue, $0) }, uniquingKeysWith: { a, _ in a })
      /// The rows in sight that don't match `query` (nil: no row in sight).
      @MainActor func unmatched(_ query: String) -> [String]? {
        let ids = UIAnchors.ids(prefix: prefix, in: w).map { String($0.dropFirst(prefix.count)) }
        guard !ids.isEmpty else { return nil }
        return ids.filter { id in
          guard let command = commands[id] else { return false }
          let haystack = (command.row.title + " " + (command.row.keywords ?? "") + " " + command.shortcutStrings.joined(separator: " ")).lowercased()
          return !haystack.split(separator: " ").contains { $0.hasPrefix(query) }
        }
      }
      try? await ctx.waitUntil("only rows matching \"close\" show", timeout: 2) { unmatched("close")?.isEmpty == true }
      ctx.expect(unmatched("close")?.isEmpty == true, "only rows matching \"close\" show", "also shown: \(unmatched("close")?.joined(separator: ", ") ?? "no rows")")
      _ = ctx.capture(w, "shortcuts-search-typed")
      // Its ✕ empties the field, which keeps the keys, and the next words land as the first did.
      await E2EInput.click(at: NSPoint(x: field.maxX - 14, y: field.midY), in: w)
      try? await ctx.waitUntil("the ✕ empties the field", timeout: 2) { typed() == "" }
      ctx.expect(typed() == "", "the ✕ empties the field and it keeps the keys", "the field has \(typed().map { "\"\($0)\"" } ?? "no keys")")
      await E2EInput.type("page", in: w, interval: 0.15)
      try? await ctx.waitUntil("\"page\" in the field", timeout: 2) { typed() == "page" }
      ctx.expect(typed() == "page", "typing again after the ✕ lands", "the field has \(typed().map { "\"\($0)\"" } ?? "no keys")")
      try? await ctx.waitUntil("only rows matching \"page\" show", timeout: 2) { unmatched("page")?.isEmpty == true }
      ctx.expect(unmatched("page")?.isEmpty == true, "only rows matching \"page\" show", "also shown: \(unmatched("page")?.joined(separator: ", ") ?? "no rows")")
      // The keys of a page of rows, for the look (the field emptied, the list scrolled past the Options group).
      if let list = UIAnchors.frame("preferences.shortcuts.list", in: w) {
        await E2EInput.click(at: NSPoint(x: field.maxX - 14, y: field.midY), in: w)
        await E2EInput.smoothScroll(dy: -420, at: NSPoint(x: list.midX, y: list.midY), in: w, duration: 0.3)
        await ctx.sleep(0.5)
        _ = ctx.capture(w, "shortcuts-keycaps")
      }
    }

    // ⌘Q quits before any shortcut runs, so a command recorded on it never ran. The recording refuses it and says why
    // (the key itself: `KeyEventPipelineTests.testRecordingRefusesTheQuitKeys`; here the popover and the store in the app).
    s.test("shortcuts: recording ⌘Q in Settings › Shortcuts is refused, says why and keeps the command's keys", requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      let store = env.shortcuts
      let saved = env.settings.settings
      let appearance = NSApp.appearance
      ctx.onCleanup {
        env.keyboard.recording = nil
        env.modals.dismiss()
        env.settings.settings = saved
        store.rebuild()
        NSApp.appearance = appearance
      }
      NSApp.appearance = NSAppearance(named: .aqua)
      let own = Shortcut("u", [.command, .option])
      store.setShortcuts([own], for: .deleteWorkspace)
      for quit in [Shortcut("q", .command), Shortcut("q", [.command, .option])] {
        store.update(quit, replacing: own, for: .deleteWorkspace)
        ctx.expect(store.shortcuts(for: .deleteWorkspace) == [own], "\(store.glyphs(for: quit)) isn't saved")
      }

      env.modals.present(.accountPreferences(.shortcuts))
      try await ctx.waitUntil("the Shortcuts list", timeout: 5) { UIAnchors.frame("preferences.shortcuts.list", in: w) != nil }
      let list = try ctx.unwrap(UIAnchors.frame("preferences.shortcuts.list", in: w), "the list")
      let rowAnchor = "preferences.shortcuts.row.\(CommandID.deleteWorkspace.rawValue)"
      @MainActor func rowInSight() -> NSRect? {
        UIAnchors.frame(rowAnchor, in: w).flatMap { list.insetBy(dx: -1, dy: 1).contains($0) ? $0 : nil }
      }
      for _ in 0..<40 where rowInSight() == nil {
        await E2EInput.smoothScroll(dy: -(list.height / 3), at: NSPoint(x: list.midX, y: list.midY), in: w, duration: 0.15)
        await ctx.sleep(0.1)
      }
      try await ctx.waitUntil("Delete workspace's row in sight", timeout: 2) { rowInSight() != nil }
      @MainActor func popover() -> NSWindow? { NSApp.windows.first { $0 !== w && $0.isVisible && $0.className.contains("Popover") } }
      // The popover is a window of its own (a capture of the main window leaves it out).
      @MainActor func capturePopover(_ name: String) { if let popover = popover() { _ = ctx.capture(popover, name) } }

      // Recording the row's keys; ⌘Q pressed (what the pipeline does with it: noted, and the recording goes on).
      env.keyboard.recording = (.deleteWorkspace, own)
      try await ctx.waitUntil("the Recording shortcut popover", timeout: 3) { popover() != nil }
      await ctx.sleep(0.4)
      capturePopover("shortcuts-recording-popover")
      let recordingHeight = popover()?.frame.height
      ctx.expect(popover().flatMap { UIAnchors.frame("preferences.shortcuts.refused", in: $0) } == nil, "no refusal before a refused key")
      env.keyboard.recordingRefused = Shortcut("q", .command)
      try await ctx.waitUntil("the popover says ⌘Q quits Dew", timeout: 3) {
        popover().flatMap { UIAnchors.frame("preferences.shortcuts.refused", in: $0) } != nil
      }
      await ctx.sleep(0.4)
      capturePopover("shortcuts-cmd-q-refused-popover")
      // The popover grows by the note (in the slot under the title, 8 below it), so the padding under it is the padding over
      // the title; kept its first size, the note was squeezed against its bottom edge.
      if let before = recordingHeight, let popover = popover(), let note = UIAnchors.frame("preferences.shortcuts.refused", in: popover) {
        ctx.expect(popover.frame.height >= before + note.height - 0.5, "the popover grows by the note",
                   "\(before) → \(popover.frame.height), note \(note.height)")
      }
      _ = ctx.capture(w, "shortcuts-cmd-q-refused")
      ctx.expect(store.shortcuts(for: .deleteWorkspace) == [own], "the command keeps its keys")
      // Esc (or any key taken) ends the recording, and the note with it.
      env.keyboard.recording = nil
      ctx.expect(env.keyboard.recordingRefused == nil, "the note goes with the recording")
    }

    // Search from anywhere (⌥⌘N) is an ordinary command inside Dew. Another command given its keys
    // shows the clash on both rows, and its recorder refuses keys other apps couldn't keep (a hot key takes its keys from
    // every app: J could no longer be typed anywhere), saying so in the popover.
    s.test("shortcuts: Search from anywhere's keys clash like any command's, and its recorder refuses keys other apps need",
           requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      let store = env.shortcuts
      let saved = env.settings.settings
      let appearance = NSApp.appearance
      ctx.onCleanup {
        env.keyboard.recording = nil
        env.modals.dismiss()
        env.settings.settings = saved
        store.rebuild()
        NSApp.appearance = appearance
      }
      NSApp.appearance = NSAppearance(named: .aqua)
      let anywhere = Shortcut("n", [.command, .option])
      ctx.expectEqual(store.shortcuts(for: .searchFromAnyApp), [anywhere], "⌥⌘N")
      ctx.expectEqual(store.shortcuts(for: .newWindow), [Shortcut("n", .command)], "New Window is ⌘N")

      // ⌥⌘N pressed in the browser window, in both styles: its own Lazy Search, not the bar over other apps; pressed
      // again with Lazy Search's field taking the keys, it closes. (A mini-window has no key window in a background run:
      // its floating bar is KeyEventPipelineTests'.)
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      for mode in [ShortcutMappingMode.modern, .classic] {
        env.setMappingMode(mode)
        env.modals.dismiss()
        try await ctx.waitUntil("nothing open (\(mode))", timeout: 3) { env.modals.modal == nil }
        await E2EInput.press("n", modifiers: [.command, .option], in: w)
        try await ctx.waitUntil("⌥⌘N: the window's Lazy Search (\(mode))", timeout: 3) { system.currentLazySearchModel != nil }
        ctx.expect(env.modals.modal?.isLazySearch == true && env.modals.modal?.isQuickSearch != true && !delegate.quickSearch.isShown,
                   "the window's own, not the floating bar (\(mode))")
        try await ctx.waitUntil("its field has the keys (\(mode))", timeout: 3) { w.firstResponder is NSTextView }
        await E2EInput.press("n", modifiers: [.command, .option], in: w)
        try await ctx.waitUntil("⌥⌘N again closes it (\(mode))", timeout: 3) { env.modals.modal == nil }
      }
      env.setMappingMode(saved.shortcutMappingMode)
      store.setShortcuts([anywhere], for: .deleteWorkspace)
      ctx.expectEqual(store.commands(sharing: anywhere, with: .deleteWorkspace), [.searchFromAnyApp], "⌥⌘N is Search from anywhere's too")

      env.modals.present(.accountPreferences(.shortcuts))
      try await ctx.waitUntil("the Shortcuts list", timeout: 5) { UIAnchors.frame("preferences.shortcuts.list", in: w) != nil }
      let list = try ctx.unwrap(UIAnchors.frame("preferences.shortcuts.list", in: w), "the list")
      @MainActor func inSight(_ id: CommandID) -> NSRect? {
        UIAnchors.frame("preferences.shortcuts.row.\(id.rawValue)", in: w).flatMap { list.insetBy(dx: -1, dy: 1).contains($0) ? $0 : nil }
      }
      @MainActor func scroll(to id: CommandID, _ name: String) async throws {
        // Down the list, then back up if it's above where the list is.
        for dy in [-(list.height / 3), list.height / 3] {
          for _ in 0..<40 where inSight(id) == nil {
            await E2EInput.smoothScroll(dy: dy, at: NSPoint(x: list.midX, y: list.midY), in: w, duration: 0.15)
            await ctx.sleep(0.1)
          }
        }
        try await ctx.waitUntil("\(name)'s row in sight", timeout: 2) { inSight(id) != nil }
      }
      try await scroll(to: .deleteWorkspace, "Delete workspace")
      await ctx.sleep(0.4)
      ctx.expect(UIAnchors.frame("preferences.shortcuts.clash.\(CommandID.deleteWorkspace.rawValue)", in: w) != nil,
                 "Delete workspace's row names Search from anywhere")
      _ = ctx.capture(w, "shortcuts-anywhere-clash")
      try await scroll(to: .searchFromAnyApp, "Search from anywhere")
      await ctx.sleep(0.4)
      ctx.expect(UIAnchors.frame("preferences.shortcuts.clash.\(CommandID.searchFromAnyApp.rawValue)", in: w) != nil,
                 "Search from anywhere's row names Delete workspace")
      store.resetToDefault(.deleteWorkspace)

      // Recording Search from anywhere's keys: J pressed (what the pipeline does with a refused key: noted, recording on).
      @MainActor func popover() -> NSWindow? { NSApp.windows.first { $0 !== w && $0.isVisible && $0.className.contains("Popover") } }
      env.keyboard.recording = (.searchFromAnyApp, anywhere)
      try await ctx.waitUntil("the Recording shortcut popover", timeout: 3) { popover() != nil }
      env.keyboard.recordingRefused = Shortcut("j")
      try await ctx.waitUntil("the popover says why J can't be its key", timeout: 3) {
        popover().flatMap { UIAnchors.frame("preferences.shortcuts.refused", in: $0) } != nil
      }
      await ctx.sleep(0.4)
      if let popover = popover() { _ = ctx.capture(popover, "shortcuts-anywhere-refused-popover") }
      ctx.expectEqual(store.refusal(Shortcut("j"), for: .searchFromAnyApp), "Add ⌘, ⌥ or ⌃, so other apps keep their keys.", "the reason")
      for refused in [Shortcut("j"), Shortcut(.space), Shortcut("k", .shift), Shortcut(.escape, [.command, .option])] {
        store.update(refused, replacing: anywhere, for: .searchFromAnyApp)
      }
      ctx.expectEqual(store.shortcuts(for: .searchFromAnyApp), [anywhere], "none of them saved")
      env.keyboard.recording = nil
      try await ctx.waitUntil("the popover closes with the recording", timeout: 3) { popover() == nil }
      store.update(Shortcut("l", .option), replacing: anywhere, for: .searchFromAnyApp)
      ctx.expectEqual(store.searchFromAnyAppShortcut.map { [$0] } ?? [], store.settings.settings.searchFromAnyApp ? [Shortcut("l", .option)] : [],
                      "⌥L is fine: it has ⌥")
    }

    // On Classic with single keys off, New incognito workspace's ⇧W showed as two square caps
    // beside ⌃W and ⇧⌘N, more prominent than its neighbours, and nothing said it was off. It's the same chip, dimmed,
    // and says why on hover. Foreground: a tooltip shows only while Dew is the active app (`DewToolTipAnchor`).
    s.test("shortcuts: an off key in Settings › Shortcuts is dimmed and says why on hover", requires: [.shellDriver, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      try await ctx.env.ensureForeground(w)
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      let store = env.shortcuts
      let saved = env.settings.settings
      let appearance = NSApp.appearance
      ctx.onCleanup {
        env.modals.dismiss()
        env.settings.settings = saved
        store.rebuild()
        NSApp.appearance = appearance
      }
      NSApp.appearance = NSAppearance(named: .aqua)
      if store.mappingMode != .classic { env.setMappingMode(.classic) }
      env.settings.settings.enableSingleKeyShortcuts = false
      store.resetToDefault(.createPrivateWorkspace)
      let keys = store.shortcuts(for: .createPrivateWorkspace)
      let shiftW = Shortcut("w", .shift)
      let offIndex = try ctx.unwrap(keys.firstIndex(of: shiftW), "⇧W is New incognito workspace's on Classic")
      let onIndex = try ctx.unwrap(keys.firstIndex(of: Shortcut("w", .control)), "⌃W is too")
      let reason = try ctx.unwrap(store.offReason(shiftW), "⇧W is off with single keys off")
      ctx.expect(store.offReason(keys[onIndex]) == nil, "⌃W works")

      env.modals.present(.accountPreferences(.shortcuts))
      try await ctx.waitUntil("the Shortcuts list", timeout: 5) { UIAnchors.frame("preferences.shortcuts.list", in: w) != nil }
      let list = try ctx.unwrap(UIAnchors.frame("preferences.shortcuts.list", in: w), "the list")
      let rowAnchor = "preferences.shortcuts.row.\(CommandID.createPrivateWorkspace.rawValue)"
      @MainActor func rowInSight() -> NSRect? {
        UIAnchors.frame(rowAnchor, in: w).flatMap { list.insetBy(dx: -1, dy: 1).contains($0) ? $0 : nil }
      }
      for _ in 0..<40 where rowInSight() == nil {
        await E2EInput.smoothScroll(dy: -(list.height / 3), at: NSPoint(x: list.midX, y: list.midY), in: w, duration: 0.15)
        await ctx.sleep(0.1)
      }
      try await ctx.waitUntil("New incognito workspace's row in sight", timeout: 2) { rowInSight() != nil }
      // Off the row first, so it draws as it does at rest.
      await E2EInput.hover(to: NSPoint(x: list.midX, y: list.maxY + 4), in: w)
      await ctx.sleep(0.5)
      let row = try ctx.unwrap(rowInSight(), "New incognito workspace's row")
      // The row cut from our own window's capture, with the tooltip's window drawn where it is: no screen capture, so it
      // works in background mode and raises no Screen Recording prompt.
      @MainActor func captureRow(_ name: String, tip: NSWindow? = nil) {
        guard !E2EPrivacy.enabled || E2EPrivacy.keepsCaptures, let full = E2ECapture.windowImage(w) else { ctx.log("\(name): no image"); return }
        let scale = CGFloat(full.width) / w.frame.width
        let tipRect = tip.map { $0.frame.offsetBy(dx: -w.frame.minX, dy: -w.frame.minY) }
        let region = row.insetBy(dx: -8, dy: -12).union(tipRect ?? .null).integral
        let tipImage = tip.flatMap { E2ECapture.windowImage($0) }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let gc = CGContext(data: nil, width: Int(region.width * scale), height: Int(region.height * scale), bitsPerComponent: 8,
                                 bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        gc.draw(full, in: CGRect(x: -region.minX * scale, y: -region.minY * scale, width: w.frame.width * scale, height: w.frame.height * scale))
        if let tipImage, let tipRect {
          gc.draw(tipImage, in: CGRect(x: (tipRect.minX - region.minX) * scale, y: (tipRect.minY - region.minY) * scale,
                                       width: tipRect.width * scale, height: tipRect.height * scale))
        }
        if let image = gc.makeImage(), let png = E2ECapture.pngData(image) {
          ctx.attach(png, name: "\(name).png", allowedWhenPrivate: E2EPrivacy.keepsCaptures)
        }
      }
      captureRow("shortcuts-off-key-row")

      @MainActor func shown() -> DewToolTipWindow? {
        w.childWindows?.compactMap { $0 as? DewToolTipWindow }.first { $0.isVisible && $0.alphaValue > 0.9 }
      }
      // Onto the row first: its hover brings in the remove buttons, which move the keys left.
      await E2EInput.hover(to: NSPoint(x: row.minX + 40, y: row.midY), in: w)
      await ctx.sleep(0.5)
      let chip = try ctx.unwrap(UIAnchors.frame("preferences.shortcuts.keys.\(CommandID.createPrivateWorkspace.rawValue).\(offIndex)", in: w),
                                "⇧W's chip")
      await E2EInput.hover(to: NSPoint(x: chip.midX, y: chip.midY), in: w)
      do {
        try await ctx.waitUntil("hovering ⇧W says it's off and why", timeout: 3) { shown()?.rows.first?.title == reason }
      } catch {
        // Recorded as a failure; the capture still shows what the row drew.
        ctx.log("no tooltip: \(shown()?.rows.first?.title ?? "none"); last refusal \(DewToolTipCenter.shared.lastRefusal)")
      }
      await ctx.sleep(0.3)
      captureRow("shortcuts-off-key-tooltip", tip: shown())

      // A working key says nothing on hover.
      let onChip = try ctx.unwrap(UIAnchors.frame("preferences.shortcuts.keys.\(CommandID.createPrivateWorkspace.rawValue).\(onIndex)", in: w),
                                  "⌃W's chip")
      await E2EInput.hover(to: NSPoint(x: onChip.midX, y: onChip.midY), in: w)
      try await ctx.waitUntil("⇧W's tooltip goes", timeout: 2) { shown()?.rows.first?.title != reason }
      await ctx.sleep(0.8)
      ctx.expect(shown() == nil, "no tooltip on ⌃W", shown()?.rows.first?.title ?? "")

      // Single keys on, "Always the website": ⇧W still never runs while a page has the keyboard, and its chip says so
      // (`ShortcutStore.isOffOverPages`); ⌃W runs after the page, and stays as it is.
      env.settings.settings.enableSingleKeyShortcuts = true
      env.settings.settings.shortcutPreference = .preferWebsite
      let overPages = try ctx.unwrap(store.offReason(shiftW, for: .createPrivateWorkspace), "⇧W is off over pages")
      ctx.expect(overPages.hasPrefix("Off while a page has the keyboard"), "the reason says where it's off", overPages)
      ctx.expect(store.offReason(keys[onIndex], for: .createPrivateWorkspace) == nil, "⌃W works")
      await E2EInput.hover(to: NSPoint(x: list.midX, y: list.maxY + 4), in: w)
      await ctx.sleep(0.5)
      captureRow("shortcuts-off-over-pages-row")
      await E2EInput.hover(to: NSPoint(x: row.minX + 40, y: row.midY), in: w)
      await ctx.sleep(0.5)
      let pageChip = try ctx.unwrap(UIAnchors.frame("preferences.shortcuts.keys.\(CommandID.createPrivateWorkspace.rawValue).\(offIndex)", in: w),
                                    "⇧W's chip")
      await E2EInput.hover(to: NSPoint(x: pageChip.midX, y: pageChip.midY), in: w)
      try await ctx.waitUntil("hovering ⇧W says it's off over pages", timeout: 3) { shown()?.rows.first?.title == overPages }
      await ctx.sleep(0.3)
      captureRow("shortcuts-off-over-pages-tooltip", tip: shown())
    }
  }
}

/// A heartbeat from the main thread, checked on a thread of its own: an update that never returns can't time out in the
/// test (it runs on the main thread too), so past `stallLimit` seconds the watchdog samples the main thread for 2 s
/// (`MainThreadSampler`, `stall-sample.json`), writes the step it was on (`watchdog.txt`, after the steps' `note`s) and
/// ends the app; `longest` is the longest gap since `resetLongest`.
final class MainThreadWatchdog: @unchecked Sendable {
  private let lock = NSLock()
  private let stallLimit: TimeInterval
  private let output: URL
  private let sampler: MainThreadSampler
  private var notes: [String] = []
  private var beat = ProcessInfo.processInfo.systemUptime
  private var _longest: TimeInterval = 0
  private var _step = ""
  private var running = false
  private var timer: Timer?

  @MainActor init(stallLimit: TimeInterval, output: URL) {
    self.stallLimit = stallLimit
    self.output = output
    sampler = MainThreadSampler()
  }

  /// A line for `watchdog.txt`, written as it comes so a run the watchdog ends keeps it.
  func note(_ line: String) {
    let text = lock.withLock { notes.append(line); return notes.joined(separator: "\n") + "\n" }
    try? text.write(to: output.appendingPathComponent("watchdog.txt"), atomically: true, encoding: .utf8)
  }

  var step: String {
    get { lock.withLock { _step } }
    set { lock.withLock { _step = newValue } }
  }
  var longest: TimeInterval { lock.withLock { max(_longest, ProcessInfo.processInfo.systemUptime - beat) } }
  func resetLongest() { lock.withLock { _longest = 0; beat = ProcessInfo.processInfo.systemUptime } }

  @MainActor func start() {
    lock.withLock { running = true; beat = ProcessInfo.processInfo.systemUptime }
    // Common modes: the beat goes on while a scroll or a menu tracks.
    let timer = Timer(timeInterval: 0.02, repeats: true) { [weak self] _ in self?.tick() }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
    Thread.detachNewThread { [self] in
      while lock.withLock({ running }) {
        Thread.sleep(forTimeInterval: 0.25)
        let (gap, step) = lock.withLock { (ProcessInfo.processInfo.systemUptime - beat, _step) }
        if gap > stallLimit {
          sampler.start()
          Thread.sleep(forTimeInterval: 2)
          sampler.stop()
          try? sampler.report().write(to: output.appendingPathComponent("stall-sample.json"))
          let line = "E2E watchdog: the main thread hasn't answered for \(Int(gap)) s during \"\(step)\"; ending the app"
          note(line)
          FileHandle.standardError.write(Data((line + "\n").utf8))
          _exit(97)
        }
      }
    }
  }

  @MainActor func stop() {
    lock.withLock { running = false }
    timer?.invalidate()
    timer = nil
  }

  private func tick() {
    lock.withLock {
      let now = ProcessInfo.processInfo.systemUptime
      _longest = max(_longest, now - beat)
      beat = now
    }
  }
}
