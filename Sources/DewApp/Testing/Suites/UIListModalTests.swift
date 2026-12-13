#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The list modals (`ModalSearchList`: the field and its choices) on Lazy Search's recipe (design rule K24): with no
/// rows the card is the field's band alone, or that band, its quiet line in a row's place and the way on under it; the list ends on a whole row and never runs
/// past the window; the highlighted row is the raised glass key, moved by ↓; a pick closes the modal and acts at once.
/// Rename page is the same bar: its field where the lists' is, and ⏎ renames the page and closes it at once.
/// Presented through the command layer and driven by keys sent to the window, so it runs in the background.

extension UISuites {
  func addListModalTests(_ s: E2ESuite) {
    s.test("list modals: no foot under an empty list, whole rows inside the window, the raised key, a pick acts at once",
           timeout: 90, requires: [.shellDriver, .commandDriver]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let savedFrame = w.frame
      let savedNotifications = env.context.notificationSetting
      let savedSection = env.autofillSection
      ctx.onCleanup {
        env.modals.dismiss()
        env.context.notificationSetting = savedNotifications
        env.autofillSection = savedSection
        w.setFrame(savedFrame, display: true)
      }

      @MainActor func list() -> ModalSearchList? {
        func find(_ view: NSView) -> ModalSearchList? {
          if let list = view as? ModalSearchList { return list }
          return view.subviews.lazy.compactMap(find).first
        }
        return w.contentView.flatMap(find)
      }
      @MainActor func rows(_ list: ModalSearchList) -> [ModalSearchList.Row] {
        func all(_ view: NSView) -> [ModalSearchList.Row] {
          (view as? ModalSearchList.Row).map { [$0] } ?? view.subviews.flatMap(all)
        }
        return all(list).filter { !$0.isHiddenOrHasHiddenAncestor }
      }
      @MainActor func raised(_ row: ModalSearchList.Row) -> Bool {
        row.subviews.contains { $0 is LazySearchRaisedRow && !$0.isHidden }
      }
      @MainActor func open(_ modal: Modal) async throws -> ModalSearchList {
        env.modals.dismiss()
        await ctx.sleep(0.2)
        env.modals.present(modal)
        try await ctx.waitUntil("\(modal) placed", timeout: 3) { (list()?.frame.height ?? 0) > 0 && list()?.window === w }
        await ctx.sleep(0.3)
        return try ctx.unwrap(list(), "\(modal)")
      }
      let ids = try await ctx.workspace(d, "List modals", tree: [("t", [])])
      try await ctx.clickRow(d, w, try ctx.unwrap(ids["t"], "tab"))
      let header = LazySearch.headerHeight
      let row = LazySearch.rowHeight

      try await ctx.step("A list with no rows is the field's band alone") {
        // An address field showing the page's own (pinned) address offers nothing to save: no rows, no foot.
        let tab = try ctx.unwrap(UUID(uuidString: try ctx.unwrap(ids["t"], "tab")), "the page's id")
        let pinned = try await open(.editPinnedUrl(tabID: tab))
        ctx.expect(rows(pinned).isEmpty, "the pinned address offers no row before it changes", "\(rows(pinned).count) rows")
        ctx.expectEqual(pinned.cardFrame.height, header, "the card is the field's band, nothing under it")
      }

      try await ctx.step("Search credentials with nothing saved says so in a row's place, and offers Open Passwords under it") {
        let passwords = try ctx.unwrap(app.passwords, "passwords")
        guard passwords.controller.allCredentials().isEmpty else {
          return ctx.log("logins saved on this profile: no empty list to check")
        }
        @MainActor func says(_ row: ModalSearchList.Row, _ text: String) -> Bool {
          row.subviews.contains { ($0 as? NSTextField).map { !$0.isHidden && $0.stringValue == text } ?? false }
        }
        env.autofillSection = .cards
        let credentials = try await open(.viewCredentials(host: "", username: nil, action: .copy))
        ctx.expectEqual(credentials.frame.height, header + 2 * row + 8, "the field's band, the line's row, then one row")
        let shown = rows(credentials)
        try ctx.require(shown.count == 2, "the line and one row", "\(shown.count) rows")
        let line = try ctx.unwrap(shown.first { says($0, "No passwords saved") }, "a row saying No passwords saved")
        let open = try ctx.unwrap(shown.first { says($0, "Open Passwords") }, "an Open Passwords row")
        // In the window's space (y up): the line's row sits on top of Open Passwords.
        ctx.expect(line.convert(line.bounds, to: nil).minY >= open.convert(open.bounds, to: nil).maxY - 0.5, "the line comes first")
        ctx.expect(raised(open) && !raised(line), "Open Passwords is raised, the line never")
        await E2EInput.press(.returnKey, in: w)
        try await ctx.waitUntil("Settings › Passwords & AutoFill", timeout: 2) {
          if case .accountPreferences(.passwordManager) = env.modals.modal { return env.autofillSection == .passwords }
          return false
        }
      }

      try await ctx.step("A long list ends on a whole row, inside a short window") {
        var frame = savedFrame
        frame.size.height = 440
        w.setFrame(frame, display: true)
        await ctx.sleep(0.3)
        let help = try await open(.help)
        let shown = rows(help)
        ctx.expect(shown.count >= 4, "Help shows its rows", "\(shown.count)")
        let scroll = try ctx.unwrap(help.subviews.compactMap { $0 as? NSScrollView }.first, "the rows' scroll view")
        try ctx.require(CGFloat(shown.count) * row + 8 > scroll.frame.height, "more rows than the short window holds",
                        "\(shown.count) rows in \(scroll.frame.height) pt")
        let rowsShown = scroll.frame.height / row
        ctx.expect(rowsShown.rounded() == rowsShown, "the list ends on a whole row", "\(scroll.frame.height) pt")
        let card = help.convert(help.bounds, to: nil)
        ctx.expect(card.minY >= ModalSearchList.windowMargin - 0.5, "the card stops 20 pt short of the window's bottom",
                   "card bottom \(card.minY) in a \(w.contentView?.bounds.height ?? 0) pt window")
        w.setFrame(savedFrame, display: true)
        await ctx.sleep(0.3)
      }

      try await ctx.step("The highlighted row is the raised key, and ↓ moves it") {
        let notifications = try await open(.changeNotificationSetting)
        let shown = rows(notifications)
        try ctx.require(shown.count == 3, "three notification settings", "\(shown.count) rows")
        ctx.expect(raised(shown[0]) && !raised(shown[1]), "the first row is raised at rest")
        await E2EInput.press(.downArrow, in: w)
        await ctx.sleep(0.2)
        ctx.expect(raised(shown[1]) && !raised(shown[0]), "↓ raises the second row")
      }

      try await ctx.step("A pick closes the modal and acts at once") {
        env.context.notificationSetting = .all
        _ = try await open(.changeNotificationSetting)
        await E2EInput.press(.downArrow, in: w)
        await E2EInput.press(.returnKey, in: w)
        // The old list waited 0.3 s before acting: at once is well inside that, with room for the posted keys' delivery.
        try await ctx.waitUntil("closed and set", timeout: 0.25) {
          env.modals.modal == nil && env.context.notificationSetting == .currentWorkspace
        }
      }

      try await ctx.step("Rename page is the same bar, and ⏎ renames the page and closes it at once") {
        let tab = try ctx.unwrap(UUID(uuidString: try ctx.unwrap(ids["t"], "tab")), "the page's id")
        @MainActor func fieldX(_ view: NSView) -> CGFloat? {
          view.subviews.compactMap { $0 as? NSTextField }.first { $0.isEditable && !$0.isHidden }?.frame.minX
        }
        @MainActor func rename() -> RenameTabModal? {
          func find(_ view: NSView) -> RenameTabModal? {
            if let modal = view as? RenameTabModal { return modal }
            return view.subviews.lazy.compactMap(find).first
          }
          return w.contentView.flatMap(find)
        }
        let listX = fieldX(try await open(.changeNotificationSetting))
        env.modals.dismiss()
        await ctx.sleep(0.2)
        env.modals.present(.renameTab(tabID: tab))
        try await ctx.waitUntil("Rename page placed", timeout: 3) { (rename()?.frame.height ?? 0) > 0 && rename()?.window === w }
        await ctx.sleep(0.3)
        let modal = try ctx.unwrap(rename(), "Rename page")
        ctx.expectEqual(modal.frame.height, header, "one field row, the header's height")
        ctx.expectEqual(fieldX(modal), listX, "its field starts where the list modals' does")
        let editor = try ctx.unwrap(w.firstResponder as? NSTextView, "the field has the keys")
        editor.selectAll(nil)
        editor.insertText("Trip plans", replacementRange: editor.selectedRange())
        await E2EInput.press(.returnKey, in: w)
        // It used to say "Done 🎉" and close 0.5 s later.
        try await ctx.waitUntil("renamed and closed", timeout: 0.25) {
          env.modals.modal == nil && env.context.tab(tab)?.overriddenTitle == "Trip plans"
        }
        env.context.renameTab(tab, title: "")
      }
    }
  }
}
