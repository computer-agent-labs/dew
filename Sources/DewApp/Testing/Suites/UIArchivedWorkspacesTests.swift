#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Archived Workspaces virtualization: mounting only cards near the viewport, lazy page rows inside cards,
/// scrolling to the middle and end, hover after scrolling and hover-forget on unmount, theme and tint switches
/// while scrolled, and reconciling when an archived workspace is revived.
extension UISuites {
  func addArchivedWorkspacesTests(_ s: E2ESuite) {
    s.test("archived workspaces: virtualizes cards and rows across scroll, hover, theme/tint switch, and revive",
           timeout: 120, requires: [.shellDriver]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let previousScheme = app.preferences.colorScheme
      let previousTheme = app.preferences.customTheme
      var createdIDs: [String] = []
      ctx.onCleanup {
        env.modals.dismiss()
        app.customTheme = previousTheme
        app.colorScheme = previousScheme
        for id in createdIDs {
          if let ws = app.library.workspaces.first(where: { $0.id.uuidString == id })
              ?? app.library.archivedWorkspaces.first(where: { $0.id.uuidString == id }) {
            app.actions.deleteWorkspace(ws, undoable: false, userInitiated: false)
          }
        }
      }

      // Seed 10 archived workspaces (newest first: Archive 1 ... Archive 10), each with 20 pages so the card's
      // inner list also exceeds its visible height and exercises lazy PageRow materialization.
      let totalWorkspaces = 10
      let pagesPerWorkspace = 20
      let baseTime = Date()
      var orderedIDs: [UUID] = []
      for i in 1...totalWorkspaces {
        let id = await d.e2eCreateWorkspace(title: "Archive \(i)")
        createdIDs.append(id)
        let urls = (1...pagesPerWorkspace).map { URL(string: "https://example.com/archive-\(i)/page-\($0)")! }
        _ = await d.e2eCreateTabs(urls: urls, parents: Array(repeating: nil, count: pagesPerWorkspace), workspaceID: id)
        let ws = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == id }, "workspace \(i)")
        app.actions.archiveWorkspace(ws)
        ws.archivedTimestamp = baseTime.addingTimeInterval(-Double(i) * 3_600)
        orderedIDs.append(ws.id)
      }

      app.colorScheme = .light
      app.customTheme = .default
      env.modals.present(.archivedWorkspaces)
      try await ctx.waitUntil("Archived Workspaces sheet opens", timeout: 5) {
        env.modals.modal == .archivedWorkspaces
      }
      let root = try ctx.unwrap(w.contentView?.superview ?? w.contentView, "window frame view")
      try await ctx.waitUntil("ArchivedWorkspaces view is mounted", timeout: 5) {
        !UIScenarios.views(of: ArchivedWorkspaces.self, in: root).isEmpty
      }
      let sheet = try ctx.unwrap(UIScenarios.views(of: ArchivedWorkspaces.self, in: root).first, "ArchivedWorkspaces view")
      let stripScroll = try ctx.unwrap(
        UIScenarios.views(of: NSScrollView.self, in: sheet).first { $0.enclosingScrollView == nil },
        "strip scroll view")

      @MainActor func mountedCards() -> [ArchivedWorkspaceCard] {
        UIScenarios.views(of: ArchivedWorkspaceCard.self, in: sheet).sorted { $0.frame.minX < $1.frame.minX }
      }
      @MainActor func waitForBakes(_ label: String) async throws {
        try await ctx.waitUntil("\(label): mounted cards finish baking", timeout: 5) {
          let cards = mountedCards()
          return !cards.isEmpty && cards.allSatisfy { !$0.isHovered && $0.hasFreshRestBake }
        }
      }
      @MainActor func scrollStrip(to targetX: CGFloat) async {
        // Aim at the top margin of the strip (outside the cards' inner page lists) so sideways scroll always reaches
        // the strip directly.
        let point = stripScroll.convert(NSPoint(x: stripScroll.bounds.midX, y: 4), to: nil)
        let maxX = max(0, (stripScroll.documentView?.frame.width ?? 0) - stripScroll.contentView.bounds.width)
        let clamped = min(max(0, targetX), maxX)
        // Drive sideways scroll with real wheel events (just like a trackpad/smooth mouse) until we reach clamped.
        var step = 0
        while abs(stripScroll.contentView.bounds.minX - clamped) > 40, step < 80 {
          let remaining = clamped - stripScroll.contentView.bounds.minX
          let delta = max(-120, min(120, remaining))
          E2EInput.scroll(dx: -delta, dy: 0, at: point, in: w)
          await ctx.sleep(0.016)
          step += 1
        }
        await ctx.sleep(0.35)
      }

      // 1. Initial mount: bounded to visible + overscan, and lazy PageRows inside each card.
      await E2EInput.hover(to: NSPoint(x: 8, y: 8), in: w)
      try await waitForBakes("initial open")
      let initialCards = mountedCards()
      ctx.log("initial mounted cards (\(initialCards.count)): \(initialCards.map(\.workspace.title))")
      ctx.expect(initialCards.count <= 4, "initial open mounts only visible + overscan cards",
                 "mounted \(initialCards.count) of \(totalWorkspaces)")
      ctx.expect(initialCards.contains { $0.workspaceID == orderedIDs[0] }, "first archived workspace is mounted")
      ctx.expect(!initialCards.contains { $0.workspaceID == orderedIDs.last }, "last archived workspace is not mounted initially")
      if let firstCard = initialCards.first {
        let rows = UIScenarios.views(of: ArchivedWorkspaceCard.PageRow.self, in: firstCard)
        ctx.expect(!rows.isEmpty && rows.count < pagesPerWorkspace,
                   "card materializes only visible rows initially",
                   "materialized \(rows.count) of \(pagesPerWorkspace) rows")
      }
      await ctx.sleep(0.15)
      _ = ctx.capture(w, "archived-1-initial-light")

      // Hover the first card before scrolling away, so scrolling to the middle exercises hover-forget-on-unmount.
      let firstCard = try ctx.unwrap(initialCards.first, "first card")
      let firstCenter = firstCard.convert(NSPoint(x: firstCard.bounds.midX, y: firstCard.bounds.midY), to: nil)
      await E2EInput.hover(to: firstCenter, in: w)
      try await ctx.waitUntil("first card hovers before scroll", timeout: 3) { firstCard.isHovered }

      // 2. Scroll to the middle: early cards unmount (hover forgotten), middle cards mount and bake.
      let maxScrollX = max(0, (stripScroll.documentView?.frame.width ?? 0) - stripScroll.contentView.bounds.width)
      try ctx.require(maxScrollX > 1500, "strip width exceeds viewport", "maxScrollX=\(maxScrollX)")
      await scrollStrip(to: maxScrollX / 2)
      let midX = stripScroll.contentView.bounds.minX
      ctx.expect(midX > 600 && midX < maxScrollX - 400, "strip scrolled to the middle", "x=\(midX), max=\(maxScrollX)")

      // Move pointer off the strip so all mounted middle cards bake cleanly, then capture.
      await E2EInput.hover(to: NSPoint(x: 8, y: 8), in: w)
      try await waitForBakes("middle scroll")
      let middleCards = mountedCards()
      ctx.log("middle mounted cards (\(middleCards.count)): \(middleCards.map(\.workspace.title))")
      ctx.expect(middleCards.count <= 6, "middle scroll keeps mounted cards bounded",
                 "mounted \(middleCards.count) of \(totalWorkspaces)")
      ctx.expect(!middleCards.contains { $0.workspaceID == orderedIDs[0] }, "card 1 unmounted after scrolling to middle")
      ctx.expect(!middleCards.contains { $0.workspaceID == orderedIDs.last }, "card 10 not yet mounted at middle")
      _ = ctx.capture(w, "archived-2-middle-light")

      // Hover a card that just scrolled into view in the middle.
      let midCard = try ctx.unwrap(middleCards.isEmpty ? nil : middleCards[middleCards.count / 2], "middle visible card")
      let midCenter = midCard.convert(NSPoint(x: midCard.bounds.midX, y: midCard.bounds.midY), to: nil)
      await E2EInput.hover(to: midCenter, in: w)
      try await ctx.waitUntil("middle card hovers after scrolling into view", timeout: 3) { midCard.isHovered }
      await ctx.sleep(0.6)
      _ = ctx.capture(w, "archived-3-middle-hover")

      // Scroll inside the hovered middle card to verify lazy PageRow materialization populates lower rows.
      if let innerList = UIScenarios.views(of: NSScrollView.self, in: midCard).first {
        let beforeRows = UIScenarios.views(of: ArchivedWorkspaceCard.PageRow.self, in: midCard)
        let listMid = innerList.convert(NSPoint(x: innerList.bounds.midX, y: innerList.bounds.midY), to: nil)
        for _ in 0..<12 {
          E2EInput.scroll(dx: 0, dy: -60, at: listMid, in: w)
          await ctx.sleep(0.016)
        }
        await ctx.sleep(0.25)
        let afterRows = UIScenarios.views(of: ArchivedWorkspaceCard.PageRow.self, in: midCard)
        ctx.expect(innerList.contentView.bounds.minY > 100, "card page list scrolled vertically",
                   "y=\(innerList.contentView.bounds.minY)")
        ctx.expect(!afterRows.isEmpty && afterRows.count < pagesPerWorkspace,
                   "scrolling card page list keeps row materialization bounded",
                   "before=\(beforeRows.count) after=\(afterRows.count) total=\(pagesPerWorkspace)")
      }

      // 3. Switch theme (Light -> Dark) and tint (Custom color preset) while scrolled in the middle, right after
      // unhovering `midCard` so the previously-hovered card also re-bakes in the new appearance/colors immediately.
      await E2EInput.hover(to: NSPoint(x: 8, y: 8), in: w)
      try await ctx.waitUntil("middle card unhovered before theme switch", timeout: 3) { !midCard.isHovered }
      await ctx.sleep(0.15)
      app.colorScheme = .dark
      try await ctx.waitUntil("window switches to dark appearance", timeout: 3) { w.effectiveAppearance.isDark }
      try await waitForBakes("dark theme while scrolled")
      await ctx.sleep(0.25)
      _ = ctx.capture(w, "archived-4-middle-dark")

      app.colorScheme = .custom
      var tinted = CustomTheme.colorPresets[5].theme
      tinted.appearance = .dark
      app.customTheme = tinted
      await ctx.sleep(0.25)
      try await waitForBakes("custom tint while scrolled")
      _ = ctx.capture(w, "archived-5-middle-tinted")

      // 4. Scroll to the end: last card mounts and hovers cleanly.
      await scrollStrip(to: maxScrollX)
      let endX = stripScroll.contentView.bounds.minX
      ctx.expect(endX >= maxScrollX - 60, "strip scrolled to the end", "x=\(endX), max=\(maxScrollX)")
      await E2EInput.hover(to: NSPoint(x: 8, y: 8), in: w)
      try await waitForBakes("end scroll")
      let endCards = mountedCards()
      ctx.log("end mounted cards (\(endCards.count)): \(endCards.map(\.workspace.title))")
      ctx.expect(endCards.count <= 4, "end scroll keeps mounted cards bounded",
                 "mounted \(endCards.count) of \(totalWorkspaces)")
      ctx.expect(endCards.contains { $0.workspaceID == orderedIDs.last }, "last archived workspace is mounted at the end")
      ctx.expect(!endCards.contains { $0.workspaceID == orderedIDs[0] }, "first archived workspace stays unmounted at the end")
      _ = ctx.capture(w, "archived-6-end-tinted")

      let lastCard = try ctx.unwrap(endCards.last, "last card")
      let lastCenter = lastCard.convert(NSPoint(x: lastCard.bounds.midX, y: lastCard.bounds.midY), to: nil)
      await E2EInput.hover(to: lastCenter, in: w)
      try await ctx.waitUntil("last card hovers after scrolling to the end", timeout: 3) { lastCard.isHovered }
      await ctx.sleep(0.6)
      _ = ctx.capture(w, "archived-7-end-hover")

      // 5. Reconcile on change: revive the last archived workspace while mounted and hovered.
      let revivedID = lastCard.workspaceID
      env.context.unarchiveWorkspace(revivedID)
      try await ctx.waitUntil("revived card leaves mounted cards cleanly", timeout: 3) {
        !mountedCards().contains { $0.workspaceID == revivedID }
      }
      ctx.expect(mountedCards().count <= 4, "mounted card count remains bounded after revive")
    }
  }
}
