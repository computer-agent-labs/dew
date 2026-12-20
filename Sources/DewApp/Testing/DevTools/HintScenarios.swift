#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// The cards these scenarios put up are AppKit's (`HintPanel`, `HintHostingView`, `HintPresenter` in
// Sources/DewApp/Hints).

/// The Tips cards' UI scenarios (`UIScenarios`: `hintcard`, `hintrow`, `tourstep1`…): each puts a card up over the
/// demo data in a forced light or dark window, and its snapshot is the main window with the card's panel drawn where
/// it floats (a window's own snapshot leaves its child windows out).
///
/// The cards are the real system's: `HintSystem` builds each model (the catalog's words, the keys as they are) and
/// shows it through its scenario entry (`showForScenario`), since Tips' pacing is off in a scenario run; the tour's
/// steps are in the real Playground with its practice rows. What the card UI then does (placing, "Got it!", a mastered
/// card's ✓) runs as in use.
@MainActor
enum HintScenarios {
  /// The window's frame before `hintnarrow` made it as narrow as it goes (its reset puts it back).
  private static var frameBefore: NSRect?
  private static var token = 9000
  /// What a side tip scenario changes, as it was before it: the pages there were (it opens a New Page, a Side one or an
  /// incognito workspace's), the sidebar shown and the Side Page's panel.
  private static var sideTipBefore: (tabs: Set<UUID>, sidebar: Bool, sidePanel: Bool)?
  /// The workspace the window was on before a tour scenario took it to the Playground.
  private static weak var home: Workspace?

  static func perform(_ name: String, app: AppState, window: NSWindow) async {
    // A debug build's automated run only (`HintChecks.scenarios`; the cards' other checks run in
    // ReleaseE2E too): a published build launched with `--ui-scenario=hintcard` shows nothing.
    guard HintChecks.scenarios else { return }
    let dark = name.hasSuffix("dark")
    let scene = dark ? String(name.dropLast(4)) : name
    // The Mac's own appearance too, so a light scene stays light on a Mac set to dark.
    NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    app.preferences.colorScheme = dark ? .dark : .light
    // `-hintLive`: on the shown desktop the frame's glass and the cards' show what's really behind them.
    if HintLook.live { app.showsStandInDesktop = false }
    if HintLook.rowSidebar { app.setBoolPreference(.classicSidebar, false) }
    if HintLook.classicKeys, let env = app.commandSystem?.env, env.shortcuts.mappingMode != .classic {
      env.setMappingMode(.classic)
    }
    app.updatePalette()
    if scene == "hintnarrow" {
      frameBefore = window.frame
      var frame = window.frame
      frame.origin.y += frame.height - 620
      frame.size = NSSize(width: Metrics.windowMinSize.width, height: 620)
      window.setFrame(frame, display: true)
    }
    app.refreshDisplayedTabs(immediately: true)
    try? await Task.sleep(for: .milliseconds(500))
    if scene == "hintnarrow" {
      // A window this narrow floats its sidebar and hides it: shown, so the card has its control.
      withAppAnimation(.fastSnap) { app.layout.showLeftPanel = true }
      try? await Task.sleep(for: .milliseconds(500))
    }
    guard let hints = app.hints else { return }
    let number = window.windowNumber
    token += 1
    switch scene {
    case "hintcard", "hintnarrow":
      // Any hint of the catalog by its id (`-hintScenarioHint`); a compact one in the sidebar footer.
      let hint = HintLook.scenarioHint ?? .overview
      if HintCatalog.definition(hint)?.style == .compact {
        hints.showForScenario(compact: hint, in: app)
      } else {
        hints.showForScenario(card: hints.cardModel(hint, token: token, window: number))
      }
    case "sidetipbar", "sidetipbarnarrow", "sidetipnewpage", "sidetipnewpagewide", "sidetipside", "sidetipprivate":
      // Lazy Search's Site Search tip ("yt", then Tab): over a page on the floating bar (wide: beside the row; narrow:
      // over the bar), and on a New Page's own search (main, wide, Side Page, incognito). Tips' pacing is off in a
      // scenario run; the side tip is contextual, so it only needs Tips on (`--hints`).
      guard let env = app.commandSystem?.env else { return }
      sideTipBefore = (Set(app.library.workspaces.flatMap { $0.tabs.map(\.id) }), app.layout.showLeftPanel, app.rightPanel.showing)
      let screen = window.screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
      let width: CGFloat = switch scene {
      case "sidetipbar": 1500
      case "sidetipnewpagewide": 1760
      case "sidetipbarnarrow": 1180
      default: 1280
      }
      frameBefore = window.frame
      let size = NSSize(width: min(width, screen.width), height: min(820, screen.height))
      window.setFrame(NSRect(x: screen.minX, y: screen.maxY - size.height, width: size.width, height: size.height), display: true)
      try? await Task.sleep(for: .milliseconds(500))
      // Wide: the pane has room right of the rows' card with the sidebar hidden (the test Mac's screen is 1600 pt).
      if scene == "sidetipnewpagewide" { app.layout.showLeftPanel = false }
      try? await Task.sleep(for: .milliseconds(400))
      switch scene {
      case "sidetipbar", "sidetipbarnarrow": env.run(.lazySearch)
      case "sidetipside": env.run(.newPageInSide, keyboardShortcut: true)
      case "sidetipprivate": env.run(.createPrivateWorkspace)
      default: env.run(.newPage, keyboardShortcut: true)
      }
      try? await Task.sleep(for: .milliseconds(900))
      let policy = AnimationPolicy.app
      AnimationPolicy.app = .disabled
      env.currentLazySearchModel()?.searchText = "yt"
      try? await Task.sleep(for: .milliseconds(1200))
      AnimationPolicy.app = policy
    case "hintrow":
      hints.showForScenario(card: hints.cardModel(.folder, token: token, window: number))
    case "hintmastered":
      // The hint's "going home": up, then mastered a moment before the snapshot (the ✓).
      var model = hints.cardModel(.overview, token: token, window: number)
      hints.showForScenario(card: model)
      try? await Task.sleep(for: .milliseconds(900))
      // `hintmastered-check.png`: the ✓ where the glyph was; `hintmastered-clip/`: the card over the window from the ✓
      // until it has gone home. The scenario's own snapshot comes after: the window with the card gone.
      guard let panel = NSApp.windows.first(where: { $0 is HintPanel && $0.isVisible }) else { return }
      async let home = record(window: window, panel: panel, rect: screenRect(panel.frame.insetBy(dx: -40, dy: -40)), seconds: 1.5)
      try? await Task.sleep(for: .milliseconds(100))
      model?.mastered = true
      hints.showForScenario(card: model)
      try? await Task.sleep(for: .milliseconds(450))
      writeSnapshot(name: "hintmastered-check", window: window, dir: UIScenarios.snapshotDir)
      writeClip(await home, to: "hintmastered-clip", every: 3)
      return
    case "hintentrance":
      // The card's entrance, frame by frame, each way it can come in (`hintentrance-clip/settle|rise|fade/`): the card
      // over the window, from just before it shows. The panel is made by a first card, so its window is known before
      // the ones recorded.
      let before = HintLook.entrance
      hints.showForScenario(card: hints.cardModel(.overview, token: token, window: number))
      try? await Task.sleep(for: .milliseconds(900))
      for entrance in HintLook.Entrance.allCases {
        hints.showForScenario(card: nil)
        try? await Task.sleep(for: .milliseconds(600))
        guard let panel = NSApp.windows.first(where: { $0 is HintPanel }) else { break }
        HintLook.entrance = entrance
        async let frames = record(window: window, panel: panel, rect: screenRect(panel.frame.insetBy(dx: -40, dy: -40)), seconds: 0.9)
        try? await Task.sleep(for: .milliseconds(100))
        token += 1
        hints.showForScenario(card: hints.cardModel(.overview, token: token, window: number))
        writeClip(await frames, to: "hintentrance-clip/\(entrance.rawValue)", every: 2)
      }
      HintLook.entrance = before
      return
    case "tourdraw":
      // Tour cards coming in and their circle and line drawing in (`tourdraw-<step>/`): the main window's top left
      // with the card over it, from just before the card shows.
      // A first showing of each makes the panel and settles the window, so the recording starts from a known state.
      // Every card in the walkthrough's order. `place`: where in the window the
      // recording is (0 the top left, 1 the top right, 2 the bottom middle); `away`: Hop's second half, gone home.
      let takes: [(name: String, step: TourStep, part: Int?, place: Int, away: Bool)] = [
        ("02-locked", .sidebar, 0, 0, false), ("03-pages", .sidebar, 1, 0, false),
        ("04-side", .sidebar, 2, 0, false), ("05-search", .lazySearch, nil, 0, false), ("06-done", .done, nil, 0, false),
        ("07-workspaces", .workspaceRow, nil, 0, false), ("08-hop", .workspaces, nil, 0, false),
        ("09-comeback", .workspaces, nil, 0, true), ("10-split", .split, nil, 0, false), ("11-dew-agent", .askDew, nil, 1, false),
        ("12-finale", .finale, nil, 2, false),
      ]
      let only = ProcessInfo.processInfo.environment["DEW_TOURDRAW_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }
      for take in takes where only.map({ list in list.contains { take.name.hasSuffix($0) } }) ?? true {
        hints.scenarioSidebarPart = take.part
        await stage(take.step, app: app)
        app.actions.playground?.liveState.showsSections = take.step == .sidebar
        // (Hop's second half, Dew Agent's card and the last one are in the person's own workspace.)
        if take.away || take.step == .askDew || take.step == .finale, let home {
          app.actions.hints.automated { app.actions.goToWorkspace(home, userInitiated: false) }
        }
        app.refreshDisplayedTabs(immediately: true)
        if take.step == .workspaces {
          try? await Task.sleep(for: .milliseconds(500))
          app.workspaceRow?.pinOpen()
        }
        try? await Task.sleep(for: .milliseconds(900))
        hints.showForScenario(tour: tour(take.step, hints: hints, window: number))
        try? await Task.sleep(for: .milliseconds(1800))
        hints.showForScenario(tour: nil)
        try? await Task.sleep(for: .milliseconds(700))
        guard let panel = NSApp.windows.first(where: { $0 is HintPanel }) else { continue }
        let frame = window.frame
        let size = CGSize(width: min(frame.width, 860), height: min(frame.height, take.place == 2 ? 520 : 640))
        let corner: CGRect = switch take.place {
        case 1: CGRect(x: frame.maxX - size.width, y: frame.maxY - size.height, width: size.width, height: size.height)
        case 2: CGRect(x: frame.midX - size.width / 2, y: frame.minY, width: size.width, height: size.height)
        default: CGRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height)
        }
        async let drawing = record(window: window, panel: panel, rect: screenRect(corner), seconds: 2.2)
        try? await Task.sleep(for: .milliseconds(100))
        hints.showForScenario(tour: tour(take.step, hints: hints, window: number))
        writeClip(await drawing, to: "tourdraw-\(take.name)", every: 3)
        hints.showForScenario(tour: nil)
        if app.workspaceRow?.isPinned == true { app.workspaceRow?.dismiss() }
        try? await Task.sleep(for: .milliseconds(400))
      }
      return
    case "hintchecks":
      await checks(app: app, window: window, hints: hints)
      return
    case "hintrealclick":
      await realClicks(app: app, window: window, hints: hints)
      return
    case "hintclick":
      // A click on "Got it!" through the panel's own event path: the card answers at the first click, and the main
      // window keeps the keyboard. What happened goes into `hintclick.txt`.
      hints.showForScenario(card: hints.cardModel(.overview, token: token, window: number))
      try? await Task.sleep(for: .milliseconds(1200))
      let keyBefore = NSApp.keyWindow, responderBefore = window.firstResponder
      var lines: [String] = []
      if let panel = NSApp.windows.first(where: { $0 is HintPanel && $0.isVisible }) {
        // "Got it!" is at the right end of the card's last row, about 76 pt wide (the panel's clear room is round the
        // card).
        let m = HintCardMetrics.self, room = HintPresenter.shownRoom
        let point = NSPoint(x: room.left + m.width - m.padding - 38, y: room.bottom + m.padding + 15)
        lines.append("panel frame \(panel.frame), click at \(point)")
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
          if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
            panel.sendEvent(event)
          }
          try? await Task.sleep(for: .milliseconds(60))
        }
        try? await Task.sleep(for: .milliseconds(500))
        lines.append("answered at the first click: \(hints.card == nil); the system heard: \(hints.lastCardEnding.map { "\($0.ending.rawValue)" } ?? "nothing")")
        lines.append("panel is key: \(panel.isKeyWindow), can become key: \(panel.canBecomeKey)")
        lines.append("key window unchanged: \(NSApp.keyWindow === keyBefore)")
        lines.append("first responder unchanged: \(window.firstResponder === responderBefore)")
        lines.append("panel gone after its exit: \(!panel.isVisible)")
      } else {
        lines.append("no panel")
      }
      try? lines.joined(separator: "\n").write(to: UIScenarios.snapshotDir.appendingPathComponent("hintclick.txt"), atomically: true, encoding: .utf8)
      return
    case "hintlong":
      let parts: [HintTextPart] = [
        .text("When a tip has more to say than fits on a line or two, like this one, press "),
        .keys(["command", "shift", "k"]),
        .text(" and the card simply grows taller to hold it all. Nothing is ever cut short, however long it runs."),
      ]
      hints.showForScenario(card: HintCardModel(token: token, hint: .split, icon: "rectangle.righthalf.inset.filled",
                                             title: "A title long enough to run onto a second line",
                                             body: "When a tip has more to say than fits on a line or two, like this one, press  and the card simply grows taller to hold it all. Nothing is ever cut short, however long it runs.",
                                             bodyParts: parts, keys: ["command", "shift", "k"], anchor: .activePageRow,
                                             windowNumber: number, mastered: false))
    case "tourstep1":
      await stage(.lazySearch, app: app)
      hints.showForScenario(tour: tour(.lazySearch, hints: hints, window: number))
    case "tourstep2":
      // The practice page in front is the row the card points at; the system shows its ✓, which the card says to
      // click, without the pointer on it (`tourDoneRow`).
      await stage(.done, app: app)
      hints.showForScenario(tour: tour(.done, hints: hints, window: number))
    case "tourstep3":
      await stage(.split, app: app)
      hints.showForScenario(tour: tour(.split, hints: hints, window: number))
    case "tourstep4":
      await stage(.workspaces, app: app)
      hints.showForScenario(tour: tour(.workspaces, hints: hints, window: number))
    case "toursidebar", "toursidebar2", "toursidebar3", "toursidebar4":
      // The sidebar's parts with their drop areas, as the step shows them (one part at a time with
      // `-hintSidebarSteps one`: the scene's number is the part).
      hints.scenarioSidebarPart = Int(scene.dropFirst("toursidebar".count)).map { $0 - 1 } ?? 0
      await stage(.sidebar, app: app)
      app.actions.playground?.liveState.showsSections = true
      app.refreshDisplayedTabs(immediately: true)
      try? await Task.sleep(for: .milliseconds(700))
      hints.showForScenario(tour: tour(.sidebar, hints: hints, window: number))
    case "tourrow":
      // The row still closed: the card points at the workspace's name.
      await stage(.workspaceRow, app: app)
      hints.showForScenario(tour: tour(.workspaceRow, hints: hints, window: number))
    case "tourhop":
      // The row open and pinned, as the step opens it: the card points at the tile to go back to.
      await stage(.workspaces, app: app)
      // (Without its drip on a desktop that isn't shown: a display link doesn't tick for a window there.)
      if !NSApp.isActive { AnimationPolicy.app = .disabled }
      app.workspaceRow?.pinOpen()
      try? await Task.sleep(for: .milliseconds(1500))
      if let row = app.workspaceRow {
        let lines = "active \(NSApp.isActive) key \(window.isKeyWindow) visible \(row.isVisible) interactive \(row.isInteractive) pinned \(row.isPinned) "
          + "rowFrame \(row.rowFrame) view \(String(describing: row.view?.frame)) inWindow \(row.view?.window != nil) hidden \(row.view?.isHiddenOrHasHiddenAncestor ?? true)"
        try? lines.write(to: UIScenarios.snapshotDir.appendingPathComponent("tourhop-row.txt"), atomically: true, encoding: .utf8)
      }
      hints.showForScenario(tour: tour(.workspaces, hints: hints, window: number))
    case "tourhopback":
      // Its second half: gone to the workspace they came from, the row open again, the card asking them back.
      await stage(.workspaces, app: app)
      if !NSApp.isActive { AnimationPolicy.app = .disabled }
      if let home { app.actions.hints.automated { app.actions.goToWorkspace(home, userInitiated: false) } }
      app.refreshDisplayedTabs(immediately: true)
      try? await Task.sleep(for: .milliseconds(700))
      app.workspaceRow?.pinOpen()
      try? await Task.sleep(for: .milliseconds(1500))
      hints.showForScenario(tour: tour(.workspaces, hints: hints, window: number))
    case "tourstep5":
      await stage(.askDew, app: app)
      hints.showForScenario(tour: tour(.askDew, hints: hints, window: number))
    case "tourfinale":
      await stage(.finale, app: app)
      hints.showForScenario(tour: tour(.finale, hints: hints, window: number))
    default:
      break
    }
    // The card's entrance, then its line and ring.
    try? await Task.sleep(for: .milliseconds(1900))
  }

  static func reset(_ name: String, app: AppState, window: NSWindow?) async {
    guard HintChecks.scenarios else { return }
    // A side tip scenario's search closed, its New Page (main or Side) and incognito workspace gone, the sidebar and the
    // Side Page's panel as they were.
    if let before = sideTipBefore {
      sideTipBefore = nil
      app.commandSystem?.env.modals.dismiss()
      for ws in app.library.workspaces where ws.isPrivate { app.actions.deleteWorkspace(ws, undoable: false, userInitiated: false) }
      for tab in app.library.workspaces.flatMap(\.tabs) where !before.tabs.contains(tab.id) {
        app.actions.removeTab(tab, userInitiated: false, canUndo: false)
      }
      app.rightPanel.showing = before.sidePanel
      app.layout.showLeftPanel = before.sidebar
    }
    app.hints?.showForScenario(card: nil)
    app.hints?.showForScenario(compact: nil, in: app)
    app.hints?.showForScenario(tour: nil)
    app.hints?.holdsTimers = false
    app.hints?.scenarioSidebarPart = nil
    app.actions.playground?.liveState.showsSections = false
    if app.workspaceRow?.isPinned == true { app.workspaceRow?.dismiss() }
    AnimationPolicy.app = AnimationPolicy(enabled: app.preferences.enableAnimations)
    // The Playground goes as the tour puts it away, the window back where it was.
    if app.actions.playground != nil {
      app.actions.putAwayPlayground(home: home)
      app.refreshDisplayedTabs(immediately: true)
    }
    home = nil
    try? await Task.sleep(for: .milliseconds(350))
    if let frame = frameBefore, let window {
      window.setFrame(frame, display: true)
      frameBefore = nil
    }
    NSApp.appearance = nil
    app.preferences.colorScheme = .magic
    app.updatePalette()
  }

  /// The tour's stage as a step finds it: the Playground made right after the demo's workspace and in front (for the
  /// Dew Agent step and the last card it is there but left, as after the Workspaces step), with the page in front the
  /// step's own: for the first step one that isn't the page it asks for, after it the page that was found.
  private static func stage(_ step: TourStep, app: AppState) async {
    let actions = app.actions
    if home == nil { home = app.currentWorkspace }
    let playground = actions.makePlayground(after: home)
    actions.hints.automated {
      let found = playground.primaryTabs.first(where: { $0.title == TourScript.practicePage })
      let other = playground.primaryTabs.first(where: { $0.title != TourScript.practicePage })
      playground.primaryTab = (step == .lazySearch ? other : found) ?? playground.primaryTabs.first
      if step != .askDew, step != .finale { actions.goToWorkspace(playground, userInitiated: false) }
    }
    app.refreshDisplayedTabs(immediately: true)
    // The sidebar's rows for the workspace now in front: the card is placed beside one.
    try? await Task.sleep(for: .milliseconds(700))
  }

  /// A step's card as the tour shows it.
  private static func tour(_ step: TourStep, hints: HintSystem, window: Int) -> TourCardModel {
    hints.tourModel(step, cohort: .fresh, resumed: false, hidden: false, window: window)
  }

  // MARK: Checks

  @MainActor private final class Reports { var lines: [String] = [] }

  /// What a scenario can prove without a real pointer (`hintchecks.txt`): a hint left alone never times out (Tips' own
  /// clock moved a minute: it's still up, no ending heard); the pointer on the card and off it change nothing (pointer
  /// moves handed to the card's own view); outside the card's outline the panel takes no click and is clear, so the
  /// window under the pointer there is the main one.
  private static func checks(app: AppState, window: NSWindow, hints: HintSystem) async {
    var lines: [String] = []
    // The system's timers only move with `advance` from here on (the scenario's reset lets them run again).
    hints.holdsTimers = true
    func show() -> Int {
      token += 1
      hints.showForScenario(card: hints.cardModel(.overview, token: token, window: window.windowNumber))
      return token
    }
    func wait(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
    func ended(_ token: Int) -> Bool { hints.lastCardEnding.map { $0.token == token } ?? false }
    func panelUp() -> Bool { NSApp.windows.contains { $0 is HintPanel && $0.isVisible } }
    func moved(to point: NSPoint, in panel: NSWindow) {
      guard let view = panel.contentView as? HintHostingView,
            let event = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
      else { return }
      view.mouseMoved(with: event)
    }

    // 1. Left alone.
    lines.append("a card never times out (Tips' clock, moved with advance)")
    let first = show()
    await wait(600)
    lines.append("1. left alone: the card UI said it's on screen: \(hints.isCardOnScreen); its panel is up: \(panelUp())")
    // (The clock is the real one moved on: the waits here count too.)
    hints.advance(by: 60)
    await wait(300)
    lines.append("   a minute on: still up: \(hints.card != nil && panelUp()); an ending heard: \(ended(first))")
    hints.showForScenario(card: nil)
    await wait(600)
    lines.append("   taken down: its panel is gone: \(!panelUp())")

    // 2. The pointer on the card and off it: it stays either way.
    await wait(300)
    let second = show()
    await wait(600)
    if let panel = NSApp.windows.first(where: { $0 is HintPanel && $0.isVisible }) {
      let inside = NSPoint(x: panel.frame.width / 2, y: panel.frame.height / 2), outside = NSPoint(x: 3, y: 3)
      moved(to: inside, in: panel)
      hints.advance(by: 60)
      await wait(300)
      lines.append("2. pointer on the card for 60 s: still up: \(hints.card != nil && panelUp()); an ending heard: \(ended(second))")
      moved(to: outside, in: panel)
      hints.advance(by: 60)
      await wait(300)
      lines.append("   pointer off the card, 60 s later: still up: \(hints.card != nil && panelUp()); an ending heard: \(ended(second))")
      hints.showForScenario(card: nil)
      await wait(600)
      lines.append("   taken down: its panel is gone: \(!panelUp())")
    } else {
      lines.append("2. no panel")
    }

    // 3. Outside the card's outline.
    await wait(500)
    _ = show()
    await wait(900)
    if let panel = NSApp.windows.first(where: { $0 is HintPanel && $0.isVisible }), let view = panel.contentView as? HintHostingView {
      let m = HintCardMetrics.self, room = HintPresenter.shownRoom
      let size = panel.frame.size
      lines.append("   the panel's clear room round the card: top \(room.top), left \(room.left), bottom \(room.bottom), right \(room.right) pt")
      // From the panel's top left: its clear room's far corner, beside the tip (in the tip's row, past its foot),
      // just past the card's right and bottom edges, and the card's middle.
      let spots: [(String, CGPoint, Bool)] = [
        ("clear room's corner", CGPoint(x: size.width - 2, y: size.height - 2), false),
        ("beside the tip", CGPoint(x: room.left + m.tipInset + m.tipHalfWidth + 8, y: room.top + 2), false),
        ("2 pt right of the card", CGPoint(x: size.width - room.right + 2, y: size.height / 2), false),
        ("2 pt under the card", CGPoint(x: size.width / 2, y: size.height - room.bottom + 2), false),
        ("the card's middle", CGPoint(x: size.width / 2, y: size.height / 2), true),
        ("the tip's middle", CGPoint(x: room.left + m.tipInset, y: room.top + m.tipLength - 2), true),
      ]
      let image = WindowSnapshot.image(of: panel)
      let scale = image.map { CGFloat($0.width) / size.width } ?? 1
      lines.append("3. outside the outline (panel \(Int(size.width)) × \(Int(size.height)) pt, window \(panel.windowNumber); main window \(window.windowNumber)):")
      for (name, spot, onCard) in spots {
        let inWindow = NSPoint(x: spot.x, y: size.height - spot.y)
        let hit = view.hitTest(inWindow) != nil
        let alpha = image.flatMap { Self.alpha(of: $0, at: CGPoint(x: spot.x * scale, y: spot.y * scale)) }
        let onScreen = NSPoint(x: panel.frame.minX + inWindow.x, y: panel.frame.minY + inWindow.y)
        let under = NSWindow.windowNumber(at: onScreen, belowWindowWithWindowNumber: 0)
        lines.append("   \(name): the card takes a click: \(hit) (expected \(onCard)); drawn alpha \(alpha.map(String.init) ?? "?")/255; "
          + "window the window server says is under it: \(under)")
      }
      // What the window server's answer above is worth: the app's windows front to back, on the desktop in use and on
      // every desktop (on a desktop that isn't shown, the first list has neither window).
      lines.append("   the app's windows on the desktop in use, front to back: \(NSWindow.windowNumbers(options: []) ?? [])")
      lines.append("   on every desktop: \(NSWindow.windowNumbers(options: [.allSpaces]) ?? [])")
      lines.append("   the panel ignores mouse events: \(panel.ignoresMouseEvents); is on the desktop in use: \(panel.isOnActiveSpace); "
        + "the main window is: \(window.isOnActiveSpace)")
      // A press handed to the panel in its clear room is handed on to the main window, and does nothing to the card.
      let forwarded = Reports()
      HintPanel.onForward = { forwarded.lines.append("\($0.rawValue)") }
      let corner = NSPoint(x: size.width - 2, y: 2)
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        if let event = NSEvent.mouseEvent(with: type, location: corner, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
          panel.sendEvent(event)
        }
        await wait(60)
      }
      await wait(300)
      HintPanel.onForward = nil
      lines.append("   a click handed to the panel in its clear room: handed on to the main window: \(forwarded.lines.count == 2); "
        + "the card still up: \(hints.card != nil)")
    } else {
      lines.append("3. no panel")
    }
    try? lines.joined(separator: "\n").write(to: UIScenarios.snapshotDir.appendingPathComponent("hintchecks.txt"), atomically: true, encoding: .utf8)
  }

  /// Real clicks, posted to the window server as the pointer's (`hintrealclick.txt`): one on "Got it!", which the card
  /// must answer, and one in the panel's clear room over the sidebar's New Page row, which must reach the row under it.
  /// Needs the shown desktop, Dew in front and Accessibility permission. Without the permission macOS drops posted
  /// clicks, and the file says so; the two are then done the nearest way left: each press goes to the window the
  /// window server itself names as the one a click lands on at that point, through that window's own event path.
  private static func realClicks(app: AppState, window: NSWindow, hints: HintSystem) async {
    var lines: [String] = []
    func wait(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
    let screenHeight = NSScreen.screens.first?.frame.height ?? 0
    func under(_ point: NSPoint) -> Int { NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) }
    // Background mode posts no real input (`E2ERealInput`): the nearest way left, as without the permission.
    let posts = AXIsProcessTrusted() && E2ERealInput.canPost
    func click(_ point: NSPoint) async {
      if posts {
        let at = CGPoint(x: point.x, y: screenHeight - point.y)
        for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
          E2ERealInput.post(CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: at, mouseButton: .left))
          await wait(type == .mouseMoved ? 150 : 60)
        }
      } else if let target = NSApp.window(withWindowNumber: under(point)) {
        // Routed as the window server would: to the window it names. The same window gets the release, as a press's does.
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
          if let event = NSEvent.mouseEvent(with: type, location: target.convertPoint(fromScreen: point), modifierFlags: [],
                                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber, context: nil,
                                            eventNumber: 0, clickCount: 1, pressure: 1) {
            target.sendEvent(event)
          }
          await wait(60)
        }
      }
    }
    let pointerBefore = CGEvent(source: nil)?.location
    if !NSApp.isActive {
      NSApp.activate(ignoringOtherApps: true)
      await wait(500)
    }
    lines.append("Dew in front: \(NSApp.isActive); main window key: \(window.isKeyWindow); on the desktop in use: \(window.isOnActiveSpace); "
      + "Accessibility permission: \(posts)")
    lines.append(posts ? "clicks: posted to the window server as the pointer's (HID level)"
                 : "clicks: NOT posted (macOS drops posted clicks without Accessibility permission). Each press is sent to the window "
                   + "the window server names for its point, through that window's own event path")

    // 1. On "Got it!".
    token += 1
    hints.showForScenario(card: hints.cardModel(.overview, token: token, window: window.windowNumber))
    await wait(1300)
    if let panel = NSApp.windows.first(where: { $0 is HintPanel && $0.isVisible }) {
      let m = HintCardMetrics.self, room = HintPresenter.shownRoom
      let button = NSPoint(x: panel.frame.minX + room.left + m.width - m.padding - 38,
                           y: panel.frame.minY + room.bottom + m.padding + 15)
      let middle = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
      lines.append("   the card's middle at \(middle): the window a click lands on there: \(under(middle))")
      lines.append("1. \"Got it!\" at \(button): the window a click lands on there: \(under(button)) (panel \(panel.windowNumber), main \(window.windowNumber))")
      let keyBefore = NSApp.keyWindow, responderBefore = window.firstResponder
      await click(button)
      await wait(700)
      lines.append("   a real click there answered the card: \(hints.card == nil); key window unchanged: \(NSApp.keyWindow === keyBefore); "
        + "first responder unchanged: \(window.firstResponder === responderBefore)")
    } else {
      lines.append("1. no panel")
    }
    hints.showForScenario(card: nil)
    await wait(600)

    // 2. In the panel's clear room, over the bottom of the sidebar's New Page row. The room is widened for this (in use
    // it stops short of the row), so the press has to pass through the panel to reach the row.
    HintPresenter.extraRoom = 12
    let forwarded = Reports()
    HintPanel.onForward = { forwarded.lines.append("\($0.rawValue)") }
    token += 1
    hints.showForScenario(card: hints.cardModel(.overview, token: token, window: window.windowNumber))
    await wait(1300)
    if let panel = NSApp.windows.first(where: { $0 is HintPanel && $0.isVisible }),
       let frame = HintAnchors.visibleFrame(.newPageButton, in: window) {
      let spot = window.convertPoint(toScreen: NSPoint(x: frame.midX, y: frame.minY + 2))
      let modals = app.commandSystem?.env.modals
      lines.append("2. the New Page row, 2 pt up from its bottom edge, at \(spot): inside the panel's frame: \(panel.frame.contains(spot)); "
        + "the window a click lands on there: \(under(spot)); Lazy Search open before: \(modals?.modal != nil)")
      await click(spot)
      await wait(900)
      lines.append("   a real click there opened a New Page with Lazy Search (it went through the panel to the row): \(modals?.modal != nil); "
        + "presses the panel handed on: \(forwarded.lines.count); the card not answered by it: \(hints.card != nil)")
      modals?.dismiss()
      await wait(400)
    } else {
      lines.append("2. no panel or no New Page row")
    }
    HintPresenter.extraRoom = 0
    HintPanel.onForward = nil
    if posts, let pointerBefore {
      E2ERealInput.post(CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: pointerBefore, mouseButton: .left))
    }
    try? lines.joined(separator: "\n").write(to: UIScenarios.snapshotDir.appendingPathComponent("hintrealclick.txt"), atomically: true, encoding: .utf8)
  }

  /// The alpha (0…255) an image has at a pixel (from its top left).
  private static func alpha(of image: CGImage, at pixel: CGPoint) -> Int? {
    guard let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    // The context's one pixel over the asked one (bottom-left coordinates).
    context.draw(image, in: CGRect(x: -pixel.x.rounded(.down), y: -(CGFloat(image.height) - 1 - pixel.y.rounded(.down)),
                                   width: CGFloat(image.width), height: CGFloat(image.height)))
    return context.data.map { Int($0.load(fromByteOffset: 3, as: UInt8.self)) }
  }

  // MARK: Clips

  /// A clip of `rect` (a screen rect from the top left) of the main window with the card's panel over it. A window's
  /// own capture leaves its child windows out, so the two are captured side by side and each frame of the window gets
  /// the panel's frame of the same moment drawn over it.
  private static func record(window: NSWindow, panel: NSWindow, rect: CGRect, seconds: Double) async -> [UIClipFrame] {
    async let below = UIClipFrame.record(windowNumber: window.windowNumber, rect: rect, seconds: seconds)
    async let above = UIClipFrame.record(windowNumber: panel.windowNumber, rect: rect, seconds: seconds)
    let (main, card) = await (below, above)
    var frames: [UIClipFrame] = []
    var next = 0
    for frame in main {
      // The panel's latest frame by then (none yet: the window alone).
      while next + 1 < card.count, card[next + 1].ms <= frame.ms + 4 { next += 1 }
      let over = next < card.count && card[next].ms <= frame.ms + 4 ? card[next].image : nil
      let width = frame.image.width, height = frame.image.height
      guard let over, let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        frames.append(frame)
        continue
      }
      let whole = CGRect(x: 0, y: 0, width: width, height: height)
      context.draw(frame.image, in: whole)
      context.draw(over, in: whole)
      frames.append(context.makeImage().map { UIClipFrame(ms: frame.ms, image: $0) } ?? frame)
    }
    return frames
  }

  /// A window frame (bottom-left coordinates) as the screen rect a capture takes (from the top left).
  private static func screenRect(_ frame: NSRect) -> CGRect {
    let height = NSScreen.screens.first?.frame.height ?? frame.maxY
    return CGRect(x: frame.minX, y: height - frame.maxY, width: frame.width, height: frame.height)
  }

  /// Every `every`th frame of a clip into the folder `to` of the snapshots', named by its time.
  private static func writeClip(_ frames: [UIClipFrame], to folder: String, every: Int) {
    let dir = UIScenarios.snapshotDir.appendingPathComponent(folder)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    for (index, frame) in frames.enumerated() where index % every == 0 {
      guard let png = WindowServerCapture.pngData(frame.image) else { continue }
      try? png.write(to: dir.appendingPathComponent(String(format: "f%04d-%05dms.png", index, frame.ms)))
    }
  }

  /// `<name>.png`: the main window with the card's panel drawn over it where it floats. `<name>-card.png`: the card
  /// and what's round it (its control, its line), for a look at 1:1.
  static func writeSnapshot(name: String, window: NSWindow, dir: URL) {
    guard let panel = NSApp.windows.first(where: { $0 is HintPanel && $0.isVisible && $0.parent === window }) else { return }
    window.displayIfNeeded()
    panel.displayIfNeeded()
    if HintLook.live, let screen = onScreenImage(screenRect(window.frame)), window.frame.width > 0 {
      // The shown desktop as the window server has it: the window with the panel over it, the card's glass showing
      // what's really behind it.
      write(screen, to: dir.appendingPathComponent("\(name).png"))
      let scale = CGFloat(screen.width) / window.frame.width
      let around = CGRect(x: (panel.frame.minX - window.frame.minX) * scale, y: (window.frame.maxY - panel.frame.maxY) * scale,
                          width: panel.frame.width * scale, height: panel.frame.height * scale)
        .insetBy(dx: -150 * scale, dy: -150 * scale)
        .intersection(CGRect(x: 0, y: 0, width: screen.width, height: screen.height)).integral
      if let crop = screen.cropping(to: around) { write(crop, to: dir.appendingPathComponent("\(name)-card.png")) }
      return
    }
    guard let main = WindowSnapshot.image(of: window), let card = WindowSnapshot.image(of: panel), window.frame.width > 0 else { return }
    let scale = CGFloat(main.width) / window.frame.width
    guard let context = CGContext(data: nil, width: main.width, height: main.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return }
    context.draw(main, in: CGRect(x: 0, y: 0, width: main.width, height: main.height))
    // Bottom-left coordinates, like the windows' frames.
    let place = CGRect(x: (panel.frame.minX - window.frame.minX) * scale, y: (panel.frame.minY - window.frame.minY) * scale,
                       width: panel.frame.width * scale, height: panel.frame.height * scale)
    context.draw(card, in: place)
    guard let composed = context.makeImage() else { return }
    write(composed, to: dir.appendingPathComponent("\(name).png"))
    // The card with 150 pt round it (from the image's top left).
    let around = CGRect(x: place.minX, y: CGFloat(main.height) - place.maxY, width: place.width, height: place.height)
      .insetBy(dx: -150 * scale, dy: -150 * scale)
      .intersection(CGRect(x: 0, y: 0, width: main.width, height: main.height)).integral
    if let crop = composed.cropping(to: around) { write(crop, to: dir.appendingPathComponent("\(name)-card.png")) }
  }

  /// What's on screen in `rect` (a screen rect from the top left), every window as the window server draws it.
  private static func onScreenImage(_ rect: CGRect) -> CGImage? {
    typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
    // kCGWindowListOptionOnScreenOnly, no one window, kCGWindowImageBestResolution.
    return unsafeBitCast(symbol, to: CreateImage.self)(rect, 1 << 0, 0, 1 << 3)?.takeRetainedValue()
  }

  private static func write(_ image: CGImage, to url: URL) {
    guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
    try? data.write(to: url)
  }
}
