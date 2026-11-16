import AppKit
import DewCore
import Observation
import SwiftUI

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
  private(set) var highlight: UUID?
  /// The card under the pointer, until a key moves the highlight (the pointer may stay on it).
  private var hoveredCard: UUID?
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
  private(set) var dragging: Dragging?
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

  /// The strip's frame and the sheet's, in the modal layer's hosting view (top-left origin), where the drag's pointer
  /// is read too.
  @ObservationIgnored var stripFrame: CGRect = .zero
  @ObservationIgnored var sheetFrame: CGRect = .zero
  /// The strip has scrolled to this window's workspace, as it opens: from then on the cards near the view draw their
  /// pages (before, the strip still shows its start for a moment).
  var stripPlaced = false
  /// Each card's own view (`WorkspaceOverviewCardProbe`): where a card is, is read from it when asked.
  @ObservationIgnored private var cardViews: [UUID: WeakView] = [:]

  private final class WeakView {
    weak var view: NSView?
    init(_ view: NSView) { self.view = view }
  }

  func setCardView(_ view: NSView, for id: UUID) { cardViews[id] = WeakView(view) }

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
  @ObservationIgnored private var highlightIndex = 0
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

  init(app: AppState, modals: ModalCenter) {
    self.app = app
    self.modals = modals
    restingPointer = NSEvent.mouseLocation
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
    app.actions.goToWorkspace(workspace)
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

  /// Where a mouse event is in the modal layer's hosting view (top-left origin).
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
    WorkspaceOverview.cards(in: library, current: current, query: query).map(\.id)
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

  /// The search field's highlighted option: ↑ / ↓ set it through `moveHighlight`; anything else it writes is ⇥ (one
  /// more) or ⇧⇥ (one less, or its wrap to the end).
  var fieldHighlight: Binding<Int> {
    Binding(get: { self.highlightIndex }, set: { index in
      if self.movedByArrow {
        self.movedByArrow = false
      } else {
        self.step(forward: index == self.highlightIndex + 1)
      }
    })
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
