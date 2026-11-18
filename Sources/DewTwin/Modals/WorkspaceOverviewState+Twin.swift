import AppKit
import DewCore
import Observation
import QuartzCore

// The AppKit twin's copy of WorkspaceOverviewState.swift as it was before main's 055a7a78b (the Workspaces sheet's cards sliding out from under
// this workspace's card, the pages' glide; 2026-11-17/18). Main's file now does that with SwiftUI animations and
// imports SwiftUI, so the twin leaves it out and builds this copy, which keeps
// the twin's own fan (TwinWorkspaceOverview's flat shapes on Core Animation) working as it did. The port of 055a7a78b to
// TwinWorkspaceOverview is pending (ledger: `055a7a78b pending`): it replaces this copy with main's state, made
// SwiftUI-free again, and deletes this file.

/// The Workspaces sheet's own state (`WorkspaceOverviewModalView`): its search, the card the keys are on, and the page
/// being dragged. None of it is the sidebar's, and nothing in the model changes
/// before a page is dropped.
@MainActor
@Observable
final class WorkspaceOverviewState {
  let app: AppState
  let modals: ModalCenter

  var query = ""
  /// The card the keys are on (↩ goes to its workspace): its workspace's id.
  private(set) var highlight: UUID? { didSet { if highlight != oldValue { syncRaised() } } }
  /// The card under the pointer, until a key moves the highlight (the pointer may stay on it).
  private var hoveredCard: UUID? { didSet { if hoveredCard != oldValue { syncRaised() } } }
  /// The card pointed at, while no page is dragged. It, else the keys' card, else this window's own is the one raised:
  /// the last one pointed at or keyed to, where a click or ↩ goes and the keys go on from.
  var pointedCard: UUID? { dragging == nil ? hoveredCard : nil }
  /// Where the pointer was when the cards last changed under it (the sheet opening, a key, typing): a hover only counts
  /// once it has moved from there, so cards sliding under a resting pointer don't take ↩ from the keys or the search
  /// (as `AppletPickerModalView` does).
  @ObservationIgnored private var restingPointer: CGPoint?

  struct Dragging: Equatable {
    let tabID: UUID
    let sourceID: UUID?
    let title: String
    /// Subpages going with it.
    let subpages: Int
  }

  /// The page being dragged (from its first move to its release).
  private(set) var dragging: Dragging? { didSet { if (dragging == nil) != (oldValue == nil) { syncRaised() } } }
  /// The card it would land on, when it may.
  private(set) var dropTarget: UUID?
  /// Where it is (the floating page follows it; only that reads it).
  private(set) var dragLocation: CGPoint = .zero
  /// The strip's next card to bring in under a page held on its edge (`token` makes each step a new value).
  struct ScrollStep: Equatable {
    let card: UUID
    let towardEnd: Bool
    let token: Int
  }
  private(set) var scrollStep: ScrollStep?

  /// The strip's frame and the sheet's, in the modal layer's hosting view (SwiftUI's `.global` there), where the drag's
  /// pointer is read too.
  @ObservationIgnored var stripFrame: CGRect = .zero
  @ObservationIgnored var sheetFrame: CGRect = .zero
  /// A card's two flags, one object a card, so a card changing re-evaluates that card alone (a set read by every card
  /// would re-evaluate them all): `near`, it is wanted (in view, or one card behind or two ahead): it shows its name
  /// and page count; `on`, it draws its pages (kept until the sheet closes).
  @Observable final class DrawFlag {
    var near = false
    var on = false
    /// The raised card (`raisedCard`), and the one under the pointer: set on the cards whose look changes only, so the
    /// pointer crossing the strip re-evaluates two cards, not every card (each read the pointer's card before).
    var raised = false
    var pointed = false
    /// Hidden while the opening's fan slides its shape to the card's place (`WorkspaceOverviewFan`).
    var fanned = false
  }
  @ObservationIgnored private var drawFlags: [UUID: DrawFlag] = [:]
  /// This window's workspace as the sheet opened.
  @ObservationIgnored private var openedOn: UUID?

  /// `id`'s card's flags (made on first ask). Their first values are read without observing (the macro's storage, the
  /// window's card as the sheet opened): the first ask is in a card's body, or the sheet's as it makes this state, and
  /// reading `fanning` or the pointer's card there had every card made again when the fan ended or the pointer first
  /// moved.
  func drawFlag(_ id: UUID) -> DrawFlag {
    if let flag = drawFlags[id] { return flag }
    let flag = DrawFlag()
    let pointed = _dragging == nil ? _hoveredCard : nil
    flag.raised = id == ((pointed ?? _highlight) ?? openedOn)
    flag.pointed = id == pointed
    flag.fanned = _fanning && fanCards.contains(id)
    drawFlags[id] = flag
    return flag
  }

  /// The one card raised: the one under the pointer, else the keys' card, else this window's own.
  var raisedCard: UUID? { (pointedCard ?? highlight) ?? current?.id }

  private func syncRaised() {
    let raised = raisedCard, pointed = pointedCard
    for (id, flag) in drawFlags {
      if flag.raised != (id == raised) { flag.raised = id == raised }
      if flag.pointed != (id == pointed) { flag.pointed = id == pointed }
    }
  }

  /// The opening's fan runs (`WorkspaceOverviewFan`): the cards in `fanCards` stay hidden under their shapes until it
  /// ends.
  private(set) var fanning = false
  @ObservationIgnored private var fanCards: Set<UUID> = []
  @ObservationIgnored private var fanMonitor: Any?
  /// When the slide started and when the fan ended, for the speed test (main's names; the twin's slide starts as the
  /// sheet's first frame is laid out, `armFan`).
  @ObservationIgnored private(set) var fanStartedAt: TimeInterval?
  @ObservationIgnored private(set) var fanEnded: TimeInterval?
  /// How many cards' pages glided in this showing (main's speed test reads it): always 0 here, as the twin's cards
  /// don't glide their pages in yet (055a7a78b, pending).
  @ObservationIgnored var rowGlides = 0

  /// The sheet opens with the fan for `cards`: its first frame hides them under their shapes. Only this state's own
  /// fields: SwiftUI makes a state each time the sheet's view is made again (any change its parent reads, a scroll
  /// included) and keeps the first, so what runs or listens starts with the sheet's first frame (`armFan`). Started here,
  /// each one made and dropped mid-scroll listened for 350 ms and laid the sheet out again for every scroll event: two
  /// thirds of the main thread while the strip scrolled (wso-speed profile, 2026-11-16).
  private func prepareFan(_ cards: Set<UUID>) {
    guard !cards.isEmpty else { return }
    fanCards = cards
    fanning = true
  }

  /// The sheet is up with its fan: any key, click or scroll ends it at once (and is then handled as usual), and it ends
  /// by `latestEnd` whatever its slide did.
  private func armFan() {
    guard fanning, fanMonitor == nil else { return }
    fanStartedAt = ProcessInfo.processInfo.systemUptime
    // Pointer action: none — ends the opening's slide, then the click, key or scroll goes on as usual
    fanMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) {
      [weak self] event in
      // The real cards show and are laid out before the event goes on, so it lands on them (a hidden view takes none).
      MainActor.assumeIsolated {
        guard let self, self.fanning else { return }
        self.endFan()
        self.app.commandSystem?.modalHostingView?.layoutSubtreeIfNeeded()
      }
      return event
    }
    // However its slide goes (a window the render server doesn't animate: off screen, a hidden desktop), it ends by then.
    DispatchQueue.main.asyncAfter(deadline: .now() + WorkspaceOverviewFan.latestEnd) { [weak self] in self?.endFan() }
  }

  /// The slide ended or was cut short: the real cards show, in one commit with the shapes going.
  func endFan() {
    if let fanMonitor { NSEvent.removeMonitor(fanMonitor) }
    fanMonitor = nil
    guard fanning else { return }
    fanning = false
    fanEnded = ProcessInfo.processInfo.systemUptime
    for id in fanCards { drawFlags[id]?.fanned = false }
  }

  /// The cards the strip shows, in its order (a search hides some), and how it's laid out.
  @ObservationIgnored private var stripOrder: [UUID] = []
  @ObservationIgnored private var stripWidth: CGFloat = 0
  @ObservationIgnored private var stripOffset: CGFloat = 0
  @ObservationIgnored private var towardEnd = true
  /// The cards wanted now: in view, one behind, two ahead in the strip's direction of travel.
  @ObservationIgnored private var demand = WorkspaceOverview.StripDemand(inView: [], ahead: [], behind: [])
  /// The one-shot run-loop observer that draws the next card after the frame's Core Animation commit.
  @ObservationIgnored private var drawObserver: CFRunLoopObserver?
  /// Each card's own view (`WorkspaceOverviewCardProbe`): where a card is, is read from it when asked.
  @ObservationIgnored private var cardViews: [UUID: WeakView] = [:]

  private final class WeakView {
    weak var view: NSView?
    init(_ view: NSView) { self.view = view }
  }

  func setCardView(_ view: NSView, for id: UUID) {
    // A probe out of the window (one a card's earlier look left behind) never replaces one in it.
    if view.window == nil, let current = cardViews[id]?.view, current !== view, current.window != nil { return }
    cardViews[id] = WeakView(view)
  }

  /// The cards' frames now, in the hosting view: read from the cards' views, so they are right wherever the strip has
  /// scrolled to under a held page (frames reported as the layout changes came late, or not at all, for a card the
  /// strip brought in).
  var cardFrames: [UUID: CGRect] {
    guard let host = app.commandSystem?.modalHostingView else { return [:] }
    var frames: [UUID: CGRect] = [:]
    for (id, box) in cardViews {
      guard let view = box.view, view.window != nil else { continue }
      frames[id] = view.convert(view.bounds, to: host)
    }
    return frames
  }
  /// The highlighted card's place among the cards shown, for the search field's keys.
  @ObservationIgnored private(set) var highlightIndex = 0
  /// The field's ↑ / ↓ just moved the highlight (its ⇥ / ⇧⇥ come through the same binding and jump a card).
  @ObservationIgnored private var movedByArrow = false
  @ObservationIgnored private var edgeScroll: Task<Void, Never>?
  @ObservationIgnored private var dragMonitor: Any?

  /// The sheet showing now, for the UI scenarios (`wsoverviewdrag` holds a page over a card).
  static weak var shown: WorkspaceOverviewState?

  /// The cards that have drawn their pages (or their placeholder) this showing, for the speed test (`wso-speed`): a
  /// card the strip shows that isn't in it is seen empty.
  @ObservationIgnored var rowsShown: Set<UUID> = []

  /// How often the card under the pointer changed (the speed test counts them while the strip moves).
  @ObservationIgnored var hoverChanges = 0

  /// The cards the strip shows now (any part of them).
  func cardsInView() -> [UUID] {
    let strip = stripFrame
    guard strip.width > 0 else { return [] }
    return cardFrames.filter { $0.value.maxX > strip.minX + 1 && $0.value.minX < strip.maxX - 1 }.map(\.key)
  }

  init(app: AppState, modals: ModalCenter, fan: Set<UUID> = []) {
    self.app = app
    self.modals = modals
    restingPointer = NSEvent.mouseLocation
    openedOn = app.currentWorkspace?.id
    prepareFan(fan)
    // This window's card draws its pages in the sheet's first frame.
    if let openedOn { drawFlag(openedOn).on = true }
  }

  // MARK: Drawing the cards' pages

  /// The sheet is up (its first frame is being laid out), the strip at `offset` showing `order`: after that frame the
  /// cards in view draw their pages, a card a frame, nearest this window's card first; then the ones ahead and behind
  ///.
  func beginDrawing(order: [UUID], stripWidth: CGFloat, offset: CGFloat) {
    drawing = true
    stripOrder = order
    self.stripWidth = stripWidth
    stripOffset = offset
    armFan()
    updateDemand()
    mainWindow = app.commandSystem?.modalHostingView?.window as? MainWindow
    mainWindow?.sheetHoldsDragRegions = true
  }

  /// From the sheet's first frame until it goes.
  @ObservationIgnored private var drawing = false
  /// The window under the sheet, while it's up.
  @ObservationIgnored private weak var mainWindow: MainWindow?

  /// The strip shows other cards (a search, a move) or got another width.
  func stripChanged(order: [UUID], stripWidth: CGFloat) {
    guard order != stripOrder || stripWidth != self.stripWidth else { return }
    stripOrder = order
    self.stripWidth = stripWidth
    updateDemand()
  }

  /// The strip scrolled (a trackpad, the keys, a held page): only which cards are wanted changes here; no card's pages
  /// are built on a scroll event.
  func stripScrolled(to offset: CGFloat) {
    // Not before the sheet's first frame or after it went (a late geometry change): nothing would take the holds off.
    guard offset != stripOffset, drawing else { return }
    // Cards sliding under a resting pointer don't rise as they pass (each rise re-drew a card mid-scroll): a hover
    // counts again once the pointer moves.
    if restingPointer == nil {
      restingPointer = NSEvent.mouseLocation
      hoveredCard = nil
    }
    towardEnd = offset > stripOffset
    stripOffset = offset
    updateDemand()
    holdCursorRectsWhileScrolling()
    holdPointer()
  }

  /// While the strip scrolls the window's cursor rects stay as they were (the cards' pointing hand under a still
  /// pointer), rebuilt once it has stopped for `scrollRest`, as through the shell's motions
  /// (`MainWindow.holdCursorRects`): each frame AppKit rebuilt them and posted itself a cursor update.
  private func holdCursorRectsWhileScrolling() {
    guard let window = mainWindow else { return }
    window.setCursorRectsHold(.strip, true)
    scrollRestTimer?.invalidate()
    let timer = Timer(timeInterval: Self.scrollRest, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated { self?.releaseScrollCursorHold() }
    }
    RunLoop.main.add(timer, forMode: .common)
    scrollRestTimer = timer
  }

  private func releaseScrollCursorHold() {
    scrollRestTimer?.invalidate()
    scrollRestTimer = nil
    mainWindow?.setCursorRectsHold(.strip, false)
    releasePointer()
  }

  /// The strip moves under a pointer that hasn't moved: its cards take no hover or click (`WorkspaceOverviewPointerHold`)
  /// until it rests (`scrollRest`) or the pointer acts. Each frame the strip moved, SwiftUI
  /// checked every card's and row's hover under the still pointer: about a third of the main thread while it scrolled
  /// (wso-speed profile, 2026-11-16). A move, a click or a new scroll gesture gives the cards the pointer back first, laid
  /// out before the event goes on, so it lands on them. Not while a page is dragged (its drop is read from the cards'
  /// frames, and its gesture keeps its row).
  private(set) var pointerHeld = false
  @ObservationIgnored private var pointerHoldMonitor: Any?

  private func holdPointer() {
    guard !pointerHeld, dragging == nil else { return }
    Self.trace?.append(("hold", CACurrentMediaTime()))
    pointerHeld = true
    // Pointer action: none — gives the cards the pointer back before a move, click or new scroll goes on as usual
    pointerHoldMonitor = NSEvent.addLocalMonitorForEvents(
      matching: [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { [weak self] event in
      MainActor.assumeIsolated {
        guard let self, self.pointerHeld else { return }
        // The same gesture's scrolls (and a wheel's, which have no phase) keep it held.
        if event.type == .scrollWheel, event.phase != .began, event.phase != .mayBegin { return }
        self.releasePointer()
        self.app.commandSystem?.modalHostingView?.layoutSubtreeIfNeeded()
      }
      return event
    }
  }

  private func releasePointer() {
    if let pointerHoldMonitor { NSEvent.removeMonitor(pointerHoldMonitor) }
    pointerHoldMonitor = nil
    if pointerHeld {
      Self.trace?.append(("release", CACurrentMediaTime()))
      pointerHeld = false
    }
  }

  /// The speed test's trace of the drawing and the pointer hold: what happened when (`CACurrentMediaTime`); nil, and
  /// nothing kept, outside the test.
  @ObservationIgnored static var trace: [(event: String, at: CFTimeInterval)]?

  private static let scrollRest: TimeInterval = 0.25
  @ObservationIgnored private var scrollRestTimer: Timer?

  /// The sheet went: nothing more is drawn for it.
  func endDrawing() {
    drawing = false
    endFan()
    if let drawObserver { CFRunLoopObserverInvalidate(drawObserver) }
    drawObserver = nil
    framePacer?.cancel()
    stripOrder = []
    if scrollRestTimer != nil { releaseScrollCursorHold() }
    releasePointer()
    mainWindow?.sheetHoldsDragRegions = false
    mainWindow = nil
  }

  private func updateDemand() {
    demand = WorkspaceOverview.stripDemand(count: stripOrder.count, offset: stripOffset, stripWidth: stripWidth,
                                           inset: WorkspaceOverviewModalView.horizontalInset, cardWidth: WorkspaceOverviewLayout.cardWidth,
                                           spacing: WorkspaceOverviewLayout.cardSpacing, towardEnd: towardEnd)
    for index in demand.inView + demand.ahead + demand.behind where stripOrder.indices.contains(index) {
      let flag = drawFlag(stripOrder[index])
      if !flag.near { flag.near = true }
    }
    if nextCard() != nil { armDrawObserver() }
  }

  /// The next card to draw its pages: the highlighted one, then the ones in view nearest the strip's middle, then the
  /// ones ahead, then the one behind; nil when every wanted card has its pages.
  private func nextCard() -> UUID? {
    func undrawn(_ index: Int) -> UUID? {
      guard stripOrder.indices.contains(index) else { return nil }
      let id = stripOrder[index]
      return drawFlag(id).on ? nil : id
    }
    let wanted = demand.inView + demand.ahead + demand.behind
    if let highlight, let index = stripOrder.firstIndex(of: highlight), wanted.contains(index), let id = undrawn(index) { return id }
    let mid = demand.inView.isEmpty ? 0 : Double(demand.inView[0] + demand.inView[demand.inView.count - 1]) / 2
    for index in demand.inView.sorted(by: { abs(Double($0) - mid) < abs(Double($1) - mid) }) {
      if let id = undrawn(index) { return id }
    }
    for index in demand.ahead + demand.behind {
      if let id = undrawn(index) { return id }
    }
    return nil
  }

  /// Draws the next card once this pass's frame is committed (Core Animation's observer is at order 2,000,000), never
  /// from a queue hop or a task, which can run before the commit and put the work in the frame it was kept out of; and
  /// then at the display's next frame, not in the next pass: drawn in the next pass, a card was laid out right after the
  /// one before it, and two or three of them (35-50 ms each on the fixture) made one frame of 100-150 ms while the strip
  /// scrolled. The run loop is woken so the next pass reaches the commit rather than
  /// whenever something else wakes it.
  private func armDrawObserver() {
    guard drawObserver == nil else { return }
    let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
    guard let observer = CFRunLoopObserverCreateWithHandler(nil, activities, false, 2_000_002, { [weak self] _, _ in
      MainActor.assumeIsolated { self?.drawAtNextFrame() }
    }) else { return }
    drawObserver = observer
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    CFRunLoopWakeUp(CFRunLoopGetMain())
  }

  private func drawAtNextFrame() {
    drawObserver = nil
    guard let view = app.commandSystem?.modalHostingView, view.window != nil else { return drawNext() }
    if framePacer == nil { framePacer = NextFrame() }
    framePacer?.run(on: view) { [weak self] in self?.drawNext() }
  }

  @ObservationIgnored private var framePacer: NextFrame?

  private func drawNext() {
    drawObserver = nil
    guard !stripOrder.isEmpty, let id = nextCard() else { return }
    Self.trace?.append(("fill", CACurrentMediaTime()))
    drawFlag(id).on = true
    if nextCard() != nil { armDrawObserver() }
  }

  private var library: BrowserLibrary { app.library }
  /// The workspace this window shows.
  var current: Workspace? { app.currentWorkspace }

  // MARK: Opening

  /// A click anywhere on a card (its name, a page, the room under them) or ↩: the sheet closes and the workspace shows
  /// as it was left, whatever page was clicked. One another window shows comes forward there, as from the sidebar.
  func open(_ workspace: Workspace) {
    guard library.workspaces.contains(workspace) else { return }
    modals.dismiss()
    // Quick as Q, with Lazy Search over a New Page there (`AppState.pickWorkspace`), once the sheet is down.
    app.pickWorkspace(workspace)
  }

  // MARK: Moving

  /// Moves a page (and its subpages) to another workspace, where the sheet is: nothing is gone to, and its undo puts it
  /// back the same way (`BrowserActions.moveTab(…inPlace:)`).
  func move(_ id: UUID, to targetID: UUID) {
    guard let tab = library.tab(withID: id), let target = library.workspaces.first(where: { $0.id == targetID }),
          WorkspaceOverview.verdict(moving: tab, to: target, in: library) == .allowed else { return }
    app.actions.moveTab(tab, to: target, inPlace: true)
    // Under a search, the card pointed at or the keys' card may have lost its last match and left the strip.
    let cards = shownCards()
    if let hovered = hoveredCard, !cards.contains(hovered) { hoveredCard = nil }
    if let highlight, !cards.contains(highlight) { queryChanged() }
  }

  /// ⌘Z with nothing typed in the search field: the app's undo (the move just made).
  func undo() { app.undo() }

  // MARK: Dragging

  func verdict(for workspace: Workspace) -> WorkspaceOverview.DropVerdict? {
    guard let dragging, let tab = library.tab(withID: dragging.tabID) else { return nil }
    return WorkspaceOverview.verdict(moving: tab, to: workspace, in: library)
  }

  /// A row's drag gesture began (its first move). From here the pointer is followed by an event monitor, as the
  /// sidebar's drags are (`DragController`): the row can go away under the drag (its card scrolled out of the strip by
  /// a page held on the strip's edge) and the drag goes on.
  func beginDrag(_ tab: BrowserTab, at location: CGPoint) {
    guard dragging == nil, WorkspaceOverview.canMove(tab) else { return }
    dragging = Dragging(tabID: tab.id, sourceID: tab.workspace?.id, title: WorkspaceOverview.title(of: tab),
                        subpages: WorkspaceOverview.movingPages(tab).count - 1)
    dragLocation = location
    updateDropTarget()
    startEdgeScroll()
    // A mouse-down too: with the button held none comes, so one means the mouse-up went elsewhere; the drag ends there
    // with no drop.
    // Pointer action: page-drag-to-workspace
    dragMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp, .leftMouseDown]) { [weak self] event in
      nonisolated(unsafe) let event = event
      MainActor.assumeIsolated { self?.process(event) }
      return event
    }
  }

  private func process(_ event: NSEvent) {
    guard dragging != nil else { return }
    switch event.type {
    case .leftMouseDragged:
      guard let location = location(of: event) else { return }
      dragLocation = location
      updateDropTarget()
    case .leftMouseUp:
      if let location = location(of: event) { dragLocation = location }
      drop()
    default:
      cancelDrag()
    }
  }

  /// Where a mouse event is in the modal layer's hosting view (top-left origin: SwiftUI's `.global` there).
  private func location(of event: NSEvent) -> CGPoint? {
    guard let view = app.commandSystem?.modalHostingView, let window = view.window else { return nil }
    var point = event.locationInWindow
    if let other = event.window, other !== window { point = window.convertPoint(fromScreen: other.convertPoint(toScreen: point)) }
    return view.convert(point, from: nil)
  }

  /// The page is let go: it moves to the card it's over, if it may.
  private func drop() {
    guard let dragging else { return }
    updateDropTarget()
    let target = dropTarget
    cancelDrag()
    if let target { move(dragging.tabID, to: target) }
  }

  func cancelDrag() {
    if let dragMonitor { NSEvent.removeMonitor(dragMonitor) }
    dragMonitor = nil
    edgeScroll?.cancel()
    edgeScroll = nil
    dragging = nil
    dropTarget = nil
  }

  /// The card under the dragged page, when the page may go there: only inside the strip (a card scrolled under the
  /// sheet's edge takes nothing).
  private func updateDropTarget() {
    var target: UUID?
    if let dragging, stripFrame.contains(dragLocation), let id = WorkspaceOverview.card(at: dragLocation, frames: cardFrames),
       let tab = library.tab(withID: dragging.tabID), let workspace = library.workspaces.first(where: { $0.id == id }),
       WorkspaceOverview.verdict(moving: tab, to: workspace, in: library) == .allowed {
      target = id
    }
    if dropTarget != target { dropTarget = target }
  }

  /// A page held near the strip's left or right edge brings in the next card that way, one at a time.
  private func startEdgeScroll() {
    edgeScroll?.cancel()
    edgeScroll = Task { @MainActor [weak self] in
      var next: Date?
      var token = 0
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(50))
        guard let self, let dragging = self.dragging else { return }
        // The page left its workspace meanwhile (done or moved on another Mac): nothing to drop.
        guard let tab = self.library.tab(withID: dragging.tabID), tab.workspace?.id == dragging.sourceID,
              !tab.liveState.pendingDeletion else { self.cancelDrag(); return }
        // The cards move under a page held still.
        self.updateDropTarget()
        let strip = self.stripFrame
        let inStrip = self.dragLocation.y >= strip.minY && self.dragLocation.y <= strip.maxY
        let direction = inStrip ? WorkspaceOverview.edgeScrollDirection(at: self.dragLocation.x, minX: strip.minX, maxX: strip.maxX) : 0
        guard direction != 0 else { next = nil; continue }
        let now = Date()
        guard let due = next else { next = now.addingTimeInterval(WorkspaceOverview.edgeScrollDelay); continue }
        guard now >= due else { continue }
        next = now.addingTimeInterval(WorkspaceOverview.edgeScrollInterval)
        let frames = self.cardFrames
        let order = WorkspaceOverview.workspaces(in: self.library).map(\.id).filter { frames[$0] != nil }
        guard let card = WorkspaceOverview.edgeScrollTarget(direction: direction, order: order, frames: frames,
                                                             minX: strip.minX, maxX: strip.maxX) else { continue }
        token += 1
        self.scrollStep = ScrollStep(card: card, towardEnd: direction > 0, token: token)
      }
    }
  }

  // MARK: Keys

  /// The cards the sheet shows now, in the strip's order: what the keys walk.
  private func shownCards() -> [UUID] {
    // Nothing typed: every workspace has its card, and no card's rows are built to say so.
    guard !WorkspaceOverview.Query(query).isEmpty else { return WorkspaceOverview.workspaces(in: library).map(\.id) }
    return WorkspaceOverview.cards(in: library, current: current, query: query).map(\.id)
  }

  /// The pointer moved on a card, or left it.
  func hover(_ id: UUID, _ isOn: Bool) {
    if isOn {
      let pointer = NSEvent.mouseLocation
      if let resting = restingPointer, abs(pointer.x - resting.x) < 1, abs(pointer.y - resting.y) < 1 { return }
      restingPointer = nil
      if hoveredCard != id {
        hoveredCard = id
        hoverChanges += 1
      }
    } else if !isOn, hoveredCard == id {
      hoveredCard = nil
    }
  }

  private func setHighlight(_ index: Int?, in cards: [UUID]) {
    // A key moves the raised card off the one the pointer was on (which may not get its hover's end: the arrows hide
    // the pointer and scroll the strip under it).
    hoveredCard = nil
    restingPointer = NSEvent.mouseLocation
    guard let index, cards.indices.contains(index) else {
      highlight = nil
      highlightIndex = 0
      return
    }
    highlightIndex = index
    highlight = cards[index]
  }

  /// A search starts on the first card with a match; no search, nothing is highlighted (↩ does nothing).
  func queryChanged() {
    let cards = shownCards()
    setHighlight(WorkspaceOverview.Query(query).isEmpty ? nil : 0, in: cards)
  }

  /// The card before or after the one pointed at or highlighted; the first key starts on this window's workspace's
  /// card (`WorkspaceOverview.cardKey`).
  private func step(forward: Bool) {
    let cards = shownCards()
    let at = (pointedCard ?? highlight).flatMap { id in cards.firstIndex(of: id) }
    setHighlight(WorkspaceOverview.cardKey(from: at, cards: cards, current: current?.id, forward: forward), in: cards)
  }

  /// ↑ / ↓: the card before or after, as ← / → (the field's ↑ / ↓ are never its caret's). Returns its place for the
  /// field.
  func moveHighlight(down: Bool) -> Int {
    movedByArrow = true
    step(forward: down)
    return highlightIndex
  }

  /// ← / →: the card beside, while nothing is typed (with a search typed they move the field's caret, and ⇥ / ⇧⇥
  /// change card).
  func moveCard(right: Bool) -> Bool {
    guard query.isEmpty else { return false }
    step(forward: right)
    return true
  }

  /// The search field writes its highlighted option (today's `fieldHighlight`, in main's WorkspaceOverviewState.swift): ↑ / ↓
  /// set it through `moveHighlight`; anything else it writes is ⇥ (one more) or ⇧⇥ (one less, or its wrap to the end).
  func fieldSetHighlight(_ index: Int) {
    if movedByArrow {
      movedByArrow = false
    } else {
      step(forward: index == highlightIndex + 1)
    }
  }

  /// ↩: the workspace of the card pointed at, else of the highlighted one: the raised one.
  func openHighlight() {
    guard let id = pointedCard ?? highlight, shownCards().contains(id),
          let workspace = library.workspaces.first(where: { $0.id == id }) else { return }
    open(workspace)
  }

  /// Esc: a search clears before the sheet closes.
  func escape() -> Bool {
    guard !query.isEmpty else { return false }
    query = ""
    return true
  }
}

/// Runs an action once, at a view's display's next frame (`WorkspaceOverviewState.drawAtNextFrame`).
@MainActor
private final class NextFrame: NSObject {
  private var link: CADisplayLink?
  private var action: (@MainActor () -> Void)?

  /// The action replaces one still waiting.
  func run(on view: NSView, _ action: @escaping @MainActor () -> Void) {
    self.action = action
    guard link == nil else { return }
    let link = view.displayLink(target: self, selector: #selector(tick(_:)))
    link.add(to: .main, forMode: .common)
    self.link = link
  }

  func cancel() {
    link?.invalidate()
    link = nil
    action = nil
  }

  @objc private func tick(_ link: CADisplayLink) {
    let action = self.action
    cancel()
    action?()
  }
}
