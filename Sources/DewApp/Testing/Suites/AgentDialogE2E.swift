#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// An agent's or a page's dialog (`AgentDialogCard`, the prompt cards) in a test: its lists, and the corner cards' guard.
enum AgentDialogE2E {
  /// The window of Dew's list (`DewMenuList`) with E2E id `id`, while it shows.
  @MainActor
  static func listWindow(_ id: String) -> NSWindow? {
    NSApp.windows.first { $0.isVisible && E2EViewFrames.frame(id, in: $0) != nil }
  }

  /// `window`, the shadow beside `popover` and `popover`, each captured alone (no Screen Recording grant) and laid at its
  /// place on screen, cut to `region` (screen points).
  @MainActor
  static func composed(_ window: NSWindow, over popover: NSWindow, in region: NSRect) -> CGImage? {
    let shadows = (window.childWindows ?? []).filter {
      $0 !== popover && $0.isVisible && String(describing: type(of: $0)).contains("Shadow") && $0.frame.intersects(popover.frame)
    }
    let scale = window.backingScaleFactor
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: Int(region.width * scale), height: Int(region.height * scale),
                                  bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    var drew = false
    for part in [window] + shadows + [popover] {
      guard let image = E2ECapture.windowImage(part) else { continue }
      let f = part.frame
      // Both bottom-left: the context and the screen's points.
      context.draw(image, in: CGRect(x: (f.minX - region.minX) * scale, y: (f.minY - region.minY) * scale,
                                     width: f.width * scale, height: f.height * scale))
      drew = true
    }
    return drew ? context.makeImage() : nil
  }

  /// An agent's box takes answers once the double-click interval after it came up or moved has passed (a click before
  /// that is ignored, as on every corner card), and has slid in by then. Waits for the box's own guard, wherever it's
  /// shown: at a window's top right (`NeedsYou.inGuard` on `CornerCards.pageGuardID`) or as a Needs you card
  /// for the agent's ask (`NeedsYou.answerable`'s guard, by the card's id), so a box that came up again for the same
  /// ask, moved as another card came in, or shows as a Needs you card waits again.
  @MainActor static func pastCornerGuard(_ ctx: E2EContext) async {
    guard let app = (NSApp.delegate as? AppDelegate)?.appState else { return }
    let needsYou = app.services.needsYou
    @MainActor func boxes() -> [ModalPresenter.Modal] { ([app] + app.allWindows).flatMap { $0.modals.corner.filter(\.isAgentQuestion) } }
    if let box = boxes().last {
      let seen = cornerBoxSeen[box.id] ?? Date()
      cornerBoxSeen[box.id] = seen
      let left = NSEvent.doubleClickInterval + 0.4 - Date().timeIntervalSince(seen)
      if left > 0 { await ctx.sleep(left) }
    }
    @MainActor func waiting() -> Bool {
      boxes().contains { needsYou.inGuard(CornerCards.pageGuardID($0)) }
        || needsYou.entries.contains { needsYou.agentAsk($0) != nil && needsYou.inGuard($0.id) }
    }
    let waited = waiting()
    _ = await ctx.poll(timeout: 5) { !waiting() }
    if waited { await ctx.sleep(0.1) }
  }
  @MainActor private static var cornerBoxSeen: [String: Date] = [:]

  /// Opens `control`'s list, picks its row `row`, and waits for the list to close.
  @MainActor static func pick(_ ctx: E2EContext, _ w: NSWindow, control: String, row: String) async throws {
    try await ctx.env.ensureForeground(w)
    await pastCornerGuard(ctx)
    let frame = try ctx.unwrap(E2EViewFrames.frame(control, in: w), control)
    await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.midY), in: w)
    try await ctx.waitUntil("\(control)'s list opens", timeout: 3) { listWindow(row) != nil }
    let list = try ctx.unwrap(listWindow(row), "the list's window")
    let rowFrame = try ctx.unwrap(E2EViewFrames.frame(row, in: list), row)
    await E2EInput.click(at: NSPoint(x: rowFrame.midX, y: rowFrame.midY), in: list)
    try await ctx.waitUntil("the list closes", timeout: 3) { listWindow(row) == nil }
    await ctx.sleep(0.3)
  }

  /// The dialog with `control`'s list (`list`: its E2E id) open, light and dark: the window with the list over it.
  @MainActor static func captureOpen(_ ctx: E2EContext, _ w: NSWindow, control: String, list listID: String, _ name: String) async throws {
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let saved = app.preferences.colorScheme
    defer { app.colorScheme = saved }
    try await ctx.env.ensureForeground(w)
    for scheme in [ColorSchemeSetting.light, .dark] {
      app.colorScheme = scheme
      await ctx.sleep(1.2)
      let frame = try ctx.unwrap(E2EViewFrames.frame(control, in: w), control)
      await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.midY), in: w)
      try await ctx.waitUntil("\(control)'s list opens", timeout: 3) { listWindow(listID) != nil }
      await ctx.sleep(0.5)
      let list = try ctx.unwrap(listWindow(listID), "the list's window")
      let region = w.frame
      if let image = E2ECapture.screenImage(in: region) ?? composed(w, over: list, in: region), let png = E2ECapture.pngData(image) {
        _ = ctx.attach(png, name: E2EContext.slug("asks-\(name)-\(scheme.rawValue)") + ".png")
      } else {
        ctx.log("capture \(name)-\(scheme.rawValue): no image")
      }
      await E2EInput.press(.escape, in: list)
      try await ctx.waitUntil("the list closes", timeout: 3) { listWindow(listID) == nil }
    }
  }

  /// Answers the open card with `title`: a button on it, or a row of the main answer's list ("Allow once", "Always
  /// allow", "Always allow every site"), choosing every site first where the title says so. "Allow for this session"
  /// is the main button's "Allow this session".
  @MainActor static func answer(_ ctx: E2EContext, _ title: String, in w: NSWindow) async throws {
    let title = title == "Allow for this session" ? "Allow this session" : title
    let everySite = title.hasSuffix("every site")
    await pastCornerGuard(ctx)
    if everySite, E2EViewFrames.frame("promptModal.button.\(title)", in: w) == nil {
      try await pickEverySite(ctx, w)
    }
    if E2EViewFrames.frame("promptModal.button.\(title)", in: w) != nil {
      let button = try await ctx.visibleControl("promptModal.button.\(title)", in: w, title)
      await E2EInput.click(at: NSPoint(x: button.midX, y: button.midY), in: w)
      return
    }
    // A row of the main answer's list: this session (ticked), once (one site only), a line, always.
    let main = AgentPermissionModalView.allowTitle(.session, everySite: everySite)
    let length: AgentPermissionModalView.Length = title.hasPrefix("Always") ? .always : .once
    let rows: [AgentPermissionModalView.Length?] = try await listHasRow(ctx, w, list: "promptModal.button.\(main).list", 3)
      ? [.session, .once, nil, .always] : [.session, nil, .always]
    let index = try ctx.unwrap(rows.firstIndex(of: length), "\(title) offered")
    try await pick(ctx, w, control: "promptModal.button.\(main).more", row: "promptModal.button.\(main).list.\(index)")
    // An agent Dew can't confirm, on every site: its Always row only chooses Always (the card then says what Always lets
    // in), and its main button grants it: "Always allow" beside a Where dropdown, else the row's own words.
    let granting = [title, AgentPermissionModalView.allowTitle(.always, everySite: false)]
    if length == .always, everySite, let main = granting.first(where: { E2EViewFrames.frame("promptModal.button.\($0)", in: w) != nil }) {
      await pastStepGuard(ctx)
      let button = try await ctx.visibleControl("promptModal.button.\(main)", in: w, main)
      await E2EInput.click(at: NSPoint(x: button.midX, y: button.midY), in: w)
    }
  }

  /// Whether the list `list` (opened from its button, `<list without .list>.more` or the scope's) has a row at `index`;
  /// it's closed again after.
  /// Every site chosen on the open site ask: its "This site ⌄" button where it has one (a chat's card), else the "Every
  /// site" row that ends its main answer's list (a box at a window's top right: one list, as on the corner cards).
  @MainActor static func pickEverySite(_ ctx: E2EContext, _ w: NSWindow) async throws {
    if E2EViewFrames.frame("agentPermission.scope", in: w) != nil {
      try await pick(ctx, w, control: "agentPermission.scope", row: "agentPermission.scope.list.1")
      return await pastStepGuard(ctx)
    }
    // Already chosen: its main answer says every site.
    if E2EViewFrames.frame("promptModal.button.\(AgentPermissionModalView.allowTitle(.session, everySite: true))", in: w) != nil { return }
    let main = AgentPermissionModalView.allowTitle(.session, everySite: false)
    let list = "promptModal.button.\(main).list"
    try await ctx.env.ensureForeground(w)
    await pastCornerGuard(ctx)
    let control = try ctx.unwrap(E2EViewFrames.frame("promptModal.button.\(main).more", in: w), "its list's arrow")
    await E2EInput.click(at: NSPoint(x: control.midX, y: control.midY), in: w)
    try await ctx.waitUntil("its list opens", timeout: 3) { listWindow("\(list).0") != nil }
    let window = try ctx.unwrap(listWindow("\(list).0"), "the list's window")
    let last = try ctx.unwrap((0..<20).last { E2EViewFrames.frame("\(list).\($0)", in: window) != nil }, "its last row")
    let row = try ctx.unwrap(E2EViewFrames.frame("\(list).\(last)", in: window), "Every site")
    await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: window)
    try await ctx.waitUntil("the list closes", timeout: 3) { listWindow("\(list).0") == nil }
    await ctx.sleep(0.3)
    await pastStepGuard(ctx)
  }

  /// Past a card's step guard (`AgentStepGuard`): its main button answers again a double-click's time after where it
  /// applies, or Always, was chosen, as a person who reads it first presses it.
  @MainActor static func pastStepGuard(_ ctx: E2EContext) async {
    await ctx.sleep(NSEvent.doubleClickInterval + 0.1)
  }

  /// Picks `row` of `control`'s list, then presses again as fast as a double-click's second click, in `w` where the
  /// pointer is then (the list's window has gone): at the row's place, or at `second`'s point (read once the first click
  /// is handled). Returns the second press's point in `w`. Rows act on mouse-up, so a card the pick changed is what's
  /// under that second press.
  @MainActor @discardableResult
  static func doubleClick(_ ctx: E2EContext, _ w: NSWindow, control: String, row: String,
                          second: (() -> NSPoint?)? = nil) async throws -> NSPoint {
    try await ctx.env.ensureForeground(w)
    await pastCornerGuard(ctx)
    let frame = try ctx.unwrap(E2EViewFrames.frame(control, in: w), control)
    await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.midY), in: w)
    try await ctx.waitUntil("\(control)'s list opens", timeout: 3) { listWindow(row) != nil }
    let list = try ctx.unwrap(listWindow(row), "the list's window")
    let rowFrame = try ctx.unwrap(E2EViewFrames.frame(row, in: list), row)
    let inList = NSPoint(x: rowFrame.midX, y: rowFrame.midY)
    let started = Date()
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      if let e = E2EInput.mouseEvent(type, at: inList, in: list, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) { E2EInput.dispatch(e) }
      await E2EInput.settle(0.04)
    }
    await E2EInput.settle(0.06)
    w.contentView?.layoutSubtreeIfNeeded()
    let point = second?() ?? w.convertPoint(fromScreen: list.convertPoint(toScreen: inList))
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      if let e = E2EInput.mouseEvent(type, at: point, in: w, clickCount: 2, pressure: type == .leftMouseDown ? 1 : 0) { E2EInput.dispatch(e) }
      await E2EInput.settle(0.04)
    }
    ctx.log("double-click on \(row): the second press \(Int(Date().timeIntervalSince(started) * 1000)) ms after the first, at \(point)")
    try await ctx.waitUntil("the list closes", timeout: 3) { listWindow(row) == nil }
    await ctx.sleep(0.3)
    return point
  }

  @MainActor static func listHasRow(_ ctx: E2EContext, _ w: NSWindow, list: String, _ index: Int) async throws -> Bool {
    try await ctx.env.ensureForeground(w)
    // A box at the top right slides in first: its arrow is where it ends up once that's done.
    await pastCornerGuard(ctx)
    let control = list.hasSuffix(".list") ? String(list.dropLast(5)) + (list.hasPrefix("promptModal.") ? ".more" : "") : list
    let frame = try ctx.unwrap(E2EViewFrames.frame(control, in: w), control)
    await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.midY), in: w)
    try await ctx.waitUntil("\(control)'s list opens", timeout: 3) { listWindow("\(list).0") != nil }
    let window = try ctx.unwrap(listWindow("\(list).0"), "the list's window")
    let has = E2EViewFrames.frame("\(list).\(index)", in: window) != nil
    await E2EInput.press(.escape, in: window)
    try await ctx.waitUntil("the list closes", timeout: 3) { listWindow("\(list).0") == nil }
    await ctx.sleep(0.3)
    return has
  }
}
