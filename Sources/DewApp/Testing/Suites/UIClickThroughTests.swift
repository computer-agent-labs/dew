#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import ObjectiveC

/// A click on Peek (its card, and the room between its buttons) never reaches the "click outside to close" layer behind
/// it: the main window's backdrop or a mini-window's catcher. The Peek is probed point by point with the window's own hit
/// test (`ClickThroughProbe`): no point on it may land on a click-out layer, nor climb to one through views that take no
/// press. Real clicks on it then keep it, and a real click beside it still closes it.
extension UISuites {
  func addClickThroughTests(_ s: E2ESuite) {
    s.test("click-through: Peek's card and its button column keep it, a click beside it closes it (main window, mini-window)",
           timeout: 150, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let t = try await ctx.workspace(d, "Click through Peek", tree: [("main", []), ("mini", [])],
                                      urls: [try ctx.fixture("/popup/links.html"), try ctx.fixture("/popup/links.html")])
      let (mainID, miniID) = (t["main"], t["mini"])
      let miniTab = try ctx.unwrap(UUID(uuidString: miniID).flatMap { app.library.tab(withID: $0) }, "mini page")
      let mode = system.env.shortcuts.mappingMode
      ctx.onCleanup {
        system.env.setMappingMode(mode)
        if case .popup(let handle, _)? = app.cards.top { app.runtime.closePopup(handle); app.cards.topList.dismissPopup(browserID: handle.id) }
        if app.effects.miniWindows.modals(for: miniTab.id) != nil, case let modals = app.cards.presenter(focusedMiniWindow: miniTab.id),
           case .popup(let handle, _)? = modals.current {
          app.runtime.closePopup(handle)
          modals.dismissPopup(browserID: handle.id)
        }
        app.effects.miniWindows.close(tabID: miniTab.id)
      }
      system.env.setMappingMode(.modern)

      try await ctx.clickRow(d, w, miniID)
      let miniPage = try await ctx.readyBrowser(d, w, miniID)
      try await ctx.clickRow(d, w, mainID)
      let mainPage = try await ctx.readyBrowser(d, w, mainID)

      /// Peek's card and its button column in `window`, the column as the buttons' union (the room between them in it).
      @MainActor func peekParts(_ handle: any BrowserHandle, in window: NSWindow, buttons: [String]) throws -> (card: NSRect, column: NSRect) {
        let card = handle.view.convert(handle.view.bounds, to: nil)
        let frames = buttons.compactMap { E2EViewFrames.frame($0, in: window) }
        try ctx.require(frames.count == buttons.count, "every Peek button shows", "\(frames) of \(buttons)")
        return (card, frames.dropFirst().reduce(frames[0]) { $0.union($1) })
      }

      /// One Peek: no point of its card or column leaks; real clicks on its card's edge and between its buttons keep it;
      /// a click beside it closes it.
      @MainActor func check(_ name: String, in window: NSWindow, page: any BrowserHandle, buttons: [String],
                            peek: @escaping @MainActor () -> (any BrowserHandle)?) async throws {
        @MainActor func open() async throws -> any BrowserHandle {
          try await ctx.waitUntil("\(name): the page is whole", timeout: 3) { page.view.superview?.layer?.mask == nil }
          await E2EInput.click(at: try await ctx.windowPoint(for: "#plain", handle: page), in: window, modifiers: [.command, .option])
          try await ctx.waitUntil("\(name): Peek shows", timeout: 6) { peek() != nil }
          let p = try ctx.unwrap(peek(), "\(name): peek")
          try await ctx.waitUntil("\(name): its buttons show", timeout: 3) { E2EViewFrames.frame(buttons[0], in: window) != nil }
          try await ctx.waitUntil("\(name): it opened like an eye", timeout: 3) { p.view.superview?.layer?.mask == nil }
          await ctx.sleep(0.5)  // the buttons' slide settles
          return p
        }
        var p = try await open()
        let (card, column) = try peekParts(p, in: window, buttons: buttons)
        ctx.capture(window, "click-through-peek-\(name)")
        ClickThroughProbe.expectNoLeaks(ctx, "\(name) Peek's card", in: window, over: card)
        ClickThroughProbe.expectNoLeaks(ctx, "\(name) Peek's button column", in: window, over: column)
        // Real clicks: between the first two buttons, and on the card's very edge and corner.
        let first = try ctx.unwrap(E2EViewFrames.frame(buttons[0], in: window), "\(name): first button")
        let second = try ctx.unwrap(E2EViewFrames.frame(buttons[1], in: window), "\(name): second button")
        let points: [(String, NSPoint)] = [
          ("room between its buttons", NSPoint(x: first.midX, y: (first.minY + second.maxY) / 2)),
          ("card's left edge", NSPoint(x: card.minX + 1, y: card.midY)),
          ("card's top-right corner", NSPoint(x: card.maxX - 2, y: card.maxY - 2)),
        ]
        for (what, point) in points {
          ctx.log("click-through \(name) \(what) at \(point): hit \(ctx.hitViewName(window, point))")
          await E2EInput.click(at: point, in: window)
          await ctx.sleep(0.4)
          ctx.expect(peek() != nil, "\(name) Peek: a click on its \(what) keeps it", "\(point); card \(card) column \(column)")
          if peek() == nil { p = try await open() }
        }
        // Beside it, on the page behind (left of the card, on the cut-back page).
        let pageFrame = page.view.convert(page.view.bounds, to: nil)
        let beside = NSPoint(x: (card.minX + pageFrame.minX) / 2 + 4, y: card.midY)
        try ctx.require(beside.x < card.minX - 4, "\(name): room beside the Peek", "\(card) in \(pageFrame)")
        await E2EInput.click(at: beside, in: window)
        try await ctx.waitUntil("\(name) Peek: a click beside it closes it", timeout: 3) { peek() == nil }
        _ = p
      }

      // 1. The main window's Peek.
      try await check("main-window", in: w, page: mainPage, buttons: ["peek.close", "peek.keep", "peek.sendToSide", "peek.popOut"]) {
        guard case .popup(let handle, _)? = app.cards.top, app.runtime.isPeek(handle) else { return nil }
        return handle
      }

      // 2. A mini-window's Peek (close and pop out).
      await d.e2eOpenMiniWindow(tabID: miniID)
      try await ctx.waitUntil("mini-window open", timeout: 3) { d.e2eMiniWindow(tabID: miniID) != nil }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: miniID), "mini-window")
      ctx.env.registerOwnWindow(mini)
      try await ctx.env.ensureForeground(mini)
      try await ctx.waitUntil("its page is in the mini-window", timeout: 3) { miniPage.view.window === mini }
      let miniModals = try ctx.unwrap(app.effects.miniWindows.modals(for: miniTab.id), "the mini-window's questions")
      try await check("mini-window", in: mini, page: miniPage, buttons: ["peek.close", "peek.popOut"]) {
        guard case .popup(let handle, _)? = miniModals.current, app.runtime.isPeek(handle) else { return nil }
        return handle
      }
    }
  }
}

/// Where a click on a surface would go instead: to a layer behind it that closes it on a click ("click out").
@MainActor
enum ClickThroughProbe {
  /// A click-out layer: its type's name, and whether it checks the click itself (`ClickOut`: only a press and release
  /// hit-tested to the layer itself count), or closes on any click that reaches it, from views inside it too.
  private static let layers: [(suffix: String, guarded: Bool)] = [
    ("ShellModalLayer.Backdrop", true),
    ("ModalLayer.Backdrop", false),
    ("SettingsSheetLayer.Dim", true),
    ("MiniWindowRoot.QuestionLayer", true),
    ("MiniWindowRoot.PeekCatcher", false),
    ("RecentPagesSwitcherView", false),
    ("DewAgentReportOverlay.Catcher", false),
  ]

  /// The click-out layer a click at `point` (window coordinates) would reach, if any: the view the window's hit test gives,
  /// or one it climbs to through views that take no press (AppKit sends an unhandled press up to the superview).
  static func layer(at point: NSPoint, in window: NSWindow) -> String? {
    guard let frameView = window.contentView?.superview, let hit = frameView.hitTest(point) else { return nil }
    var view: NSView? = hit
    while let v = view {
      let name = String(reflecting: type(of: v))
      if let layer = layers.first(where: { name.hasSuffix($0.suffix) }) {
        return v === hit || !layer.guarded ? name : nil
      }
      if takesPress(v) { return nil }
      view = v.superview
    }
    return nil
  }

  /// The view handles a press itself (its own `mouseDown(with:)`), so the press goes no further.
  static func takesPress(_ view: NSView) -> Bool {
    let press = #selector(NSView.mouseDown(with:))
    return class_getMethodImplementation(type(of: view), press) != class_getMethodImplementation(NSView.self, press)
  }

  /// Every `step` pt over `rect` (window coordinates; 1 pt in from its edges): the points a click would close it from.
  static func leaks(in window: NSWindow, over rect: NSRect, step: CGFloat = 4) -> [(NSPoint, String)] {
    let inner = rect.insetBy(dx: 1, dy: 1)
    guard inner.width > 0, inner.height > 0 else { return [] }
    // The far edges too, wherever the steps stop short of them.
    let xs = Array(stride(from: inner.minX, to: inner.maxX, by: step)) + [inner.maxX]
    let ys = Array(stride(from: inner.minY, to: inner.maxY, by: step)) + [inner.maxY]
    var found: [(NSPoint, String)] = []
    for y in ys {
      for x in xs {
        let point = NSPoint(x: x, y: y)
        if let layer = layer(at: point, in: window) { found.append((point, layer)) }
      }
    }
    return found
  }

  /// No point of `rect` leaks to a click-out layer; the failure names how many, a few of them and the layers.
  static func expectNoLeaks(_ ctx: E2EContext, _ what: String, in window: NSWindow, over rect: NSRect) {
    let found = leaks(in: window, over: rect)
    let layers = Set(found.map(\.1)).sorted().joined(separator: ", ")
    let sample = found.prefix(6).map { "(\(Int($0.0.x)), \(Int($0.0.y)))" }.joined(separator: " ")
    ctx.log("click-through probe \(what): \(found.count) leaking points over \(rect)\(found.isEmpty ? "" : " to \(layers): \(sample)")")
    ctx.expect(found.isEmpty, "\(what): no click on it reaches the layer that closes it", "\(found.count) points over \(rect) reach \(layers): \(sample)")
  }
}
