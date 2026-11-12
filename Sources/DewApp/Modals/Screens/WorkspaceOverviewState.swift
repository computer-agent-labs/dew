import AppKit
import DewCore
import Observation
import SwiftUI

/// The Workspaces sheet's own state (`WorkspaceOverviewModalView`): its search, the page the keys are on, and the page
/// being dragged. None of it is the sidebar's, and nothing in the model changes
/// before a page is dropped.
@MainActor
@Observable
final class WorkspaceOverviewState {
  let app: AppState
  let modals: ModalCenter

  var query = ""
  /// The page the arrow keys are on (↩ opens it), and its card.
  private(set) var highlight: UUID?
  private(set) var highlightCard: UUID?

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
  /// The highlighted page's place among the pages shown, for the search field's keys.
  @ObservationIgnored private var highlightIndex = 0
  /// The field's ↑ / ↓ just moved the highlight (its ⇥ / ⇧⇥ come through the same binding and jump a card).
  @ObservationIgnored private var movedByArrow = false
  @ObservationIgnored private var edgeScroll: Task<Void, Never>?
  @ObservationIgnored private var dragMonitor: Any?

  /// The sheet showing now, for the UI scenarios (`wsoverviewdrag` holds a page over a card).
  static weak var shown: WorkspaceOverviewState?

  init(app: AppState, modals: ModalCenter) {
    self.app = app
    self.modals = modals
  }

  private var library: BrowserLibrary { app.library }
  /// The workspace this window shows.
  var current: Workspace? { app.currentWorkspace }

  // MARK: Opening

  /// A click on a page (or ↩): the sheet closes and the page shows. One in a mini-window: that window comes forward. A
  /// page that left meanwhile (done, its workspace archived): nothing, never a copy.
  func open(_ id: UUID) {
    guard let tab = library.tab(withID: id), let workspace = tab.workspace, library.workspaces.contains(workspace),
          !tab.liveState.pendingDeletion else { return }
    modals.dismiss()
    if tab.liveState.miniWindowID != nil {
      app.effects.miniWindows.bringForward(tabID: tab.id)
      return
    }
    app.actions.goToTab(tab)
  }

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

  /// A page the sheet shows: its card, and its line in the card's list (folder names, dividers and labels have lines).
  private typealias ShownPage = (card: UUID, page: UUID, isContext: Bool, row: Int)

  /// The pages the sheet shows now, card by card, top to bottom: what the arrow keys walk.
  private func shownPages() -> [ShownPage] {
    WorkspaceOverview.cards(in: library, current: current, query: query).flatMap { card in
      card.rows.enumerated().compactMap { line, row in row.page.map { (card.id, $0.id, row.isContext, line) } }
    }
  }

  private func setHighlight(_ index: Int?, in pages: [ShownPage]) {
    guard let index, pages.indices.contains(index) else {
      highlight = nil
      highlightCard = nil
      highlightIndex = 0
      return
    }
    highlightIndex = index
    highlight = pages[index].page
    highlightCard = pages[index].card
  }

  /// A search starts on its first match (not on a page shown only to place a matching subpage); no search, nothing is
  /// highlighted (↩ does nothing).
  func queryChanged() {
    let pages = shownPages()
    setHighlight(WorkspaceOverview.Query(query).isEmpty ? nil : pages.firstIndex { !$0.isContext }, in: pages)
  }

  /// ↑ / ↓: the page above or below, through the cards; the first press starts on the page this window's workspace
  /// shows (`WorkspaceOverview.keyStart`). Returns its place for the field.
  func moveHighlight(down: Bool) -> Int {
    let pages = shownPages()
    guard !pages.isEmpty else { return highlightIndex }
    movedByArrow = true
    guard let at = highlight.flatMap({ id in pages.firstIndex { $0.page == id } }) else {
      setHighlight(keyStart(in: pages), in: pages)
      return highlightIndex
    }
    setHighlight(min(max(at + (down ? 1 : -1), 0), pages.count - 1), in: pages)
    return highlightIndex
  }

  private func keyStart(in pages: [ShownPage]) -> Int? {
    WorkspaceOverview.keyStart(cards: pages.map(\.card), pages: pages.map(\.page), current: current?.id,
                               shown: current?.primaryTab?.id)
  }

  /// ⇥ / ⇧⇥: the first page of the next or previous card. → / ← (`level`): its page nearest the highlighted one's
  /// line. With nothing highlighted, any of them starts where the arrows do (`keyStart`).
  private func jumpCard(forward: Bool, level: Bool = false) {
    let pages = shownPages()
    guard !pages.isEmpty else { return }
    guard let at = highlight.flatMap({ id in pages.firstIndex { $0.page == id } }) else {
      setHighlight(keyStart(in: pages), in: pages)
      return
    }
    if let index = WorkspaceOverview.cardStep(from: at, cards: pages.map(\.card), rows: pages.map(\.row), forward: forward, level: level) {
      setHighlight(index, in: pages)
    }
  }

  /// ← / →: the card beside, while nothing is typed (with a search typed they move the field's caret, and ⇥ / ⇧⇥
  /// change card).
  func moveCard(right: Bool) -> Bool {
    guard query.isEmpty else { return false }
    jumpCard(forward: right, level: true)
    return true
  }

  /// The search field's highlighted option: ↑ / ↓ set it through `moveHighlight`; anything else it writes is ⇥ (one
  /// more) or ⇧⇥ (one less, or its wrap to the end).
  var fieldHighlight: Binding<Int> {
    Binding(get: { self.highlightIndex }, set: { index in
      if self.movedByArrow {
        self.movedByArrow = false
      } else {
        self.jumpCard(forward: index == self.highlightIndex + 1)
      }
    })
  }

  func openHighlight() {
    if let highlight { open(highlight) }
  }

  /// Esc: a search clears before the sheet closes.
  func escape() -> Bool {
    guard !query.isEmpty else { return false }
    query = ""
    return true
  }
}
