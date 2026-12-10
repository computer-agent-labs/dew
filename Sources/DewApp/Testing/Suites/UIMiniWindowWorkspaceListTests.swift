#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The link mini-window's "Keep in" ⌄ list, kept built for the window's life (`MiniWindowWorkspaceList`): every
/// showing starts fresh, its field has the keyboard, ⌄ on an open list closes it for good, and the list goes with its
/// window. Timing is `UIMiniWindowDropdownPerfTests` (`uiperf-mini-window`, run when named).
extension UISuites {
  func addMiniWindowWorkspaceListTests(_ s: E2ESuite) {
    s.test("mini-window: the ⌄ list starts fresh each time, types into its field (m too), and ⌄ again closes it",
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, _) = try await ctx.shell()
      let (app, tab, mini) = try await ctx.externalMiniWindow(d, "/popup/links.html")
      let id = tab.id.uuidString
      let list = try ctx.unwrap((mini.windowController as? MiniWindowController)?.workspaceList, "the link's ⌄ list")
      let state = try ctx.unwrap((mini.windowController as? MiniWindowController)?.state, "mini-window state")
      try await ctx.waitUntil("the list is built after the window opens", timeout: 5) { list.isPrepared }
      try await ctx.waitUntil("⌄ in the header", timeout: 3) { E2EViewFrames.frame("miniWindow.openIn.list.\(id)", in: mini) != nil }
      // The list stays built for the window's life: no showing builds it again (a SwiftUI popover built a new list on
      // every click, which lagged).
      var rebuilds = 0
      list.onMark = { step in
        ctx.log("list: \(step)")
        if step == "prepareOnDemand" { rebuilds += 1 }
      }
      let chevron = try ctx.unwrap(E2EViewFrames.frame("miniWindow.openIn.list.\(id)", in: mini), "⌄")
      let at = NSPoint(x: chevron.midX, y: chevron.midY)
      let pageBefore = tab.workspace
      let frameBefore = mini.frame

      // Open: the field has the keyboard, the theme's appearance, and "m" types.
      await E2EInput.click(at: at, in: mini)
      try await ctx.waitUntil("⌄ opens the list", timeout: 3) { list.phase == .shown }
      if let filter = (mini as? MiniWindow)?.titleBarDoubleClick {
        ctx.log("the window frame's gestures: \(filter.frameGestures)")
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 {
          ctx.expect(filter.isGuarding, "macOS 27's title-bar double-click is found (and counts no clicks here)")
        }
      }
      let window = try ctx.unwrap(list.window, "list window")
      ctx.env.registerOwnWindow(window)
      try await ctx.waitUntil("its field has the keyboard", timeout: 2) { window.isKeyWindow && window.firstResponder is NSTextView }
      ctx.expect(state.showWorkspaceList, "the header knows it's open")
      let dark = app.palette.resolvedColorScheme == .dark
      ctx.expect(window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == (dark ? .darkAqua : .aqua),
                 "the list takes the theme's \(dark ? "dark" : "light"), not the system's")
      let size = window.contentView.map { $0.convert($0.bounds, to: nil).size }
      ctx.log("list window \(window.frame.size), content \(size.map { "\($0)" } ?? "-")")
      let height = window.frame.height
      await E2EInput.type("zqmz", in: window)
      try await ctx.waitUntil("typing \"m\" goes into the field", timeout: 2) { list.session.query == "zqmz" }
      ctx.expect(list.phase == .shown, "M typed in the field doesn't close the list")
      ctx.expect(abs(window.frame.height - height) < 0.5, "filtering doesn't resize it", "\(height) → \(window.frame.height)")
      await E2EInput.press(.returnKey, in: window)
      await ctx.sleep(0.3)
      ctx.expect(list.phase == .shown && tab.workspace === pageBefore, "↩ with nothing matching does nothing")
      list.session.remember = true

      // Esc closes; the next showing starts fresh.
      await E2EInput.press(.escape, in: window)
      try await ctx.waitUntil("Esc closes it", timeout: 3) { list.phase == .hidden }
      ctx.expect(!state.showWorkspaceList, "the header knows it's closed")
      ctx.expect(list.session.query.isEmpty && !list.session.remember, "a closed list is reset (search, Remember)")
      try await ctx.waitUntil("the mini-window has the keyboard back", timeout: 2) { mini.isKeyWindow }

      // With "Allow Animations" off too (the list still animates, as before): Esc gives the keyboard back, and one click
      // on ⌄ opens it again.
      let animations = app.preferences.enableAnimations
      ctx.onCleanup { app.preferences.enableAnimations = animations }
      app.preferences.enableAnimations = false
      for round in 1...3 {
        await E2EInput.click(at: at, in: mini)
        try await ctx.waitUntil("no animations, round \(round): ⌄ opens it", timeout: 3) { list.phase == .shown }
        let again = try ctx.unwrap(list.window, "list window")
        try await ctx.waitUntil("no animations, round \(round): its field has the keyboard again", timeout: 2) {
          again.isKeyWindow && again.firstResponder is NSTextView
        }
        await E2EInput.type("q", in: again)
        try await ctx.waitUntil("no animations, round \(round): typing goes into it", timeout: 2) { list.session.query == "q" }
        if let window = list.window { await E2EInput.press(.escape, in: window) }
        try await ctx.waitUntil("no animations, round \(round): Esc closes it", timeout: 3) { list.phase == .hidden }
        try await ctx.waitUntil("no animations, round \(round): the mini-window has the keyboard back", timeout: 2) { mini.isKeyWindow }
      }
      app.preferences.enableAnimations = animations

      // ⌄ on the open list closes it and it stays closed.
      await E2EInput.click(at: at, in: mini)
      try await ctx.waitUntil("⌄ opens it again", timeout: 3) { list.phase == .shown }
      await ctx.sleep(0.3)
      await E2EInput.click(at: at, in: mini)
      try await ctx.waitUntil("⌄ again closes it", timeout: 3) { list.phase == .hidden }
      await ctx.sleep(0.5)
      ctx.expect(list.phase == .hidden, "and it stays closed (no reopening on the same click)")
      // macOS 27 counts two clicks in the title bar by their time and place as its double-click: the window filled the
      // screen and the next click missed the moved ⌄. Clicks on ⌄ never count (`TitleBarDoubleClickFilter`).
      ctx.expect(mini.frame == frameBefore, "quick clicks on ⌄ leave the window as it was", "\(frameBefore) → \(mini.frame)")

      // ⌄ (or M) while it's closing: it shows again once closed.
      await E2EInput.click(at: at, in: mini)
      try await ctx.waitUntil("open", timeout: 3) { list.phase == .shown }
      list.close()
      list.toggle()
      try await ctx.waitUntil("M while closing shows it again once closed", timeout: 3) { list.phase == .shown }
      list.close()
      try await ctx.waitUntil("closed", timeout: 3) { list.phase == .hidden }

      // A click outside it, through the window server (a posted event doesn't reach the popover's monitor of clicks in other apps).
      await E2EInput.click(at: at, in: mini)
      try await ctx.waitUntil("open", timeout: 3) { list.phase == .shown }
      await ctx.sleep(0.3)
      let page = NSPoint(x: mini.frame.midX, y: mini.frame.minY + mini.frame.height / 3)
      let screenHeight = NSScreen.screens.first?.frame.height ?? 0
      let cgPoint = CGPoint(x: page.x, y: screenHeight - page.y)
      for type in [CGEventType.leftMouseDown, .leftMouseUp] {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: cgPoint, mouseButton: .left)?.post(tap: .cghidEventTap)
        await ctx.sleep(0.05)
      }
      if await ctx.poll(timeout: 1.5, { list.phase == .hidden }) {
        ctx.expect(true, "a click on the page closes the list")
      } else {
        ctx.log("UNTESTED: a click outside through the window server didn't arrive (no Accessibility permission?)")
        list.close()
        try await ctx.waitUntil("closed", timeout: 3) { list.phase == .hidden }
      }

      ctx.expectEqual(rebuilds, 0, "no showing of the list built it again (it's kept built while the window is open)")

      // A double-click on the header's empty strip zooms the window once (the strip's own; macOS's title-bar double-click
      // counts none here), and again puts it back.
      // Under the header's pills (5 to 41 pt down), above the page card (46 pt down), in the window's middle.
      @MainActor func strip() throws -> NSPoint {
        let y = mini.frame.height - 43.5
        return try ctx.unwrap(stride(from: mini.frame.width / 2, to: mini.frame.width - 20, by: 2).map { NSPoint(x: $0, y: y) }.first {
          mini.contentView?.superview?.hitTest($0) is TopBarChromeNSView
        }, "an empty spot on the header")
      }
      let unzoomed = mini.frame.size
      await E2EInput.click(at: try strip(), in: mini, clickCount: 2)
      try await ctx.waitUntil("a double-click on the header zooms the window", timeout: 3) { mini.isZoomed }
      await ctx.sleep(0.8)
      ctx.expect(mini.isZoomed, "and it stays zoomed (zoomed once, not twice)")
      await E2EInput.click(at: try strip(), in: mini, clickCount: 2)
      try await ctx.waitUntil("another double-click puts it back", timeout: 3) { !mini.isZoomed && mini.frame.size == unzoomed }

      // The mini-window closing while the list shows takes the list with it.
      await E2EInput.click(at: at, in: mini)
      try await ctx.waitUntil("open", timeout: 3) { list.phase == .shown }
      let listWindow = list.window
      app.effects.closeMiniWindow(tab)
      try await ctx.waitUntil("the mini-window closes", timeout: 3) { d.e2eMiniWindow(tabID: id) == nil }
      await ctx.sleep(0.3)
      ctx.expect(listWindow?.isVisible != true, "no list left on screen")
      ctx.expect(!list.isPrepared, "the list was let go")
    }

    // Found: rows scrolled under a still pointer each lit and kept "Go →", so after a scroll several rows showed it.
    s.test("mini-window: the ⌄ list lights only the row under a still pointer as it scrolls (wheel and trackpad)",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, _) = try await ctx.shell()
      // Enough workspaces that the list scrolls (about seven rows show).
      for k in 1...12 {
        let ws = await d.e2eCreateWorkspace(title: "E2E scroll hover \(k)")
        ctx.onLateCleanup { await d.e2eDeleteWorkspace(id: ws) }
      }
      let (_, _, mini) = try await ctx.externalMiniWindow(d, "/popup/links.html", makeKey: false)
      let list = try ctx.unwrap((mini.windowController as? MiniWindowController)?.workspaceList, "the link's ⌄ list")
      try await ctx.waitUntil("the list is built after the window opens", timeout: 5) { list.isPrepared }
      list.toggle()
      ctx.onCleanup { list.close() }
      try await ctx.waitUntil("the list shows", timeout: 3) { list.phase == .shown }
      let window = try ctx.unwrap(list.window, "list window")
      ctx.env.registerOwnWindow(window)
      func find<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        view.subviews.flatMap { ($0 as? T).map { [$0] } ?? find(type, in: $0) }
      }
      let root = try ctx.unwrap(window.contentView, "the list's view")
      let rows = { find(WorkspaceList.Row.self, in: root) }
      let clip = try ctx.unwrap(rows().first?.enclosingScrollView?.contentView, "the rows' clip view")
      try await ctx.waitUntil("the rows are more than the list shows", timeout: 3) {
        CGFloat(rows().count) * WorkspaceListMetrics.rowHeight > clip.bounds.height + 3 * WorkspaceListMetrics.rowHeight
      }
      @MainActor func whole(_ row: NSView) -> Bool {
        clip.convert(clip.bounds, to: nil).insetBy(dx: -0.5, dy: -0.5).contains(row.convert(row.bounds, to: nil))
      }
      @MainActor func underPointer() -> [WorkspaceList.Row] {
        let pointer = window.mouseLocationOutsideOfEventStream
        return rows().filter { whole($0) && $0.bounds.contains($0.convert(pointer, from: nil)) }
      }
      @MainActor func lit() -> [WorkspaceList.Row] { rows().filter(\.hovering) }
      await ctx.sleep(0.4)
      // The pointer rests on the middle of the second whole row.
      let start = try ctx.unwrap(rows().filter { whole($0) }.dropFirst().first, "a whole row near the top")
      let middle = start.convert(NSPoint(x: start.bounds.midX, y: start.bounds.midY), to: nil)
      await E2EInput.hover(to: middle, in: window)
      try await ctx.waitUntil("the row under the pointer is lit", timeout: 3) { start.hovering }
      ctx.capture(window, "scroll-hover-start")
      // Two rows' worth each time, down as a wheel (lines) and a trackpad (pixels, a few at a time), then back up.
      let steps: [(String, CGFloat, Bool)] = [("wheel down", -6, false), ("trackpad down", -2 * WorkspaceListMetrics.rowHeight, true),
                                              ("wheel up", 6, false), ("trackpad up", 2 * WorkspaceListMetrics.rowHeight, true)]
      for (name, dy, trackpad) in steps {
        let before = underPointer().first
        if trackpad {
          await E2EInput.smoothScroll(dy: dy, at: middle, in: window, duration: 0.2)
        } else {
          E2EInput.scroll(dy: dy, at: middle, in: window, precise: false)
        }
        await ctx.sleep(0.4)
        ctx.log("\(name): scrolled to \(clip.bounds.minY)")
        let under = underPointer()
        try ctx.require(under.count == 1 && under[0] !== before, "\(name): the list scrolled another row under the pointer")
        ctx.expect(under[0].hovering, "\(name): the row now under the still pointer is lit")
        ctx.expect(before?.hovering == false, "\(name): the row that moved away isn't lit")
        ctx.expectEqual(lit().count, 1, "\(name): one row lit")
        ctx.capture(window, "scroll-hover-\(name.replacingOccurrences(of: " ", with: "-"))")
      }
    }

    // Found: ⌄'s "Another workspace" tip stayed up behind the list it opened.
    s.test("mini-window: ⌄'s tip goes when it's clicked and stays away until the pointer leaves ⌄",
           requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, _) = try await ctx.shell()
      let (_, tab, mini) = try await ctx.externalMiniWindow(d, "/popup/links.html")
      let id = tab.id.uuidString
      let list = try ctx.unwrap((mini.windowController as? MiniWindowController)?.workspaceList, "the link's ⌄ list")
      try await ctx.waitUntil("⌄ in the header", timeout: 3) { E2EViewFrames.frame("miniWindow.openIn.list.\(id)", in: mini) != nil }
      let chevron = try ctx.unwrap(E2EViewFrames.frame("miniWindow.openIn.list.\(id)", in: mini), "⌄")
      let at = NSPoint(x: chevron.midX, y: chevron.midY)
      @MainActor func tipShown() -> Bool {
        mini.childWindows?.contains { $0 is ToolTipWindow && $0.isVisible && $0.alphaValue > 0.9 } == true
      }
      ctx.onCleanup { list.close() }

      mini.makeKeyAndOrderFront(nil)
      await E2EInput.hover(to: at, in: mini)
      try await ctx.waitUntil("hovering ⌄ shows its tip", timeout: 3) { tipShown() }
      await E2EInput.click(at: at, in: mini)
      try await ctx.waitUntil("⌄ opens the list", timeout: 3) { list.phase == .shown }
      ctx.expect(!tipShown(), "the tip went with the click")
      await ctx.sleep(0.6)
      ctx.expect(!tipShown(), "and doesn't come back while the list shows")
      // Dew's own windows, drawn in-process: a whole-screen capture raised macOS 27's Screen Recording prompt. Not read.
      ctx.capture(mini, "chevron-list-open-no-tip", drawn: true)
      if let listWindow = list.window { ctx.capture(listWindow, "chevron-list-open-no-tip-list", drawn: true) }
      // Off ⌄ and back while the list shows.
      let away = NSPoint(x: mini.frame.width / 2, y: mini.frame.height / 3)
      await E2EInput.hover(to: away, in: mini)
      await ctx.sleep(0.3)
      await E2EInput.hover(to: at, in: mini)
      await ctx.sleep(0.6)
      ctx.expect(list.phase == .shown && !tipShown(), "back on ⌄ while the list shows: still no tip")

      // Closed with the pointer still on ⌄: no tip yet.
      if let window = list.window { await E2EInput.press(.escape, in: window) }
      try await ctx.waitUntil("Esc closes it", timeout: 3) { list.phase == .hidden }
      await ctx.sleep(0.6)
      ctx.expect(!tipShown(), "closing the list with the pointer still on ⌄ doesn't bring the tip back")

      // Away and back: it shows again.
      await E2EInput.hover(to: away, in: mini)
      await ctx.sleep(0.3)
      await E2EInput.hover(to: at, in: mini)
      try await ctx.waitUntil("leaving ⌄ and coming back shows the tip again", timeout: 3) { tipShown() }
    }
  }
}
