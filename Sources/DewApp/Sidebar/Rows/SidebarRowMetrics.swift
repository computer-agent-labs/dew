import AppKit
import DewCore

// The sidebar rows' metrics and the list's empty-space menu.

/// Folder rows (`PageFolder`): the pages only on an indented, tinted card, their favicons aligned with the folder
/// icon. Everything sits on two icon lines: a folder's caret where every page's icon
/// is, its icon one subpage indent right, where a subpage's favicon is; its pages indented that much, on a tinted card
/// that starts just before them, so their favicons line up with the folder's icon.
enum FolderMetrics {
  /// The pages' indent on a folder's card: a subpage's (`Metrics.subTabIndent`).
  static let indent = Metrics.subTabIndent
  /// The card's room around the pills on it, the same on every side, as
  /// much as the pills' gap between each other: beside them, and above its first row and under its last (the rows' own
  /// 2 pt, plus `cardEdgePadding`). Its corners follow the pills' corners.
  static let cardInset: CGFloat = 4
  static let cardCornerRadius = Metrics.tabRowCornerRadius + cardInset
  static let cardEdgePadding = cardInset - (Metrics.tabRowPitch - Metrics.tabPillHeight) / 2
  /// A divider's row: a page's pill, in the card's 40 pt rhythm less the pills' 4 pt gap (it was 32, squeezed against
  /// its box's top edge).
  static let dividerRowHeight: CGFloat = 36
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
    // In the Locked section, above the hairline: the pages put in it are locked (`LockedSection`).
    if LockedSection.isEnabled {
      menu.addItem(ClosureMenuAction.item(title: "New Pinned Folder", symbol: "dew.pin") { [weak app, weak workspace] in
        guard let app, let workspace, let folder = app.actions.createFolder(in: workspace, locked: true) else { return }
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
  static func dividerHeight(atTop: Bool) -> CGFloat { atTop ? 24.5 : 32.5 }

  static let emptyDropAreaVerticalInset: CGFloat = 5

  /// The Tidy and Clear hairline's own height (`WorkspaceActionsRow.height`).
  static let actionsHeight: CGFloat = 22
  /// Under the hairline to the first row's pill, with that row's own room above its pill (`Sidebar.actionsToFirstPage`,
  /// 8 pt).
  static let actionsRoomBelow: CGFloat = 8 - (Metrics.tabRowPitch - Metrics.tabPillHeight) / 2
  /// The hairline's row (`WorkspaceActionsRow.rowHeight`): as the list's first row it starts right under the title; under
  /// the Locked section it keeps the same room above as below.
  static func actionsRowHeight(atTop: Bool) -> CGFloat { (atTop ? 0 : actionsRoomBelow) + actionsHeight + actionsRoomBelow }
  /// The Side section's line over its locked pages (`SideLockLine.rowHeight`).
  static var sideLockLineHeight: CGFloat { actionsRowHeight(atTop: false) }
  /// "Drop here to lock" (`LockDropAreaView.height`): one line in its outline, with the drop areas' room around it;
  /// explaining (the tour's sidebar step, `EmptyAreaCopy.locked`), as tall as its words need.
  static func lockDropAreaHeight(width: CGFloat, explains: Bool = false) -> CGFloat {
    guard explains else { return 40 + 2 * emptyDropAreaVerticalInset }
    let text = EmptyAreaCopy.locked as NSString
    let h = text.boundingRect(with: NSSize(width: max(100, width - 36 - 17), height: 200), options: [.usesLineFragmentOrigin],
                              attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)]).height
    return ceil(h) + 24 + 2 * emptyDropAreaVerticalInset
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
                               attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)]).height
    }
    let h = quick || explains ? textHeight(section) : TabListSection.allCases.map(textHeight).max() ?? textHeight(section)
    return ceil(h) + 36 + 2 * emptyDropAreaVerticalInset + (icon ? SideSectionPlacement.dropAreaIconRoom : 0)
  }
}
