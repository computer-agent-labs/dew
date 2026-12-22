#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Tips' tests' own ways in: Tips set up as on a fresh profile, a wait that says what Tips looked like, the tour card's
/// panel and its controls, and a click on them as the window server hands it (`UISuites.addHintsTests`).
@MainActor enum TipsE2E {
  /// Tips as on a profile fresh out of setup, used for half an hour: a hint may show.
  static func tips(_ ctx: E2EContext, used seconds: TimeInterval = 31 * 60, keepOverview: Bool = false) throws -> (AppState, HintSystem) {
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let hints = try ctx.unwrap(app.hints, "Tips")
    if !hints.isEnabled { try ctx.skip("Tips are off in this run (\(hints.offReason ?? "?")): run with --extra \"--hints\"") }
    // What the profile's own state would hold a hint back for: a crash note of the snapshot's, Tips switched off there.
    let note = app.crashNote, tipsOn = app.preferences.enableNudges, fewer = app.preferences.reduceHints
    app.crashNote = nil
    app.setBoolPreference(.enableNudges, true)
    app.setBoolPreference(.reduceHints, false)
    if !app.layout.showLeftPanel { app.layout.showLeftPanel = true }
    // Nothing left open by a test before this one (a modal holds every hint and the tour back), nor a field editor
    // left with the keyboard: a bar that closed while Dew wasn't in front hands the keyboard back only once it is,
    // and a field with the keyboard is typing, which holds every hint back.
    let modals = E2ECommandDriver.system?.env.modals
    modals?.dismiss()
    let before = Set(freshNewPages(app).map(\.id))
    if let window = app.window, window.firstResponder is NSTextView { window.makeFirstResponder(nil) }
    ctx.onCleanup {
      modals?.dismiss()
      hints.startOverForTests()
      leaveLanding(app, keeping: before)
      app.crashNote = note
      app.setBoolPreference(.enableNudges, tipsOn)
      app.setBoolPreference(.reduceHints, fewer)
      for toast in app.toasts.toasts { app.toasts.dismiss(id: toast.id) }
    }
    for toast in app.toasts.toasts { app.toasts.dismiss(id: toast.id) }
    hints.startOverForTests()
    // Silence background hints that test setup (row clicks, workspaces, pages) would otherwise open accidentally.
    hints.send(.signal(.recentPagesOpened))
    hints.send(.signal(.sideOpened))
    hints.send(.signal(.quickOpened))
    hints.send(.signal(.sidebarCreateOpened))
    hints.send(.signal(.agentsHubOpened))
    hints.send(.signal(.workspaceArchived))
    if !keepOverview { hints.send(.command(.showAllWorkspaces, via: .other)) }
    if seconds > 0 { hints.advance(by: seconds, using: true) }
    return (app, hints)
  }

  private static func freshNewPages(_ app: AppState) -> [BrowserTab] {
    app.library.workspaces.filter { !$0.isPrivate }.flatMap(\.tabs).filter(\.isFreshNewPage)
  }

  /// Gives up the New Page the walkthrough after Set Up ends on, and its search: a modal, which holds the next card back.
  static func leaveLanding(_ app: AppState, keeping kept: Set<UUID> = []) {
    E2ECommandDriver.system?.env.modals.dismiss()
    for page in freshNewPages(app) where !kept.contains(page.id) { app.actions.discardNewPage(page) }
  }

  /// A wait that says what Tips looked like when it gave up.
  static func wait(_ ctx: E2EContext, _ hints: HintSystem, _ what: String, timeout: TimeInterval = 5,
                       _ condition: @MainActor () -> Bool) async throws {
    do {
      try await ctx.waitUntil(what, timeout: timeout) { condition() }
    } catch {
      var state = hints.state()
      state["ledger"] = nil
      ctx.log("Tips when \"\(what)\" gave up: \(DewCommands.json(state).replacingOccurrences(of: "\n", with: " "))")
      if let p = HintPresenter.lastShown { ctx.log("presenter: \(p.debugState)") }
      throw error
    }
  }

  /// The card UI's panel over `w` (a child window that never takes the keyboard), while a card is on screen.
  static func cardPanel(_ w: NSWindow) -> HintPanel? {
    (w.childWindows ?? []).compactMap { $0 as? HintPanel }.first { $0.isVisible }
  }

  /// `w` with its tour card laid over it as the window server lays them (a window capture alone leaves the card's panel
  /// out), attached as `name`.png; the window alone when there's no card.
  static func keepWithCard(_ ctx: E2EContext, _ w: NSWindow, _ name: String) {
    @MainActor func layered() -> CGImage? {
      guard let base = E2ECapture.windowImage(w), w.frame.width > 0,
            let context = CGContext(data: nil, width: base.width, height: base.height, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return nil }
      let scale = CGFloat(base.width) / w.frame.width
      context.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
      if let layer = cardPanel(w), layer.alphaValue > 0, let image = E2ECapture.windowImage(layer) {
        let f = layer.frame
        context.setAlpha(layer.alphaValue)
        context.draw(image, in: CGRect(x: (f.minX - w.frame.minX) * scale, y: (f.minY - w.frame.minY) * scale,
                                       width: f.width * scale, height: f.height * scale))
        context.setAlpha(1)
      }
      return context.makeImage()
    }
    if let image = layered(), let png = E2ECapture.pngData(image) { _ = ctx.attach(png, name: name + ".png") } else { ctx.capture(w, name) }
  }

  /// A control on the shown card (`hint.card.gotIt`, `tour.card.skip`…), in its panel's coordinates.
  static func onCard(_ w: NSWindow, _ id: String) -> NSRect? {
    cardPanel(w).flatMap { E2EViewFrames.frame(id, in: $0) }
  }

  /// Clicks a control on the shown card: a press and a release handed to the panel, as the window server hands the
  /// pointer's. The card has come in by then (its buttons answer once it has).
  @discardableResult
  static func clickOnCard(_ ctx: E2EContext, _ hints: HintSystem, _ w: NSWindow, _ id: String,
                             film: E2EWindowFilm? = nil) async throws -> NSRect {
    // On screen and at rest: a card on its way out, or holding and gliding to the next step, takes no clicks.
    @MainActor func ready() -> Bool {
      onCard(w, id) != nil && HintPresenter.lastShown?.stage == .shown && cardPanel(w)?.alphaValue == 1
        && HintPresenter.lastShown?.holding != true && HintPresenter.lastShown?.gliding != true
    }
    try await wait(ctx, hints, "the card's \(id) is on screen") { ready() }
    await ctx.sleep(0.5)
    try await wait(ctx, hints, "the card's \(id) is still on screen") { ready() }
    let panel = try ctx.unwrap(cardPanel(w), "the card's panel")
    let frame = try ctx.unwrap(E2EViewFrames.frame(id, in: panel), "\(id) on the card")
    // (A film of the tour shows where the click landed: `E2EWindowFilm`.)
    film?.click(at: w.convertPoint(fromScreen: panel.convertPoint(toScreen: NSPoint(x: frame.midX, y: frame.midY))))
    let panelFrame = panel.frame
    await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.midY), in: panel)
    return panelFrame
  }

  static func cardWords(_ parts: [HintTextPart]) -> String {
    parts.map { part -> String in
      switch part {
      case .text(let s), .emphasis(let s): s
      case .keys(let k): "[" + k.joined() + "]"
      case .icon(let i): "{" + i + "}"
      }
    }.joined()
  }

  /// A tour card's "Turn on AI" opens Settings at AI, the card aside: AI is turned on there, as
  /// the person would, and Settings closed; the tour carries on from the same step.
  static func turnOnAIInSettings(_ ctx: E2EContext, _ app: AppState, _ hints: HintSystem, _ ai: AIControls) async throws {
    let env = try ctx.unwrap(app.commandSystem?.env, "the commands' environment")
    try await ctx.waitUntil("Turn on AI opens Settings at AI, the card aside", timeout: 3) {
      if case .accountPreferences(.dewAgent)? = env.modals.modal { return hints.tourCard?.hidden != false }
      return false
    }
    let step = hints.tourStep
    ai.enabled = true
    ai.set(.chat, on: true)
    env.modals.dismiss()
    try await ctx.waitUntil("Settings closed", timeout: 3) { env.modals.modal == nil }
    ctx.expectEqual(hints.tourStep, step, "the tour kept its step while Settings was up")
  }
}
