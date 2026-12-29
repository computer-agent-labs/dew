import AppKit
import DewCore

/// Where a dragged page can be let go to show in a pane. It draws nothing: it tells the drag engine the frame
/// (`SidebarDropFrames`) while a page is dragged. With one page open that's the whole page area: the main card slides over
/// for the page and shows its place (`SidePlace`). With two, each card: the one under the page steps back (`CardStepBack`).
///
/// The two cards' watch the drag themselves (`DragController.otherPaneTakes`), at the card the root last gave them
/// (`place`), so a drag's start and end lay out nothing.
@MainActor
final class SplitDropTarget: NSView {
  /// Which drop it is, and the drag engine's frame it registers.
  enum Slot {
    /// One page open: the whole page area (`dropFrames.splitScreen`).
    case splitScreen
    /// The main page's card (`dropFrames.mainCard`, `.splitScreen(toSide: false)`).
    case mainCard
    /// The side page's card (`dropFrames.sideCard`, `.splitScreen(toSide: true)`).
    case sideCard
  }

  private let app: AppState
  let slot: Slot
  /// A page is dragged that the cards take (read under `wantObservation`).
  private var wantObservation: StateObservation?
  private var paneWanted = false
  /// The card the root last placed it at (nil: no card there).
  private var paneCard: CGRect?
  /// The drop frame last registered.
  private var registered: CGRect?

  init(app: AppState, slot: Slot = .splitScreen) {
    self.app = app
    self.slot = slot
    super.init(frame: .zero)
    isHidden = true
    guard slot != .splitScreen else { return }
    wantObservation = StateObservation(value: { [weak self] in self?.readWanted() ?? false }, changed: { [weak self] _ in
      guard let self else { return }
      self.paneWanted = self.readWanted()
      self.show(self.paneWanted ? self.paneCard : nil)
    })
    paneWanted = readWanted()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// A page is dragged, no favorite, and the cards take pages. Reads `app.sidebar.stripMounted` first, so a strip just
  /// mounted has its first drag seen too, while the column's drags follow no layout state.
  private func readWanted() -> Bool {
    if app.sidebar.tabDrag == nil {
      guard app.sidebar.stripMounted else { return false }
      _ = app.layout.isDraggingSidebarItem
    }
    guard let dragged = DragController.activePageDrag(app: app) else { return false }
    return DragController.otherPaneTakes(dragged.tab, app: app)
  }

  /// A card's target at `card` (nil: that card isn't there), from the root's layout pass; registered while it's wanted.
  func place(_ card: CGRect?) {
    paneCard = card
    show(paneWanted ? card : nil)
  }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  /// Registers `card` for the drag engine, or takes it back. Just after the root's layout pass that calls it: a write
  /// there reads the drop frames too, and the root's layout would then follow every drop frame a drag registers.
  func show(_ card: CGRect?) {
    isHidden = card == nil
    var frame: CGRect?
    if let card {
      self.frame = card
      guard let host = window?.contentView else { return }
      let r = convert(bounds, to: nil)
      frame = CGRect(x: r.minX, y: host.bounds.height - r.maxY, width: r.width, height: r.height)
    }
    guard frame != registered else { return }
    registered = frame
    let key: WritableKeyPath<SidebarDropFrames, CGRect?> = switch slot {
      case .splitScreen: \.splitScreen
      case .mainCard: \.mainCard
      case .sideCard: \.sideCard
    }
    DispatchQueue.main.async { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.registered == frame, self.app.sidebar.dropFrames[keyPath: key] != frame else { return }
        self.app.sidebar.dropFrames[keyPath: key] = frame
      }
    }
  }
}
