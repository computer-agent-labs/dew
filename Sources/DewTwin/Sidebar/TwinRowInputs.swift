import AppKit
import DewCore
import Observation
import ObjectiveC

/// The window-wide inputs every page row reads (`TwinTabRow.Shown`): the applet and the split, the palette, the
/// preferences the row goes by, the rename, Dew Agent's rename marks, keyboard navigation, the drag and Clean up's hover.
/// Watched once per window here, written only when they change, and handed to the list's page rows through their
/// content (`RowContent.inputs`), as the current workspace is handed to them (`RowCellCurrentWorkspace`).
///
/// A page row read about 16 of them itself, on six objects (the app, its sidebar, palette and preferences, Dew Agent's rename
/// marks, `FullKeyboardAccess`): each reused cell tracked them all again, and the cell's old tracking stayed on all six
/// until their next write (`TwinObservation.cancel()` only sets a flag). Now a row tracks two to four properties of this
/// one object.
///
/// Kept in parts a row reads only when it needs them, as it read their sources: `isDragging` only on a hovered row,
/// `drag` only on a dragged one, `hoveringCleanUp` only on a page Clear closes; `pane` alone is what the load
/// fill reads. Each part is written only when it changes, so a row is told only of what it reads.
///
/// Fresh whenever a row reads it outside an observation's tracking (a cell given a page, an observation's comparison):
/// a source written since the last reading is read again first (`refreshIfStale`). Inside a tracking (where reading the
/// sources would track them on the row again) the row gets the last reading; its tracking is on this object, so the
/// refresh queued for the change (this turn, `TwinUpdateCycle`) tells it.
///
/// `DEW_ROW_INPUTS_EACH=1` (or `DEW_ROWS_AFTER_SWITCH_OLD=1` / `DEW_ROW_LAYOUT_OLD=1`, the lane's earlier switches): the
/// rows read the window's inputs themselves, and read what they show once more on reuse, as before.
@MainActor @Observable
final class TwinRowInputs {
  /// What every page row reads, the same for all of them.
  struct Common: Equatable {
    var accent = NSColor.clear
    var accentAlt = NSColor.clear
    var frameHighlight = NSColor.clear
    var neutralPage: NSColor?
    var magicScheme = false
    var onlyColorLoadedTabIcons = false
    var lockedSectionEnabled = false
    var renamingTabID: UUID?
    /// `FullKeyboardAccess.shared.isOn`.
    var keyboardNavigation = false
  }

  /// The applet and the split (the pill, the shown page, the load fill).
  struct Pane: Equatable {
    var appletOpen = false
    var splitShowsSide = false
  }

  /// A page dragged in the list (`app.sidebar.tabDrag`), as its dragged row reads it.
  struct Drag: Equatable {
    /// Over a slot (`draggedPosition`).
    var lit = false
    var subTab: Bool?
  }

  private(set) var common = Common()
  private(set) var pane = Pane()
  private(set) var isDragging = false
  private(set) var drag: Drag?
  private(set) var hoveringCleanUp = false

  @ObservationIgnored private weak var app: AppState?
  /// A source was written since the last reading.
  @ObservationIgnored private var stale = false
  @ObservationIgnored private var queued = false
  /// The reading whose tracking is the live one (an older one's change does nothing).
  @ObservationIgnored private var generation = 0

  static let off: Bool = SidebarDragFixes.rowsAfterSwitchOld || SidebarDragFixes.rowLayoutOld
    || ProcessInfo.processInfo.environment["DEW_ROW_INPUTS_EACH"] == "1"

  /// The window's (one per `AppState`); nil with `DEW_ROW_INPUTS_EACH=1`.
  static func of(_ app: AppState) -> TwinRowInputs? {
    guard !off else { return nil }
    if let inputs = objc_getAssociatedObject(app, &twinRowInputsKey) as? TwinRowInputs { return inputs }
    let inputs = TwinRowInputs(app)
    objc_setAssociatedObject(app, &twinRowInputsKey, inputs, .OBJC_ASSOCIATION_RETAIN)
    return inputs
  }

  private init(_ app: AppState) {
    self.app = app
    read()
  }

  /// Reads the sources again if one was written since: before a row reads this outside a tracking.
  func refreshIfStale() {
    guard stale, TwinObservation.trackingDepth == 0 else { return }
    read()
  }

  private func markStale() {
    stale = true
    guard !queued else { return }
    queued = true
    TwinUpdateCycle.shared.enqueue { [weak self] in
      guard let self else { return }
      self.queued = false
      // Read again even when a row already did: one read in the change's own notice (before the value is set) would
      // have read the old one.
      self.read()
    }
  }

  /// Reads every source, tracking them (once, here, for all the rows), and writes each part that changed.
  private func read() {
    guard let app else { return }
    stale = false
    generation &+= 1
    let mine = generation
    if TwinCounts.isOn { TwinCounts.fires["TwinRowInputs.read", default: 0] += 1 }
    let now = withObservationTracking { Self.sources(app) } onChange: { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.generation == mine else { return }
        self.markStale()
      }
    }
    if common != now.common { common = now.common }
    if pane != now.pane { pane = now.pane }
    if isDragging != now.isDragging { isDragging = now.isDragging }
    if drag != now.drag { drag = now.drag }
    if hoveringCleanUp != now.hoveringCleanUp { hoveringCleanUp = now.hoveringCleanUp }
  }

  /// The sources, read as `TwinTabRow.Shown` reads them.
  private static func sources(_ app: AppState) -> (common: Common, pane: Pane, isDragging: Bool, drag: Drag?, hoveringCleanUp: Bool) {
    let palette = app.palette
    var common = Common()
    common.accent = palette.accent
    common.accentAlt = palette.accentAlt
    common.frameHighlight = palette.frameHighlight
    common.neutralPage = palette.neutralSelection?.page
    common.magicScheme = app.preferences.colorScheme == .magic
    common.onlyColorLoadedTabIcons = app.preferences.onlyColorLoadedTabIcons
    common.lockedSectionEnabled = app.preferences.lockedSectionEnabled
    common.renamingTabID = app.sidebar.renamingTabID
    common.keyboardNavigation = FullKeyboardAccess.shared.isOn
    let pane = Pane(appletOpen: app.activeApplet != nil, splitShowsSide: app.splitScreenShowsSideTab)
    let drag = app.sidebar.tabDrag.map { Drag(lit: $0.draggedPosition != nil, subTab: $0.draggedIsSubTab) }
    return (common, pane, app.sidebar.isDragging, drag, app.sidebar.hoveringCleanUp)
  }
}

nonisolated(unsafe) private var twinRowInputsKey: UInt8 = 0
