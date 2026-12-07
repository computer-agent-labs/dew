#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The number shortcuts with real keys (part of the `cmd` suite): a workspace's number (⌘1… in Modern, ⌃1… in Classic)
/// goes to that workspace from any workspace, with the keyboard in a page or in a page's field (a ⌃ digit a page's field
/// passed on never ran before); a page's number (Classic's ⌘1…) goes to that page over the ⌘T box or a floating Lazy
/// Search bar, which goes.
/// Where the keyboard is when a number is pressed: a page, or a field of the page being typed in.
private enum NumberKeyHolder: String, CaseIterable { case page, field }

extension CommandTrackSuites {
  static func numberShortcutTests(_ s: E2ESuite) {
    let web: Set<E2ERequirement> = [.shellDriver, .commandDriver, .fixtures, .realEngine]

    s.test("number keys: a workspace's number goes to it from every workspace, from a page and from a page's field, in Modern and Classic",
           timeout: 240, requires: web.union([.foreground])) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = system.env
      let savedMode = env.shortcuts.mappingMode
      ctx.onCleanup {
        env.modals.dismiss()
        env.setMappingMode(savedMode)
      }
      let typing = try ctx.fixture("/keyboard/typing.html")
      var ours: [String] = []
      for name in ["one", "two", "three"] {
        let tree = try await ctx.workspace(d, "numbers \(name)", tree: [(name, [])], urls: [typing])
        ours.append(tree.ws)
      }
      let numbered = app.numberedWorkspaceIDs.map(\.uuidString)
      ctx.log("numbered: \(numbered.count), ours at \(ours.map { numbered.firstIndex(of: $0) ?? -1 })")
      let targets = [0] + ours.compactMap { numbered.firstIndex(of: $0) }.filter { $0 < 9 && $0 != 0 }
      try ctx.require(targets.count == ours.count + 1, "our workspaces have numbers", "\(targets)")

      @MainActor func hold(_ holder: NumberKeyHolder) async throws {
        let ws = try ctx.unwrap(app.currentWorkspace, "a workspace")
        let tab = try ctx.unwrap(app.mainPaneTab, "\(ws.displayTitle): its page")
        let b = try ctx.unwrap(d.e2eBrowser(tabID: tab.id.uuidString), "page browser")
        _ = try await ctx.waitForJS(b, "document.readyState === 'complete'", timeout: 10)
        switch holder {
        case .page:
          app.setKeyboardFocus(.primary)
          _ = try await ctx.waitForJS(b, "(document.activeElement && document.activeElement.blur(), true)", timeout: 5)
        case .field:
          app.setKeyboardFocus(.primary)
          _ = try await ctx.waitForJS(b, "(() => { const f = document.querySelector('input, textarea') || document.body.appendChild(document.createElement('input')); f.focus(); return document.activeElement === f })()", timeout: 5)
        }
        await ctx.sleep(0.25)
      }

      for mode in [ShortcutMappingMode.modern, .classic] {
        env.setMappingMode(mode)
        var misses: [String] = []
        for holder in NumberKeyHolder.allCases {
          for from in ours {
            for target in targets where numbered[target] != from {
              await d.e2eSelectWorkspace(id: from)
              try await ctx.waitUntil("in \(from)", timeout: 3) { d.e2eCurrentWorkspaceID() == from }
              try await hold(holder)
              let key = try ctx.unwrap(env.shortcuts.shortcuts(for: .goToWorkspace(target)).first, "\(mode): a key for \(target + 1)")
              await LagInput.press(key, in: w)
              let arrived = await ctx.poll(timeout: 2) { d.e2eCurrentWorkspaceID() == numbered[target] }
              if !arrived {
                ctx.log("miss \(mode) \(holder.rawValue) \(key.glyphDescription): \(system.monitor.resolver.snapshot(for: w)), ran \(env.lastExecutedCommandID?.rawValue ?? "-")")
                misses.append("\(holder.rawValue) #\(numbered.firstIndex(of: from)! + 1)→\(key.glyphDescription) stayed on #\((d.e2eCurrentWorkspaceID().flatMap { numbered.firstIndex(of: $0) } ?? -2) + 1)")
              }
            }
          }
        }
        ctx.expect(misses.isEmpty, "\(mode): every number reaches its workspace", misses.joined(separator: "; "))
      }
    }

    s.test("number keys: with the ⌘T box or a floating Lazy Search bar open, a page's number goes to that page and the box goes",
           timeout: 120, requires: web.union([.foreground])) { ctx in
      let (d, w, _) = try await ctx.commandTrackShell()
      let c = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = system.env
      let savedMode = env.shortcuts.mappingMode
      ctx.onCleanup {
        env.modals.dismiss()
        env.setMappingMode(savedMode)
      }
      env.setMappingMode(.classic)
      let tree = try await ctx.workspace(d, "page numbers", tree: [("a", []), ("b", []), ("c", []), ("d", [])])
      let ws = try ctx.unwrap(UUID(uuidString: tree.ws), "workspace id")
      try await ctx.clickRow(d, w, tree["a"])
      try await ctx.waitUntil("page a in front", timeout: 3) { app.mainPaneTab?.id.uuidString == tree["a"] }

      // Each way a box comes up, then a page's number with its field typing.
      let boxes: [(String, CommandID)] = [("⌘T", .newPage), ("quick search", .lazySearch)]
      var misses: [String] = []
      for (index, (name, command)) in boxes.enumerated() {
        env.modals.dismiss()
        try await ctx.waitUntil("\(name): nothing open", timeout: 3) { !c.e2eIsCommandBarOpen }
        app.goToTab(try ctx.unwrap(UUID(uuidString: tree["a"]), "a"))
        await ctx.sleep(0.3)
        let open = try ctx.unwrap(env.shortcuts.shortcuts(for: command).first { $0.modifiers.contains(.command) }, "\(name)'s key")
        await LagInput.press(open, in: w)
        try await ctx.waitUntil("\(name): the box opens", timeout: 3) { c.e2eIsCommandBarOpen }
        try await ctx.waitUntil("\(name): its field has the keys", timeout: 3) { w.firstResponder is NSTextView }
        await E2EInput.type("zz", in: w)
        await ctx.sleep(0.3)
        let place = 1 + index
        let pages = env.context.visiblePageIDs(inWorkspace: ws, side: false)
        let target = pages[place]
        let key = try ctx.unwrap(env.shortcuts.shortcuts(for: .goToPage(place)).first, "page \(place + 1)'s key")
        await LagInput.press(key, in: w)
        let switched = await ctx.poll(timeout: 2) { app.mainPaneTab?.id == target }
        let closed = await ctx.poll(timeout: 2) { !c.e2eIsCommandBarOpen }
        ctx.capture(w, "number-keys-\(index)")
        if !switched || !closed {
          misses.append("\(name) then \(key.glyphDescription): switched \(switched), box closed \(closed)")
        }
      }
      ctx.expect(misses.isEmpty, "a page's number wins over the box", misses.joined(separator: "; "))
    }
  }
}
