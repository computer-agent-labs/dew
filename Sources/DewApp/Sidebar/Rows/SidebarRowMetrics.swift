import AppKit
import DewCore

// The sidebar rows' metrics and the list's empty-space menu.

/// The sidebar's row sizes at the person's Text size (`DewType`): `Metrics`' own at Default and Smaller, taller rows and
/// bigger favicons above it. Every page, folder, label and title row reads these (glass, hit tests, drag previews and
/// drop math too), so the whole lit row keeps its glass at every size; the first-launch intro reads `Metrics` itself.
enum RowSize {
  /// A page row's pill (36 at Default): it grows as the body line does.
  static var pill: CGFloat { DewType.height(Metrics.tabPillHeight) }  // text-size: the live pill, from the base
  /// A page row (40 at Default): the pill and its 2 pt above and below.
  static var pitch: CGFloat { pill + gap }
  /// The pill's room above and below it, together (4 pt): fixed.
  static var gap: CGFloat { Metrics.tabRowPitch - Metrics.tabPillHeight }  // text-size: the 2 + 2 pt between pills
  /// The workspace title's row in the list (a pill's height).
  static var title: CGFloat { pill }
  /// A favicon beside a row's title (15 at Default, 17 at Largest).
  static var favicon: CGFloat { DewType.icon(Metrics.faviconSize) }  // text-size: the live favicon, from the base
  /// How much the favicon grew (0 at Default): icon slots and indents grow by it.
  static var iconGrowth: CGFloat { favicon - Metrics.faviconSize }  // text-size: the growth over the base
  /// The icon slot (25 at Default): grows with the favicon, keeping its 5 pt either side.
  static var iconSlot: CGFloat { Metrics.leftIconWidth + iconGrowth }
  /// A sub-page's indent (30 at Default): a slot and its padding, so its favicon sits under its parent's title.
  static var subIndent: CGFloat { Metrics.subTabIndent + iconGrowth }
  /// An SF Symbol of `base` points beside a row's title.
  static func symbol(_ base: CGFloat) -> CGFloat { DewType.icon(base) }
  /// The Workspace Settings popover's name field and icon (35 at Default).
  static var workspaceTitle: CGFloat { DewType.height(Metrics.workspaceTitleHeight) }  // text-size: the live field
  /// The workspace title's icon (18 at Default).
  static var workspaceTitleIcon: CGFloat { DewType.icon(Metrics.workspaceTitleIconSize) }
}

/// Folder rows (`PageFolder`): the pages only on an indented, tinted card. Everything sits on two icon lines: a folder's
/// icon where every page's icon is (the caret instead while hovered, as a page with sub-pages); its pages one subpage
/// indent right, on a tinted card that starts just before them, their favicons where a subpage's favicon is.
enum FolderMetrics {
  /// The pages' indent on a folder's card: a subpage's (`Metrics.subTabIndent`).
  static var indent: CGFloat { RowSize.subIndent }
  /// The card's room around the pills on it, the same on every side, as
  /// much as the pills' gap between each other: beside them, and above its first row and under its last (the rows' own
  /// 2 pt, plus `cardEdgePadding`). Its corners follow the pills' corners.
  static let cardInset: CGFloat = 4
  static let cardCornerRadius = Metrics.tabRowCornerRadius + cardInset
  static let cardEdgePadding = cardInset - (Metrics.tabRowPitch - Metrics.tabPillHeight) / 2  // text-size: the gap, fixed
  /// A divider's row: a page's pill, in the card's 40 pt rhythm less the pills' 4 pt gap (it was 32, squeezed against
  /// its box's top edge).
  static var dividerRowHeight: CGFloat { RowSize.pill }
}

extension SidebarRow.CardEdges {
  /// The card's room added above its first row (`FolderMetrics.cardEdgePadding`); none without its tint.
  var paddingTop: CGFloat { top && tinted ? FolderMetrics.cardEdgePadding : 0 }
  /// The card's room added under its last row.
  var paddingBottom: CGFloat { bottom && tinted ? FolderMetrics.cardEdgePadding : 0 }
}

/// The list's empty space (below the pages, the New Page row, a section's label): "New Page", "New Folder" (an empty
/// folder, which pages are then added to by hand).
@MainActor
enum SidebarEmptySpaceMenu {
  static func make(app: AppState) -> NSMenu? {
    guard let workspace = app.currentWorkspace else { return nil }
    let menu = NSMenu()
    menu.addItem(ClosureMenuAction.item(title: "New Page", symbol: "plus") { [weak app] in
      app?.actions.newPage(inSide: false)
    })
    menu.addItem(ClosureMenuAction.item(title: "New Folder", symbol: "folder.badge.plus") { [weak app, weak workspace] in
      guard let app, let workspace, let folder = app.actions.createFolder(in: workspace) else { return }
      app.sidebar.renamingFolderItemID = folder.id
      app.actions.hints.signal(.folderMade)
    })
    // In the Pinned section, above the hairline: the pages put in it are pinned (`PinnedSection`).
    if PinnedSection.isEnabled {
      menu.addItem(ClosureMenuAction.item(title: "New Pinned Folder", symbol: "dew.pin") { [weak app, weak workspace] in
        guard let app, let workspace, let folder = app.actions.createFolder(in: workspace, pinned: true) else { return }
        app.sidebar.renamingFolderItemID = folder.id
      })
    }
    return menu
  }
}

/// Heights of the list's label and drop-area rows (`TabListDividerView`, `EmptyTabsDropAreaView`), which the table lays
/// its rows out with.
enum TabListRowMetrics {
  /// A section's label row: the list's first one (under the workspace title) is shorter.
  static func dividerHeight(atTop: Bool) -> CGFloat { DewType.height(atTop ? 24.5 : 32.5) }

  static let emptyDropAreaVerticalInset: CGFloat = 5

  /// The Tidy and Clear hairline's own height (`WorkspaceActionsRow.height`).
  static var actionsHeight: CGFloat { DewType.height(22) }
  /// Under the hairline to the first row's pill, with that row's own room above its pill (`Sidebar.actionsToFirstPage`,
  /// 8 pt).
  static let actionsRoomBelow: CGFloat = 8 - (Metrics.tabRowPitch - Metrics.tabPillHeight) / 2  // text-size: the gap, fixed
  /// The hairline's row (`WorkspaceActionsRow.rowHeight`): as the list's first row it starts right under the title; under
  /// the Pinned section it keeps the same room above as below.
  static func actionsRowHeight(atTop: Bool) -> CGFloat { (atTop ? 0 : actionsRoomBelow) + actionsHeight + actionsRoomBelow }
  /// "Drop here to lock" (`PinDropAreaView.height`): one line in its outline, with the drop areas' room around it;
  /// explaining (the tour's sidebar step, `EmptyAreaCopy.pinned`), as tall as its words need.
  static func pinDropAreaHeight(width: CGFloat, explains: Bool = false) -> CGFloat {
    guard explains else { return DewType.height(40) + 2 * emptyDropAreaVerticalInset }
    let text = EmptyAreaCopy.pinned as NSString
    let h = text.boundingRect(with: NSSize(width: max(100, width - 36 - 17), height: 200), options: [.usesLineFragmentOrigin],
                              attributes: [.font: DewType.font(13, weight: .medium)]).height
    return ceil(h) + 24 + 2 * emptyDropAreaVerticalInset
  }

  /// Height of the quiet "Top of Main" / "Main here" strip beneath the in-place Pin box during a drag.
  static func mainDragStripHeight(atTop: Bool) -> CGFloat { DewType.height(atTop ? 20 : 24) }

  /// Height of the in-place "Drop here to pin" box during a drag so `pin + strip == actions + createPage` (0 pt shift),
  /// or `actionsRowHeight` alone when New Page is hidden.
  static func inPlacePinDropHeight(atTop: Bool, hasCreatePage: Bool) -> CGFloat {
    let actions = actionsRowHeight(atTop: atTop)
    guard hasCreatePage else { return actions }
    return max(DewType.height(34), actions + RowSize.pitch - mainDragStripHeight(atTop: atTop))
  }

  /// A section's "Drop a page here" area: its text's height at `width`, the icon's room when it shows one. Main's and
  /// Side's are one size, the taller text's: an empty Side section's area is the size of Main's (`SideSectionPlacement`),
  /// and at some widths one of the two lines wraps once more than the other. Quick's and the tour's texts size their own.
  @MainActor
  static func emptyDropAreaHeight(for section: TabListSection, width: CGFloat, icon: Bool = false, quick: Bool = false,
                                  quickKeys: String? = nil, explains: Bool = false) -> CGFloat {
    func textHeight(_ section: TabListSection) -> CGFloat {
      let text = EmptyAreaCopy.text(for: section, quick: quick, quickKeys: quickKeys, explains: explains) as NSString
      return text.boundingRect(with: NSSize(width: max(100, width - 36), height: 200), options: [.usesLineFragmentOrigin],
                               attributes: [.font: DewType.font(13, weight: .medium)]).height
    }
    let h = quick || explains ? textHeight(section) : TabListSection.allCases.map(textHeight).max() ?? textHeight(section)
    return ceil(h) + 36 + 2 * emptyDropAreaVerticalInset + (icon ? SideSectionPlacement.dropAreaIconRoom : 0)
  }
}
