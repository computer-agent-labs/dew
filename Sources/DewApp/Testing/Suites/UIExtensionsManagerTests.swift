#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

private final class Loaded { var ids: [String] = [] }

/// The Extensions panel (⌥E): "+" offers the Chrome Web Store and,
/// under a divider, Load unpacked; an empty panel offers the Web Store alone; the tiles sit about
/// three a row with their pin on the tile, Passwords and the ad blocker on the grid's first two columns (a lone ad blocker
/// on the first).
extension UISuites {
  func addExtensionsManagerTests(_ s: E2ESuite) {
    s.test("extensions panel: + offers the Chrome Web Store and Load unpacked, an empty panel offers the Web Store, and tiles sit three a row with the pin on the tile",
           timeout: 120, requires: [.shellDriver, .realEngine]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.extensions, "extensions system")
      let model = system.model
      let panel = app.rightPanel
      let (wasType, wasShowing, wasWidth) = (panel.sideViewType, panel.showing, panel.width)
      let root = FileManager.default.temporaryDirectory.appendingPathComponent("dew-e2e-tiles-\(UUID().uuidString)", isDirectory: true)
      let box = Loaded()
      ctx.onCleanup {
        for id in box.ids { try? await model.uninstall(id) }
        model.dismissNewExtension()
        try? FileManager.default.removeItem(at: root)
        panel.showing = false
        panel.sideViewType = wasType
        if wasShowing {
          panel.width = wasWidth
          panel.showing = true
        }
      }

      try await ctx.waitUntil("Dew has the engine's list", timeout: 15) { ctx.engine.extensions.isInstalledListCurrent }
      model.reloadInstalled()
      panel.width = RightPanelState.initialWidth
      panel.sideViewType = .extensions
      panel.showing = true
      let add = try await ctx.visibleControl("extensions.add", in: w, "the panel's +")

      try await ctx.step("nothing installed: a line and the Chrome Web Store, no Load unpacked, no empty drop zones") {
        guard model.installed.isEmpty else {
          ctx.log("skipped: \(model.installed.count) already installed in this profile")
          return
        }
        _ = try await ctx.visibleControl("extensions.empty.webStore", in: w, "the empty panel's Chrome Web Store")
        ctx.expect(E2EViewFrames.frame("extensions.empty.loadUnpacked", in: w) == nil, "no Load unpacked there")
        ctx.expect(E2EViewFrames.frame("extension.section.global", in: w) == nil, "no drop zones")
        _ = ctx.capture(w, "extensions-empty")
      }

      try await ctx.step("+ opens a menu of the Chrome Web Store, a divider and Load unpacked, and dew lists the same") {
        let point = NSPoint(x: add.midX, y: add.midY)
        let listed = DewBackgroundMenus.items(at: point, in: w)?.map(\.title)
        ctx.expectEqual(listed, ["Chrome Web Store", "Load unpacked"], "what dew ui click lists")
        let menus = E2EMenuWatch()
        defer { menus.stop() }
        let before = menus.opened.count
        await E2EInput.click(at: point, in: w)
        try await ctx.waitUntil("+ opens its menu", timeout: 2) { menus.opened.count > before }
        let menu = try ctx.unwrap(menus.opened.last, "the + menu")
        ctx.expectEqual(menu.items.map { $0.isSeparatorItem ? "—" : $0.title }, ["Chrome Web Store", "—", "Load unpacked"],
                        "its items, a divider between")
        ctx.expect(panel.sideViewType == .extensions && panel.showing, "the panel stays as it was: no other page")
        let closed = menus.closed
        menu.cancelTracking()
        try await ctx.waitUntil("the menu closes", timeout: 2) { menus.closed > closed }
      }

      try await ctx.step("five installed: three a row in the panel's usual width, each pin inside its tile") {
        for n in 1...5 {
          let folder = root.appendingPathComponent("tile\(n)", isDirectory: true)
          try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
          try Data(#"{"manifest_version": 3, "name": "E2E Tile \#(n)", "version": "1.0"}"#.utf8)
            .write(to: folder.appendingPathComponent("manifest.json"))
          let id = try await ctx.engine.extensions.loadUnpacked(at: folder)
          box.ids.append(id)
        }
        let loaded = box.ids
        model.reloadInstalled()
        model.dismissNewExtension()
        try await ctx.waitUntil("Dew lists the five", timeout: 10) { loaded.allSatisfy { id in model.info(id) != nil } }
        for id in loaded { model.move(id, to: .global, from: system.currentWorkspaceID) }
        try await ctx.waitUntil("their tiles", timeout: 5) {
          loaded.allSatisfy { E2EViewFrames.frame("extension.tile.\($0)", in: w) != nil }
        }
        await ctx.sleep(0.4)
        let zone = try ctx.unwrap(E2EViewFrames.frame("extension.section.global", in: w), "Active everywhere")
        let tiles = model.globallyActive().compactMap { E2EViewFrames.frame("extension.tile.\($0.id)", in: w) }
          .filter { zone.insetBy(dx: -1, dy: -1).contains($0) }
        let rows = Dictionary(grouping: tiles) { Int($0.minY.rounded()) }.values.map(\.count)
        ctx.log("zone \(zone), tiles \(tiles.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))×\(Int($0.height))" }), rows \(rows)")
        ctx.expectEqual(rows.max(), 3, "three tiles a row (zone \(Int(zone.width)) wide)")
        ctx.expect(tiles.allSatisfy { $0.width >= ExtensionsManager.tileMinWidth - 1 && $0.width <= ExtensionsManager.tileMaxWidth + 1 },
                   "each tile about a third of the panel", "\(tiles.map(\.width))")
        for id in loaded {
          let tile = try ctx.unwrap(E2EViewFrames.frame("extension.tile.\(id)", in: w), "tile \(id)")
          let pin = try ctx.unwrap(E2EViewFrames.frame("extension.tile.pin.\(id)", in: w), "pin \(id)")
          ctx.expect(tile.contains(pin), "the pin is inside its tile", "tile \(tile), pin \(pin)")
          ctx.expect(abs(tile.maxX - pin.maxX) < 8, "in its trailing corner", "tile \(tile), pin \(pin)")
        }
        _ = ctx.capture(w, "extensions-tiles")

        // The pin still pins.
        let first = loaded[0]
        let pin = try ctx.unwrap(E2EViewFrames.frame("extension.tile.pin.\(first)", in: w), "the first pin")
        let wasPinned = model.isPinned(first, in: system.currentWorkspaceID)
        await E2EInput.click(at: NSPoint(x: pin.midX, y: pin.midY), in: w)
        try await ctx.waitUntil("its pin toggles it", timeout: 2) { model.isPinned(first, in: system.currentWorkspaceID) != wasPinned }
        model.setPinned(first, in: system.currentWorkspaceID, pinned: wasPinned)

        // Unpinned, with the pointer away from every tile: its glyph hidden, the pin still a named button VoiceOver finds
        // and presses.
        model.setPinned(first, in: system.currentWorkspaceID, pinned: false)
        ctx.onCleanup { model.setPinned(first, in: system.currentWorkspaceID, pinned: wasPinned) }
        await E2EInput.hover(to: NSPoint(x: 8, y: 8), in: w)
        await ctx.sleep(0.4)
        // The tag is a probe inside the pin (`ViewAnchors.place`): the pin is its superview.
        let pinView = try ctx.unwrap(E2EViewFrames.tagged("extension.tile.pin.\(first)", in: w)?.view.superview, "the first pin's view")
        ctx.expect(AccessibilityFixes.isDrawn(pinView) && pinView.isAccessibilityElement(), "the unpinned pin stays a VoiceOver element at rest")
        ctx.expect(pinView.accessibilityLabel()?.hasPrefix("Pin ") == true, "named Pin", pinView.accessibilityLabel() ?? "none")
        ctx.expect(pinView.accessibilityPerformPress(), "VoiceOver's press runs it")
        try await ctx.waitUntil("VoiceOver's press pins it", timeout: 2) { model.isPinned(first, in: system.currentWorkspaceID) }
        model.setPinned(first, in: system.currentWorkspaceID, pinned: wasPinned)
      }

      try await ctx.step("Passwords and the ad blocker on the grid's first two columns at any width with two or more, each tile the grid's size, a lone ad blocker on the first; stacked in one column") {
        let (pm, blocker) = (box.ids[3], box.ids[4])  // the grid below keeps three or more
        let (pmBefore, blockerBefore) = (model.settings.defaultPasswordManager, model.settings.defaultAdBlocker)
        ctx.onCleanup {
          model.setDefaultPasswordManager(pmBefore)
          model.setDefaultAdBlocker(blockerBefore)
        }
        model.setDefaultPasswordManager(pm)
        model.setDefaultAdBlocker(blocker)
        @MainActor func tiles() -> (NSRect, NSRect)? {
          guard let a = E2EViewFrames.frame("extension.tile.\(pm)", in: w), let b = E2EViewFrames.frame("extension.tile.\(blocker)", in: w) else { return nil }
          return (a, b)
        }
        /// The grid's first row of "Active everywhere", left to right.
        @MainActor func gridRow() throws -> [NSRect] {
          let zone = try ctx.unwrap(E2EViewFrames.frame("extension.section.global", in: w), "Active everywhere")
          let all = model.globallyActive().compactMap { E2EViewFrames.frame("extension.tile.\($0.id)", in: w) }
            .filter { zone.insetBy(dx: -1, dy: -1).contains($0) }
          let top = all.map(\.minY).max() ?? 0  // window coordinates: y grows upward
          return all.filter { abs($0.minY - top) < 2 }.sorted { $0.minX < $1.minX }
        }
        /// `name`'s title whole (its label as wide as its words need, not ellipsized) and inside the panel.
        @MainActor func expectTitleWhole(_ name: String, at label: String) throws -> NSRect {
          let zone = try ctx.unwrap(E2EViewFrames.frame("extension.section.global", in: w), "Active everywhere")
          let text = try ctx.unwrap(E2EViewFrames.frame("extension.sectionTitle.\(name)", in: w), "\(name)'s text")
          let whole = wrappingLabel(name, font: .systemFont(ofSize: 12, weight: .semibold), lines: 1).intrinsicContentSize.width
          ctx.expect(text.width >= whole - 0.5, "\(name) isn't cut off at \(label)", "\(text.width) for \(whole)")
          // The label's cell keeps 2 pt each side of the words, which may run past the panel's content.
          ctx.expect(text.minX >= zone.minX - 2.5 && text.maxX <= zone.maxX + 2.5, "\(name) inside the panel at \(label)", "\(text), zone \(zone)")
          return text
        }
        /// Passwords over the grid's first column and the ad blocker over its second, both a grid tile's size, and both titles
        /// whole, apart and in the panel.
        @MainActor func expectOnColumns(_ label: String) throws {
          let row = try gridRow()
          let zone = try ctx.unwrap(E2EViewFrames.frame("extension.section.global", in: w), "Active everywhere")
          let (a, b) = try ctx.unwrap(tiles(), "the default tiles at \(label)")
          let first = try ctx.unwrap(row.first, "a grid tile")
          let columns = ExtensionsManager.tileColumns(width: zone.width)
          let secondMinX = first.minX + first.width + ExtensionsManager.tileSpacing
          ctx.log("\(label): \(columns.count) columns; passwords \(a), ad blocker \(b), grid row \(row)")
          ctx.expect(abs(first.width - columns.width) < 0.5, "the grid's tiles its columns' width at \(label)", "\(first.width) vs \(columns.width)")
          ctx.expect(abs(a.minY - b.minY) < 2, "side by side at \(label)", "\(a) \(b)")
          ctx.expect(abs(a.minX - first.minX) < 0.5, "Passwords over the first column at \(label)", "\(a.minX) vs \(first.minX)")
          ctx.expect(abs(b.minX - secondMinX) < 0.5 && abs(b.minX - (row.dropFirst().first?.minX ?? secondMinX)) < 0.5,
                     "the ad blocker over the second column at \(label)", "\(b.minX) vs \(secondMinX)")
          for t in [a, b] {
            ctx.expect(abs(t.width - first.width) < 0.5 && abs(t.height - first.height) < 0.5, "a default tile the grid's size at \(label)",
                       "default \(t.size), grid \(first.size)")
          }
          let texts = try ["Passwords", "Ad blocker"].map { try expectTitleWhole($0, at: label) }
          ctx.expect(texts[0].maxX < texts[1].minX, "the titles apart at \(label)", "\(texts[0]) \(texts[1])")
        }
        /// Dew's own passwords (the usual default, no extension tile): the ad blocker alone on the grid's first column, its
        /// title whole; then Passwords back.
        @MainActor func expectAloneOnFirst(_ label: String) async throws {
          model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
          try await ctx.waitUntil("the ad blocker alone at \(label), the old password manager in the grid", timeout: 3) {
            guard let old = E2EViewFrames.frame("extension.tile.\(pm)", in: w), let zone = E2EViewFrames.frame("extension.section.global", in: w) else { return false }
            return zone.contains(old)
          }
          await ctx.sleep(0.3)
          let alone = try ctx.unwrap(E2EViewFrames.frame("extension.tile.\(blocker)", in: w), "the ad blocker's tile")
          let first = try ctx.unwrap(try gridRow().first, "the grid's first column")
          ctx.expect(abs(alone.minX - first.minX) < 0.5 && abs(alone.width - first.width) < 0.5,
                     "a lone ad blocker on the first column at \(label)", "\(alone) vs \(first)")
          let text = try expectTitleWhole("Ad blocker", at: label)
          ctx.expect(text.minX >= alone.minX - 2.5, "its title starts over its tile at \(label)", "\(text) over \(alone)")
          _ = ctx.capture(w, "extensions-defaults-alone-\(label.replacingOccurrences(of: " ", with: ""))")
          model.setDefaultPasswordManager(pm)
          try await ctx.waitUntil("Passwords back at \(label)", timeout: 3) { tiles().map { abs($0.0.minY - $0.1.minY) < 2 } ?? false }
          await ctx.sleep(0.3)
        }
        try await ctx.waitUntil("their tiles", timeout: 5) { tiles() != nil }
        await ctx.sleep(0.3)
        let row400 = try gridRow()
        ctx.expectEqual(row400.count, 3, "three columns at 400 pt")
        try expectOnColumns("400 pt")
        try await expectAloneOnFirst("400 pt")
        _ = ctx.capture(w, "extensions-defaults")

        // Wide (586 pt, where they could stack): still one row, on the first two of five columns.
        panel.width = 580
        try await ctx.waitUntil("more columns at 580 pt", timeout: 3) { (try? gridRow().count).map { $0 >= 4 } ?? false }
        await ctx.sleep(0.3)
        try expectOnColumns("580 pt")
        _ = ctx.capture(w, "extensions-defaults-580")
        try await expectAloneOnFirst("580 pt")

        // Two columns (two 108 pt tiles and their gap inside the panel's padding and 15 pt insets): still on them, the titles running over
        // beside their columns.
        panel.width = 280
        try await ctx.waitUntil("two columns at 280 pt", timeout: 3) { (try? gridRow().count) == 2 }
        await ctx.sleep(0.3)
        try expectOnColumns("280 pt")
        _ = ctx.capture(w, "extensions-defaults-280")
        try await expectAloneOnFirst("280 pt")

        // One column: one above the other, still a grid tile's size.
        panel.width = 220
        try await ctx.waitUntil("one column at 220 pt", timeout: 3) { (try? gridRow().count) == 1 }
        try await ctx.waitUntil("one above the other at 220 pt", timeout: 3) {
          guard let (a, b) = tiles() else { return false }
          return a.minY >= b.maxY  // Passwords above (window coordinates: y grows upward)
        }
        await ctx.sleep(0.3)
        let grid = try ctx.unwrap(gridRow().first, "a grid tile")
        let (a, b) = try ctx.unwrap(tiles(), "the default tiles at 220 pt")
        for t in [a, b] {
          ctx.expect(abs(t.width - grid.width) < 0.5 && abs(t.height - grid.height) < 0.5 && abs(t.minX - grid.minX) < 0.5,
                     "a default tile the grid's size and column at 220 pt", "default \(t), grid \(grid)")
        }
        _ = ctx.capture(w, "extensions-defaults-220")
        panel.width = RightPanelState.initialWidth
      }
    }

    s.test("extensions panel: Disable on the default ad blocker asks to change it, Yes, continue opens the chooser, and None turns it off",
           timeout: 90, requires: [.shellDriver, .realEngine]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.extensions, "extensions system")
      let model = system.model
      let env = system.env
      let blockerBefore = system.currentAdBlocker
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dew-e2e-blocker-\(UUID().uuidString)", isDirectory: true)
      let box = Loaded()
      ctx.onCleanup {
        env.modals.dismiss()
        model.setDefaultAdBlocker(blockerBefore)
        for id in box.ids { try? await model.uninstall(id) }
        model.dismissNewExtension()
        try? FileManager.default.removeItem(at: folder)
      }
      // None also uninstalls uBlock Origin Lite: only on a profile without it, which this test can't put back.
      try ctx.require(model.info(UBlockOriginLite.id) == nil, "no uBlock Origin Lite on the test profile")
      try await ctx.waitUntil("Dew has the engine's list", timeout: 15) { ctx.engine.extensions.isInstalledListCurrent }
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try Data(#"{"manifest_version": 3, "name": "E2E Blocker", "version": "1.0"}"#.utf8).write(to: folder.appendingPathComponent("manifest.json"))
      let id = try await ctx.engine.extensions.loadUnpacked(at: folder)
      box.ids.append(id)
      model.reloadInstalled()
      model.dismissNewExtension()
      try await ctx.waitUntil("Dew lists it", timeout: 10) { model.info(id) != nil }
      model.move(id, to: .global, from: system.currentWorkspaceID)
      model.setDefaultAdBlocker(id)

      /// The chooser's row titled `title`, in window coordinates.
      @MainActor func row(_ title: String) -> NSRect? {
        func find(_ view: NSView) -> NSView? {
          if view is ModalSearchList.Row, view.accessibilityLabel() == title { return view }
          return view.subviews.lazy.compactMap(find).first
        }
        guard let content = w.contentView, let row = find(content), row.window === w, !row.isHiddenOrHasHiddenAncestor else { return nil }
        return row.convert(row.bounds, to: nil)
      }

      try await ctx.step("Disable asks to change the ad blocker") {
        system.disable(id)
        try await ctx.waitUntil("the question", timeout: 3) {
          if case .sensitiveOperation(let operation) = env.modals.modal { return operation.title == "Change ad blocker?" }
          return false
        }
        ctx.expectEqual(model.scope(of: id, in: system.currentWorkspaceID), .global, "still on while it asks")
        _ = try await ctx.visibleControl("modal.button.Yes, continue", in: w, "Yes, continue")
        _ = ctx.capture(w, "adblocker-change-question")
      }

      try await ctx.step("Yes, continue opens the ad blocker chooser") {
        let yes = try await ctx.visibleControl("modal.button.Yes, continue", in: w, "Yes, continue")
        await E2EInput.click(at: NSPoint(x: yes.midX, y: yes.midY), in: w)
        // What the window shows once the question's close has played.
        await ctx.sleep(0.6)
        _ = ctx.capture(w, "adblocker-after-yes")
        try await ctx.waitUntil("the chooser", timeout: 3) { env.modals.modal == .chooseDefaultAdBlocker(source: .app) }
        try await ctx.waitUntil("its None row", timeout: 3) { row("None (show ads)") != nil }
      }

      try await ctx.step("None (show ads): the blocker goes off") {
        let none = try ctx.unwrap(row("None (show ads)"), "None (show ads)")
        await E2EInput.click(at: NSPoint(x: none.midX, y: none.midY), in: w)
        try await ctx.waitUntil("None is the ad blocker", timeout: 5) { system.currentAdBlocker == ExtensionDefaults.off }
        try await ctx.waitUntil("the chooser closed", timeout: 3) { env.modals.modal == nil }
        ctx.expectEqual(model.scope(of: id, in: system.currentWorkspaceID), .disabled, "the extension is off")
        _ = ctx.capture(w, "adblocker-after-none")
      }
    }
  }
}
