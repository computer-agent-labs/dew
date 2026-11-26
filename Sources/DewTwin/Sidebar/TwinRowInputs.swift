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

  /// Each workspace's facts its page rows read (`TwinRowSpace`), by workspace.
  @ObservationIgnored private var spaces: [ObjectIdentifier: TwinRowSpace] = [:]

  /// `workspace`'s facts for its page rows (its focused pane, select mode), watched once here for all of them, fresh.
  /// Made only outside an observation's tracking (a row given a page reads it there first): made inside one, what it reads
  /// would be tracked on the row too. Nil then, for no workspace and with `DEW_ROW_FACTS_EACH=1`: the row reads the
  /// workspace itself, as before.
  func space(for workspace: Workspace?) -> TwinRowSpace? {
    guard !TwinRowSpace.off, let workspace else { return nil }
    let key = ObjectIdentifier(workspace)
    if let space = spaces[key], space.workspace === workspace {
      space.refreshIfStale()
      return space
    }
    guard TwinObservation.trackingDepth == 0 else { return nil }
    // A workspace gone: its facts go (a new one may have its address).
    spaces = spaces.filter { $0.value.workspace != nil }
    let space = TwinRowSpace(workspace)
    spaces[key] = space
    return space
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

/// One workspace's facts its page rows read (`TwinTabRow.Shown`), as plain values written only when they change:
/// whether its side pane has the keyboard (`liveState.focusedOn`) and its select mode's pages (`liveState.selection`).
///
/// Each row read those on the workspace itself, so a write of either woke every row of the workspace, the same value too:
/// ⌘T and a page shown write `focusedOn = .primary` as it already is (`BrowserActions.goToTab`), and a drop or a folder
/// move writes `selection = []` to an empty selection. Each woken row read its ~30 inputs again to find nothing changed.
/// Now that write wakes this one reading, and a row is told only when the value changes. Only the rows in a pane read
/// the focused pane at all (`TwinTabRow.activeInList`): what the rows show changes only for those.
///
/// Read as `TwinRowInputs` is: fresh outside a tracking (`refreshIfStale`), as last read inside one, the refresh queued
/// for the change (this turn, `TwinUpdateCycle`) telling the rows.
///
/// `DEW_ROW_FACTS_EACH=1` (or `DEW_ROW_INPUTS_EACH=1`, the lane's earlier switch): the rows read the workspace, as before.
@MainActor @Observable
final class TwinRowSpace {
  /// The side pane has the keyboard (`focusedOn == .secondary`).
  private(set) var focusSecondary = false
  /// Select mode's pages, by identity (`selection`; empty: not in select mode).
  private(set) var selection: Set<ObjectIdentifier> = []

  @ObservationIgnored private(set) weak var workspace: Workspace?
  /// The selected pages themselves, kept so no identity in `selection` is a new page's while it's listed.
  @ObservationIgnored private var selected: [BrowserTab] = []
  @ObservationIgnored private var stale = false
  @ObservationIgnored private var queued = false
  @ObservationIgnored private var generation = 0

  static let off = TwinRowInputs.off || ProcessInfo.processInfo.environment["DEW_ROW_FACTS_EACH"] == "1"

  init(_ workspace: Workspace) {
    self.workspace = workspace
    read()
  }

  /// Reads the workspace again if it was written since: before a row reads this outside a tracking.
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
      self.read()
    }
  }

  /// Reads the workspace, tracking it (once, here, for all its rows), and writes each value that changed.
  private func read() {
    guard let workspace else { return }
    stale = false
    generation &+= 1
    let mine = generation
    if TwinCounts.isOn { TwinCounts.fires["TwinRowSpace.read", default: 0] += 1 }
    let now = withObservationTracking {
      (workspace.liveState.focusedOn == .secondary, workspace.liveState.selection)
    } onChange: { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.generation == mine else { return }
        self.markStale()
      }
    }
    if focusSecondary != now.0 { focusSecondary = now.0 }
    let ids = Set(now.1.map { ObjectIdentifier($0) })
    if selection != ids { selection = ids }
    selected = now.1
  }
}
