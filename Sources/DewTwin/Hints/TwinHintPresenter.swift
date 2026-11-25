import AppKit
import DewCore

// The glue between Tips' model and its cards (UI/Hints/HintPresenter.swift, in AppKit). `HintSystem` says what to show:
// `card` (a hint) or `tourCard` (the tour), each for one main window. Every main window has a presenter (`HintOverlayView`
// in the twin's root view): it shows its window's card in a `HintPanel` beside the control the card is about, keeps it
// there while the window moves and resizes, has the card's shadow, circle and arrow drawn in the window
// (`HintSpotlightView`), and tells the system what became of the card. Today's logic, line for line; where SwiftUI
// redrew the panel's root and the spotlight layer from the presenter's observed state, the twin's presenter tells its
// card and its spotlight what changed, with whether it moves.

@MainActor
final class HintPresenter {
  /// What a window shows: one teaching surface at a time, the tour before a hint.
  enum Content: Equatable {
    case hint(HintCardModel)
    case tour(TourCardModel)

    /// The same card, whatever changed on it (its keys, `mastered`).
    func isSameCard(as other: Content) -> Bool {
      switch (self, other) {
      case (.hint(let a), .hint(let b)): a.token == b.token
      case (.tour(let a), .tour(let b)): a.step == b.step
      default: false
      }
    }

    var anchor: HintAnchorID? {
      switch self {
      case .hint(let model): model.anchor
      case .tour(let model): model.anchor
      }
    }

    var isTour: Bool { if case .tour = self { true } else { false } }
    /// The walkthrough's last card, "You're all set!".
    var isFinale: Bool { if case .tour(let model) = self { model.step == .finale } else { false } }

    /// The ring's and the line's colour: the accent, or the tour step's.
    @MainActor
    func colour(_ palette: Palette) -> NSColor {
      if case .tour(let model) = self { model.step.colour(palette) } else { palette.accent }
    }

    /// The same drawing: what the card shows, but whether it's mastered (the ✓ plays on the card that's up).
    func drawsSame(as other: Content) -> Bool {
      switch (self, other) {
      case (.hint(var a), .hint(var b)):
        a.mastered = false
        b.mastered = false
        return a == b
      default: return self == other
      }
    }

    /// What VoiceOver is told when the card appears: its title and its words, key caps spelled out.
    var announcement: String {
      let (title, parts): (String, [HintTextPart]) = switch self {
      case .hint(let model): (model.title, model.bodyParts)
      case .tour(let model): (model.title, model.bodyParts)
      }
      let words = parts.map { part in
        switch part {
        case .text(let text): text
        case .keys(let keys): keys.joined(separator: " ")
        case .icon(let name): name == "done" ? "check mark" : "More"
        }
      }.joined()
      return "\(title). \(words)"
    }
  }

  /// The card on screen (its panel is up), where it is, and where its entrance or exit has got to.
  private(set) var content: Content?
  private(set) var placement: HintPlacement?
  private(set) var stage: HintStage = .hidden
  /// Goes up with every new card: its line and ring draw in afresh.
  private(set) var connectorSerial = 0

  /// Checks only (`HintChecks.enabled`): more clear room round the card; the room the shown card's panel has; the
  /// presenter that last put a card up; and what VoiceOver was told, in order.
  static var extraRoom: CGFloat = 0
  private(set) static var shownRoom = HintRoom()
  private(set) static weak var lastShown: HintPresenter?
  static var announced: [String] = []
  /// Checks: the tour card's hold and glide (main 709b72a65), which the twin's card doesn't do yet (3cf840f89 ports
  /// them): never held, never gliding.
  private(set) var holding = false
  private(set) var gliding = false
  /// Checks: the page's frame in the window (from its top left), as the cards are placed over it.
  var pageArea: CGRect { page }
  /// Checks: how often this presenter looks at its card's control now (nil: not at all).
  var tickInterval: TimeInterval? { ticker?.timeInterval }

  /// The window's drawing: told each change (`HintSpotlightView`).
  weak var spotlight: HintSpotlightView?
  private weak var app: AppState?
  private var page: CGRect = .zero
  private var panel: HintPanel?
  private var hosting: HintHostingView?
  private var measured: (content: Content, size: CGSize)?
  private var ticker: Timer?
  /// When the card's place last changed (uptime): a while after, the ticker slows down.
  private var lastMoved: TimeInterval = 0
  /// What VoiceOver was last told of: each hint and each tour step is said once.
  private enum Said: Equatable {
    case hint(epoch: Int, token: Int)
    case tour(TourStep)
  }
  private var said: Said?
  private var exit: Task<Void, Never>?
  /// The pointer is on the card. The card owns it then (main 2d4fb8d1a): the page under the card gets no moves, so no
  /// hover and no pointer of its own through the glass (the window's mouse shield, `AppState.updateMouseShield`).
  private var hovering = false {
    didSet {
      guard hovering != oldValue, let app else { return }
      app.pointerOnHintCard = hovering
      app.updateMouseShield()
    }
  }
  private var shownAt: Date?
  /// Hints that ended here (answered, mastered, their control gone): never shown again, by token, for the engine those
  /// tokens are of (`HintSystem.tokenEpoch`).
  private var ended: Set<Int> = []
  private var endedEpoch = 0
  private var observers: [NSObjectProtocol] = []
  private var inFullScreenTransition = false
  /// When the last tour card went (uptime), and the wait before the next comes in (`tourRest`).
  private var tourGoneAt: TimeInterval?
  private var restWait: Task<Void, Never>?
  /// The rest between two tour cards (s): long enough to see one go before the next comes.
  static let tourRest: TimeInterval = 0.35
  /// The walkthrough's end: one band of light across the window per `finaleSweep` (`TourFinaleSweep`).
  private(set) var finaleSweep = 0

  private var isLeaving: Bool { stage == .leaving || stage == .mastered || stage == .home }

  // MARK: What to show

  /// The system's cards or the page's frame changed: show, change or take down this window's card.
  func update(app: AppState, page: CGRect) {
    self.app = app
    self.page = page
    refreshChrome()
    // The page's frame moves with the sidebar and the window: the card's control is on the move.
    if content != nil {
      lastMoved = ProcessInfo.processInfo.systemUptime
      startTicker(.fast)
    }
    reconcile()
  }

  /// The window's content went away (signed out, the window closed): the card goes with it, at once, and so do its
  /// panel and the panel's view.
  func close() {
    exit?.cancel()
    restWait?.cancel()
    restWait = nil
    if case .hint(let model) = content, !ended.contains(model.token) {
      ended.insert(model.token)
      app?.hints?.cardEnded(token: model.token, .withdrawn, visibleFor: shownAt.map { Date().timeIntervalSince($0) } ?? 0)
    }
    takeDown(looksAgain: false)
    panel?.contentView = nil
    hosting = nil
    panel = nil
  }

  /// What this window should show now: the tour's card when it's this window's and not hidden, else a hint's.
  private var wanted: Content? {
    guard let app, let hints = app.hints, let number = app.window?.windowNumber else { return nil }
    if let tour = hints.tourCard, tour.windowNumber == number, !tour.hidden { return .tour(tour) }
    if let card = hints.card, card.windowNumber == number, !ended.contains(card.token) { return .hint(card) }
    return nil
  }

  private func reconcile() {
    guard !isLeaving else {
      if stage == .mastered || stage == .home, case .hint(let model) = content, app?.hints?.card?.token != model.token {
        exit?.cancel()
        takeDown()
      }
      return
    }
    if let epoch = app?.hints?.tokenEpoch, epoch != endedEpoch {
      endedEpoch = epoch
      ended = []
    }
    if case .tour = said, app?.hints?.tourCard == nil { said = nil }
    switch (content, wanted) {
    case (nil, nil):
      return
    case (nil, let next?):
      // A tour card right after another: a short rest with no card between them.
      if next.isTour, let gone = tourGoneAt {
        let wait = Self.tourRest - (ProcessInfo.processInfo.systemUptime - gone)
        if wait > 0 {
          guard restWait == nil else { return }
          restWait = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, !Task.isCancelled else { return }
            self.restWait = nil
            self.reconcile()
          }
          return
        }
      }
      present(next)
    case (_?, nil):
      leave()
    case (let current?, let next?):
      guard current.isSameCard(as: next) else { return leave() }
      guard current != next else { return replace() }
      // The same card pointing at another control (the sidebar step's next part): its circle and arrow draw again there.
      if current.anchor != next.anchor { connectorSerial += 1 }
      content = next
      if case .hint(let model) = next, model.mastered {
        goHome(model)
      } else {
        replace(redraw: true)
      }
    }
  }

  // MARK: Showing

  private func present(_ next: Content) {
    guard let app, let window = app.window else { return }
    guard let placement = place(next, in: window) else {
      if case .hint(let model) = next {
        ended.insert(model.token)
        app.hints?.cardNotPresented(token: model.token)
      }
      return
    }
    exit?.cancel()
    self.placement = placement
    content = next
    stage = .hidden
    connectorSerial += 1
    hovering = false
    showPanel(on: window, app: app)
    lastMoved = ProcessInfo.processInfo.systemUptime
    startTicker(.fast)
    shownAt = Date()
    if HintChecks.enabled { Self.lastShown = self }
    if case .hint(let model) = next { app.hints?.cardPresented(token: model.token) }
    let saying: Said = switch next {
    case .hint(let model): .hint(epoch: endedEpoch, token: model.token)
    case .tour(let model): .tour(model.step)
    }
    if saying != said {
      said = saying
      if HintChecks.enabled { Self.announced.append(next.announcement) }
      NSAccessibility.post(element: window, notification: .announcementRequested,
                           userInfo: [.announcement: next.announcement, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
    guard app.preferences.enableAnimations else {
      setStage(.shown, animated: false)
      return
    }
    // The card is drawn once as it starts (larger, clear), then comes in.
    Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(30))
      guard let self, self.stage == .hidden else { return }
      self.setStage(.shown, animated: true)
    }
  }

  /// The stage changed: the card and its shadow move to it together.
  private func setStage(_ next: HintStage, animated: Bool) {
    stage = next
    hosting?.card?.setStage(next, animated: animated)
    spotlight?.sync(animated: animated)
  }

  /// Where `content` goes in `window`, or nil when a hint's control isn't in sight (today's `place`).
  private func place(_ content: Content, in window: NSWindow) -> HintPlacement? {
    guard let view = window.contentView else { return nil }
    let size = view.bounds.size
    let m = HintCardMetrics.self
    var bounds = CGRect(origin: .zero, size: size).insetBy(dx: m.margin, dy: m.margin)
    if let screen = window.screen {
      let visible = window.convertFromScreen(screen.visibleFrame)
      let onScreen = CGRect(x: visible.minX, y: size.height - visible.maxY, width: visible.width, height: visible.height)
        .insetBy(dx: m.margin, dy: m.margin)
      if bounds.intersects(onScreen) { bounds = bounds.intersection(onScreen) }
    }
    let body = bodySize(content)
    let anchor = content.anchor.flatMap { id in Self.anchorFrame(id, in: window).map { (id, $0) } }
    guard let (id, frame) = anchor else {
      if content.isFinale {
        var area = page
        if let side = HintAnchors.visibleFrame(.sidebarParts, in: window), side.maxX > area.minX, side.maxX + 8 + body.width <= area.maxX {
          area = CGRect(x: side.maxX + 8, y: area.minY, width: area.maxX - side.maxX - 8, height: area.height)
        }
        return HintCardLayout.centred(body: body, bounds: bounds, page: area).rounded()
      }
      if case .tour(let model) = content, model.step == .askDew, model.needsAI {
        return HintCardLayout.underTopBarEnd(body: body, bounds: bounds, page: page).rounded()
      }
      return content.isTour ? HintCardLayout.centredLow(body: body, bounds: bounds, page: page).rounded() : nil
    }
    let inSidebar = frame.maxX <= page.minX + 4
    // Top-bar and bottom-bar buttons take a card under (or over) them, its tip dead on the button; sidebar rows and
    // actions (Tidy and Clear too) a card to their right, past the sidebar's edge, so it never covers the sidebar's rows.
    let verticalAnchor = id == .dewAgentButton || id == .lazySearchButton || id == .allWorkspacesButton || id == .quickButton
      || id == .focusModeButton || id == .sidebarCreateButton || id == .agentsHubButton
    let preferredSide: HintCardLayout.Preference = verticalAnchor ? .vertical : .trailing
    // Every card beside the sidebar stands the same clean gap past its edge.
    let minTrailingX: CGFloat? = inSidebar && !verticalAnchor ? page.minX + m.rowTipGap : nil
    // Lazy Search's in the sidebar: a tight left inset keeps the card over the page, clear of the sidebar's labels and Clear.
    let verticalTipInset: CGFloat = id == .lazySearchButton && inSidebar ? m.cornerFlat + m.tipHalfWidth : m.tipInset
    switch HintLook.connector(tour: content.isTour) {
    case .pointer:
      // Lazy Search in the sidebar sits at its top-right corner, between "Add applets +" under it and the page's reader
      // button to its right: the card sits over the open page, clear of every sidebar control and the top bar, on Dew's
      // thin connector (`apart` with a line) threading to the button.
      if id == .lazySearchButton && inSidebar {
        return HintCardLayout.apart(body: body, anchor: frame, radius: Self.cornerRadius(of: id), bounds: bounds, page: page,
                                    prefers: .trailing, line: true, enter: m.titleLine, gap: 44, drop: 32).rounded()
      }
      var placement = HintCardLayout.beside(body: body, anchor: frame, bounds: bounds, prefers: preferredSide, tip: true,
                                            minTrailingX: minTrailingX, verticalTipInset: verticalTipInset)
      if HintLook.targetCue == .tint, !content.isTour {
        placement.target = frame
        placement.targetRadius = Self.cornerRadius(of: id)
        // As much as a selected row has; a page row already carries its selection's tint: a light extra touch, never a
        // double slab.
        placement.plate = id == .activePageRow || id == .folderTarget ? 0.08 : 0.25
      }
      return placement.rounded()
    case .ring:
      guard content.isTour else {
        var placement = HintCardLayout.beside(body: body, anchor: frame.insetBy(dx: -m.ringOutset, dy: -m.ringOutset), bounds: bounds,
                                              prefers: preferredSide, tip: false, minTrailingX: minTrailingX,
                                              verticalTipInset: verticalTipInset)
        placement.target = frame.insetBy(dx: -m.ringOutset, dy: -m.ringOutset)
        placement.targetRadius = Self.cornerRadius(of: id) + m.ringOutset
        return placement.rounded()
      }
      fallthrough
    case .line:
      return HintCardLayout.apart(body: body, anchor: frame, radius: Self.cornerRadius(of: id), bounds: bounds, page: page,
                                  prefers: id == .dewAgentButton || (id == .homeWorkspaceTile && Self.rowIsOn(in: window)) ? .vertical : .trailing,
                                  line: HintLook.connector(tour: content.isTour) == .line,
                                  enter: content.isTour ? m.tourTitleLine : m.titleLine,
                                  meet: id == .workspaceRow ? Self.clearHeight(beside: frame, in: window)
                                    : id == .homeWorkspaceTile ? Self.clearHeight(beside: frame, in: window, nearest: true)
                                    : id == .sidebarParts ? frame.minY + min(frame.height / 2, 170) : nil,
                                  gap: id == .workspaceRow || id == .homeWorkspaceTile ? 24 : m.apart,
                                  bendOut: id == .homeWorkspaceTile ? 5 : m.lineBend,
                                  extra: content.isTour && HintLook.line == .marker ? HintMarker.room : 0,
                                  drop: content.isTour && HintLook.line == .marker ? HintMarker.drop : 0,
                                  keepsToPage: !(id == .homeWorkspaceTile && Self.rowIsOn(in: window))).rounded()
    }
  }

  /// A height at which a line from the workspaces to the page crosses nothing in the sidebar between them (today's
  /// `clearHeight`): the clear bands are known from the broom's place, with the sidebar's own gaps (`TwinSidebar`'s,
  /// SidebarView's `TabColumnView` numbers).
  private static func clearHeight(beside rail: CGRect, in window: NSWindow, nearest: Bool = false) -> CGFloat? {
    guard let broom = HintAnchors.visibleFrame(.tidyBroom, in: window), let height = window.contentView?.bounds.height else { return nil }
    let actions = CGRect(x: broom.minX, y: height - broom.maxY, width: broom.width, height: broom.height)
    let titleTop = actions.minY - TwinSidebar.titleToActions - Metrics.tabPillHeight
    let bands = [titleTop - TwinSidebar.appletsToTitle / 2 + 5.5, actions.maxY + TwinSidebar.actionsToFirstPage / 2]
    if nearest { return bands.min { abs($0 - rail.midY) < abs($1 - rail.midY) } }
    return bands.first { $0 >= rail.minY + 16 && $0 <= rail.maxY - 16 }
  }

  /// The workspaces are a row that opens from the workspace's name in this window.
  private static func rowIsOn(in window: NSWindow) -> Bool {
    (NSApp.delegate as? AppDelegate)?.services?.windows.open.first { $0.window === window }?.workspaceRow.isOn == true
  }

  /// The control's frame from the window's top left, when enough of it is in sight to point at.
  private static func anchorFrame(_ id: HintAnchorID, in window: NSWindow) -> CGRect? {
    guard let visible = HintAnchors.visibleFrame(id, in: window), let height = window.contentView?.bounds.height else { return nil }
    let workspaceRow = rowIsOn(in: window)
    let usual: CGFloat = switch id {
    case .activePageRow, .playgroundPageRow, .folderTarget, .agentsNewChatButton: Metrics.tabPillHeight
    case .workspaceRow: workspaceRow ? WorkspaceGridPlan.slotHeight : Metrics.workspaceTilePitch
    case .homeWorkspaceTile: workspaceRow ? WorkspaceRowSlots.cell : Metrics.workspaceTileSize
    case .practiceDoneButton: Metrics.leftIconWidth
    case .lazySearchButton, .dewAgentButton, .focusModeButton: Metrics.topBarButtonHeight
    case .dewAgentSetupPrompt: 27
    // (`WorkspaceActionsRow.height`.)
    case .tidyBroom, .clearButton: TabListRowMetrics.actionsHeight
    // (In the sidebar's bottom bar a corner button; in the workspace column, a tile.)
    case .allWorkspacesButton, .quickButton, .sidebarCreateButton, .agentsHubButton: 24
    case .nowPlayingCard: 34
    case .sidebarParts: 120
    case .sidebarLocked: 30
    case .sidebarPages, .sidebarSide: 40
    }
    guard visible.height >= usual * 0.6, visible.width >= 16 else { return nil }
    var frame = CGRect(x: visible.minX, y: height - visible.maxY, width: visible.width, height: visible.height)
    if id == .practiceDoneButton {
      let side = min(frame.width, frame.height)
      frame = CGRect(x: frame.midX - side / 2, y: frame.midY - side / 2, width: side, height: side)
    }
    return frame
  }

  /// The control's own corner radius: its ring is concentric with it.
  private static func cornerRadius(of id: HintAnchorID) -> CGFloat {
    switch id {
    case .lazySearchButton, .dewAgentButton, .focusModeButton: Metrics.topBarButtonCornerRadius
    case .tidyBroom, .clearButton: 7
    case .activePageRow, .playgroundPageRow, .folderTarget, .agentsNewChatButton, .workspaceRow, .homeWorkspaceTile:
      Metrics.tabRowCornerRadius
    case .sidebarParts, .nowPlayingCard: 12
    case .sidebarLocked, .sidebarPages, .sidebarSide: 10
    case .practiceDoneButton: Metrics.tabActionCornerRadius
    case .allWorkspacesButton, .quickButton, .sidebarCreateButton, .agentsHubButton: 10
    case .dewAgentSetupPrompt: 13.5
    }
  }

  /// The card's size without a tip. Kept for the card it was measured for: the ticker asks 30 times a second.
  private func bodySize(_ content: Content) -> CGSize {
    if let measured, measured.content == content { return measured.size }
    guard let app else { return .zero }
    let size = HintCardView.measure(content, palette: app.palette)
    measured = (content, size)
    return size
  }

  /// The card as it shows now, made again when what it draws or where its tip is changed.
  private func card(for content: Content, placement: HintPlacement) -> HintCardView? {
    guard let app else { return nil }
    if let shown = hosting?.card, shown.content.drawsSame(as: content), shown.side == placement.side, shown.tip == placement.tip {
      return shown
    }
    let actions = HintCardActions(
      gotIt: { [weak self] in self?.end(.gotIt) }, later: { [weak self] in self?.end(.later) },
      skip: { [weak self] in self?.app?.hints?.tourSkip() }, showMe: { [weak self] in self?.app?.hints?.tourShowMe() },
      finish: { [weak self] in self?.app?.hints?.tourFinish() },
      goAhead: { [weak self] in self?.app?.hints?.tourDewAgentSetupGoAhead() },
      notNow: { [weak self] in self?.app?.hints?.tourDewAgentSetupNotNow() })
    let card = HintCardView(content: content, side: placement.side, tip: placement.tip, palette: app.palette, actions: actions)
    card.setStage(stage, animated: false)
    return card
  }

  /// The clear room the placed card's panel has round it.
  private var room: HintRoom {
    guard let placement else { return HintRoom() }
    return .around(placement.card.size, home: placement.home, rises: HintLook.entrance == .rise,
                   extra: HintChecks.enabled ? Self.extraRoom : 0)
  }

  private func showPanel(on window: NSWindow, app: AppState) {
    let panel = self.panel ?? HintPanel()
    if hosting == nil {
      let hosting = HintHostingView(frame: .zero)
      hosting.onHover = { [weak self] inside in self?.hoverChanged(inside) }
      panel.contentView = hosting
      self.hosting = hosting
    }
    self.panel = panel
    panel.appearance = NSAppearance(named: app.palette.resolvedColorScheme == .dark ? .darkAqua : .aqua)
    applyFrame(in: window)
    panel.level = window.level
    panel.alphaValue = 1
    panel.takesPointer()
    if panel.parent !== window {
      panel.parent?.removeChildWindow(panel)
      window.addChildWindow(panel, ordered: .above)
    }
    panel.displayIfNeeded()
    observe(window)
    spotlight?.sync(animated: false)
  }

  /// The panel over the card's place: the card and its clear room, in screen coordinates; clicks and hover count inside
  /// the card's outline only.
  private func applyFrame(in window: NSWindow) {
    guard let panel, let placement, let content, let height = window.contentView?.bounds.height else { return }
    let room = self.room
    let card = placement.card
    let inWindow = NSRect(x: card.minX - room.left, y: height - card.maxY - room.bottom, width: card.width + room.left + room.right,
                          height: card.height + room.top + room.bottom)
    let frame = window.convertToScreen(inWindow)
    if panel.frame != frame { panel.setFrame(frame, display: true) }
    if let view = self.card(for: content, placement: placement) {
      hosting?.show(view)
      let place = CGRect(x: room.left, y: room.top, width: card.width, height: card.height)
      if view.frame != place {
        view.frame = place
        // (Its scale about its tip's point follows its frame.)
        view.home = placement.home
        view.setStage(stage, animated: false)
      }
      view.home = placement.home
    }
    if !isLeaving {
      hosting?.hitPath = HintCardShape(side: placement.side, tip: placement.tip)
        .path(in: CGRect(x: room.left, y: room.top, width: card.width, height: card.height))
    }
    if HintChecks.enabled { Self.shownRoom = room }
  }

  /// The card's text or its control's place changed: it's measured and placed again (`redraw`: what it shows changed).
  private func replace(redraw: Bool = false) {
    guard let app, let window = app.window, let content, !isLeaving else { return }
    // A tour card's control gone for a moment: the card stays where it is. The tour hides it if the control stays away.
    if content.isTour, let anchor = content.anchor, placement?.target != nil, Self.anchorFrame(anchor, in: window) == nil {
      if redraw { applyFrame(in: window); spotlight?.sync(animated: true) }
      return
    }
    guard let next = place(content, in: window) else {
      if case .hint(let model) = content { end(.withdrawn, model) }
      return
    }
    guard next != placement || redraw else { return }
    placement = next
    applyFrame(in: window)
    spotlight?.sync(animated: true)
  }

  // MARK: While it's up

  /// How often the card's control is looked at.
  private enum TickRate {
    case fast
    case slow

    var interval: TimeInterval { self == .fast ? 1.0 / 30 : 1.0 / 3 }
  }

  /// Looks at the control's place while a card is up: 30 times a second while the place changes, three times a second
  /// once it has been still for a second; not at all for a card with no control, nor while Dew isn't in front.
  private func startTicker(_ rate: TickRate) {
    guard content?.anchor != nil, looksNow else { return stopTicker() }
    if let ticker, ticker.timeInterval == rate.interval { return }
    ticker?.invalidate()
    let timer = Timer(timeInterval: rate.interval, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.tick() }
    }
    if rate == .slow { timer.tolerance = 0.1 }
    RunLoop.main.add(timer, forMode: .common)
    ticker = timer
  }

  private func stopTicker() {
    ticker?.invalidate()
    ticker = nil
  }

  /// Dew is the app in front (a test run is never in front: there the cards show all the same, `ignoresInactive`).
  private var looksNow: Bool { NSApp.isActive || app?.hints?.ignoresInactive == true }

  private func tick() {
    guard let app, let window = app.window, panel != nil, content != nil else { return }
    guard looksNow else { return stopTicker() }
    guard window.isVisible, !window.isMiniaturized else { return startTicker(.slow) }
    guard !inFullScreenTransition else { return }
    refreshChrome()
    let before = placement
    replace()
    let now = ProcessInfo.processInfo.systemUptime
    if placement != before || window.inLiveResize {
      lastMoved = now
      startTicker(.fast)
    } else if now - lastMoved > 1 {
      startTicker(.slow)
    }
  }

  /// The panel follows its window's light or dark, and its level (full screen changes it).
  private func refreshChrome() {
    guard let app, let window = app.window, let panel, content != nil else { return }
    let scheme = app.palette.resolvedColorScheme == .dark ? NSAppearance.Name.darkAqua : .aqua
    if panel.appearance?.name != scheme { panel.appearance = NSAppearance(named: scheme) }
    if panel.level != window.level { panel.level = window.level }
  }

  /// The palette changed (the theme, the accent): the card and its drawing in the window follow it, as today's panel
  /// root and spotlight read the palette from their environment.
  func restyle() {
    hosting?.card?.restyle()
    spotlight?.sync(animated: false)
  }

  private func observe(_ window: NSWindow) {
    guard observers.isEmpty else { return }
    let center = NotificationCenter.default
    func on(_ name: Notification.Name, _ body: @escaping @MainActor (HintPresenter) -> Void) {
      observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { if let self { body(self) } }
      })
    }
    on(NSWindow.willEnterFullScreenNotification) { $0.fullScreenTransition(true) }
    on(NSWindow.willExitFullScreenNotification) { $0.fullScreenTransition(true) }
    on(NSWindow.didEnterFullScreenNotification) { $0.fullScreenTransition(false) }
    on(NSWindow.didExitFullScreenNotification) { $0.fullScreenTransition(false) }
    on(NSWindow.willCloseNotification) { $0.close() }
    on(NSWindow.willStartLiveResizeNotification) { $0.startTicker(.fast) }
    observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, self.content != nil else { return }
        self.lastMoved = ProcessInfo.processInfo.systemUptime
        self.startTicker(.fast)
      }
    })
  }

  private func fullScreenTransition(_ running: Bool) {
    inFullScreenTransition = running
    panel?.alphaValue = running ? 0 : 1
    if !running { replace() }
  }

  /// The pointer came onto the card or left it: a hint being read doesn't fade.
  private func hoverChanged(_ inside: Bool) {
    guard hovering != inside else { return }
    hovering = inside
    if case .hint(let model) = content, !isLeaving { app?.hints?.cardHover(token: model.token, inside: inside) }
  }

  // MARK: Leaving

  /// "Got it!" or "Later" on the shown hint.
  private func end(_ ending: HintEnding) {
    guard case .hint(let model) = content, stage == .shown else { return }
    end(ending, model)
  }

  /// The hint ended here: the system hears how, and how long the card was up.
  private func end(_ ending: HintEnding, _ model: HintCardModel) {
    guard !ended.contains(model.token) else { return }
    ended.insert(model.token)
    let visibleFor = shownAt.map { Date().timeIntervalSince($0) } ?? 0
    app?.hints?.cardEnded(token: model.token, ending, visibleFor: visibleFor)
    leave()
  }

  /// Fades the card out, then takes it down.
  private func leave() {
    guard content != nil, !isLeaving else { return }
    let animates = app?.preferences.enableAnimations ?? true
    // The tour finished with its last card: the light crosses the window as the card goes.
    if content?.isFinale == true, app?.hints?.isTourRunning == false, animates, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      finaleSweep += 1
      spotlight?.sweep()
    }
    guard animates, stage == .shown else { return takeDown() }
    // A card on its way out answers nothing: every press on it is handed on to the window.
    hosting?.hitPath = nil
    setStage(.leaving, animated: true)
    exit = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(190))
      guard !Task.isCancelled else { return }
      self?.takeDown()
    }
  }

  /// The person just did what the hint teaches: a ✓ for a moment, then the card shrinks toward its control.
  private func goHome(_ model: HintCardModel) {
    guard !isLeaving else { return }
    ended.insert(model.token)
    let animates = app?.preferences.enableAnimations ?? true
    guard animates, stage == .shown else { return takeDown() }
    hosting?.hitPath = nil
    setStage(.mastered, animated: true)
    exit = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(700))
      guard !Task.isCancelled, let self else { return }
      self.setStage(.home, animated: true)
      try? await Task.sleep(for: .milliseconds(330))
      guard !Task.isCancelled else { return }
      self.takeDown()
    }
  }

  /// The card is gone: its panel leaves the window, and whatever the system wants next shows.
  private func takeDown(looksAgain: Bool = true) {
    exit = nil
    if content?.isTour == true { tourGoneAt = ProcessInfo.processInfo.systemUptime }
    stopTicker()
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
    observers = []
    inFullScreenTransition = false
    hosting?.endHover()
    hovering = false
    content = nil
    placement = nil
    stage = .hidden
    shownAt = nil
    hosting?.show(nil)
    if let panel {
      panel.parent?.removeChildWindow(panel)
      panel.orderOut(nil)
    }
    spotlight?.sync(animated: false)
    if looksAgain { reconcile() }
  }
}

/// A main window's Tips layer (`HintOverlay`): the owner of the window's presenter, told when the system's cards, the
/// page's frame or the window's light or dark change; and the in-window drawing (`HintSpotlightView`).
@MainActor
final class HintOverlayView: NSView {
  private let app: AppState
  let presenter = HintPresenter()
  private let spotlight = HintSpotlightView()
  private var page: CGRect = .zero
  private var observation: TwinObservation?
  private var on = false
  /// The palette's colours the card was last drawn in.
  private var colours: (NSColor, NSColor)?
  /// Its window closed: the layer is gone with it, as today's overlay disappears with its root (`onDisappear`).
  private var windowClosed = false
  private var closeWatch: NSObjectProtocol?

  private struct Inputs: Equatable {
    var card: HintCardModel?
    var tour: TourCardModel?
    var dark: Bool
    /// The colours a card is drawn in (today's panel root reads the palette from its environment).
    var background: NSColor?
    var accent: NSColor?
  }

  override var isFlipped: Bool { true }

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(spotlight)
    spotlight.presenter = presenter
    presenter.spotlight = spotlight
    spotlight.app = app
    setAccessibilityElement(false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  /// The window closing takes the layer with it (today's `HintOverlay.onDisappear { presenter.close() }`): its presenter
  /// closes (a card up there is withdrawn) and stops following the system, so a closed window held on to never shows a
  /// card the system meant for another one.
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if let closeWatch { NotificationCenter.default.removeObserver(closeWatch) }
    closeWatch = nil
    guard let window else { return }
    closeWatch = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.windowClosed = true
        self.on = false
        self.observation = nil
        self.presenter.close()
      }
    }
  }

  /// Laid over the window (`bounds`), the main page's card being `page`. `shown` false (the sign-in or setup card is
  /// up): the presenter closes, as today's overlay leaves the root.
  func place(frame: CGRect, page: CGRect, shown: Bool) {
    if self.frame != frame { self.frame = frame }
    spotlight.frame = bounds
    isHidden = !shown
    guard shown, !windowClosed else {
      if on {
        on = false
        observation = nil
        presenter.close()
      }
      return
    }
    let moved = page != self.page
    self.page = page
    if !on {
      on = true
      observation = TwinObservation(value: { [weak self] () -> Inputs in
        guard let self else { return Inputs(dark: false) }
        let palette = self.app.palette
        return Inputs(card: self.app.hints?.card, tour: self.app.hints?.tourCard, dark: palette.resolvedColorScheme == .dark,
                      background: palette.background, accent: palette.accent)
      }, changed: { [weak self] _ in
        guard let self else { return }
        let colours = (self.app.palette.background, self.app.palette.accent)
        if colours.0 != self.colours?.0 || colours.1 != self.colours?.1 {
          self.colours = colours
          self.presenter.restyle()
        }
        self.presenter.update(app: self.app, page: self.page)
        self.spotlight.sync(animated: true)
      })
      colours = (app.palette.background, app.palette.accent)
      presenter.update(app: app, page: page)
    } else if moved {
      presenter.update(app: app, page: page)
    }
  }
}
