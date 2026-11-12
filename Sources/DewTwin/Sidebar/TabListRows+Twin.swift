import AppKit
import DewCore

// The twin's side of TabListTable+SwiftUI.swift: the sidebar list's rows as AppKit views. The table, its controller and
// its drag and scroll logic are today's (TabListTable.swift). A row's content is a description the cell applies to the
// view it already has (a recycled cell keeps its row view, as today's keeps its hosting view): no view is built per
// configure.

/// What a row shows: the list hands it to a cell (`HostingCellView.set`) or a pinned copy (`RowHost.setFresh`).
struct RowContent {
  enum Kind {
    case page(BrowserTab, TabListSection, isSubTab: Bool, card: SidebarRow.CardEdges?)
    case folder(PageFolder, card: SidebarRow.CardEdges?)
    case sectionLabel(TabListSection, atTop: Bool)
    case createPage(TabListSection?)
    case divider(PageDivider, PageFolder, card: SidebarRow.CardEdges?)
    case emptyDropArea(TabListSection)
    case folderDropArea(PageFolder, card: SidebarRow.CardEdges)
    case notBuilt(String)
  }

  let app: AppState
  let kind: Kind

  /// Applies itself to `current` when it's the right kind, else makes a view.
  @MainActor func view(reusing current: NSView?) -> NSView {
    switch kind {
    case let .page(tab, section, isSubTab, card):
      if let card {
        if let carded = current as? TwinCardedTabRow {
          carded.row.show(tab, section: section, isSubTab: isSubTab)
          carded.show(card)
          return carded
        }
        return TwinCardedTabRow(app: app, row: TwinTabRow(app: app, tab: tab, section: section, isSubTab: isSubTab), edges: card)
      }
      if let row = current as? TwinTabRow {
        row.show(tab, section: section, isSubTab: isSubTab)
        return row
      }
      return TwinTabRow(app: app, tab: tab, section: section, isSubTab: isSubTab)
    case let .folder(folder, card):
      if let card {
        if let carded = current as? TwinCardedFolderRow {
          carded.row.show(folder)
          carded.show(card)
          return carded
        }
        return TwinCardedFolderRow(app: app, row: TwinFolderRow(app: app, folder: folder), edges: card)
      }
      if let row = current as? TwinFolderRow {
        row.show(folder)
        return row
      }
      return TwinFolderRow(app: app, folder: folder)
    case let .sectionLabel(section, atTop):
      if let label = current as? TwinSectionLabel {
        label.show(section, atTop: atTop)
        return label
      }
      return TwinSectionLabel(app: app, section: section, atTop: atTop)
    case .createPage(let section):
      if let row = current as? TwinCreatePageRow {
        row.show(section)
        return row
      }
      return TwinCreatePageRow(app: app, section: section)
    case let .divider(divider, folder, card):
      if let row = current as? TwinDividerRow {
        row.show(divider, folder: folder, card: card)
        return row
      }
      return TwinDividerRow(app: app, divider: divider, folder: folder, card: card)
    case .emptyDropArea(let section):
      if let area = current as? TwinEmptyDropArea {
        area.show(section)
        return area
      }
      return TwinEmptyDropArea(app: app, section: section)
    case let .folderDropArea(folder, card):
      if let area = current as? TwinFolderDropArea {
        area.show(folder, card: card)
        return area
      }
      return TwinFolderDropArea(app: app, folder: folder, card: card)
    case .notBuilt(let what):
      TwinStub.notBuilt(what)
      return current.flatMap { $0 is TwinTabRow || $0 is TwinCardedTabRow || $0 is TwinFolderRow || $0 is TwinSectionLabel || $0 is TwinCreatePageRow
        || $0 is TwinDividerRow || $0 is TwinCardedFolderRow || $0 is TwinEmptyDropArea || $0 is TwinFolderDropArea ? nil : $0 } ?? NSView()
    }
  }
}

/// The view a pinned row's copy is drawn in (`TabListContainerView.Part`).
final class RowHost: NSView {
  private var content: NSView?

  /// Before it's added: sized by the list, not by its content.
  func prepare() {}

  /// Shows `content` afresh (a copy never starts out hovered).
  func setFresh(_ row: RowContent) {
    content?.removeFromSuperview()
    let view = row.view(reusing: nil)
    view.frame = bounds
    view.autoresizingMask = [.width, .height]
    addSubview(view)
    content = view
  }
}

/// Reusable table cell holding a row's view.
final class HostingCellView: NSTableCellView {
  private var content: NSView?

  init(identifier: NSUserInterfaceItemIdentifier) {
    super.init(frame: .zero)
    self.identifier = identifier
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  func set(_ row: RowContent) {
    SidebarCellCounters.configures += 1
    let view = row.view(reusing: content)
    if view !== content {
      content?.removeFromSuperview()
      content = view
      addSubview(view)
    }
    view.frame = bounds
  }

  /// Counted as today's row host counts its passes, so the shell-perf trials read both the same.
  override func layout() {
    SidebarCellCounters.layouts += 1
    SidebarCellCounters.distinct?.insert(ObjectIdentifier(self))
    let t0 = CACurrentMediaTime()
    super.layout()
    content?.frame = bounds
    SidebarCellCounters.layoutMs += (CACurrentMediaTime() - t0) * 1000
    SwitchCost.add("layout.rows", ms: (CACurrentMediaTime() - t0) * 1000)
  }
}

extension TabListController {
  func makeCreatePageRow(_ section: TabListSection) -> RowContent {
    RowContent(app: app, kind: .createPage(section))
  }

  func makeSectionLabelRow(_ section: TabListSection, atTop: Bool) -> RowContent {
    RowContent(app: app, kind: .sectionLabel(section, atTop: atTop))
  }

  func makeRowContent(for row: SidebarRow, atTop: Bool) -> RowContent {
    switch row.kind {
    case .tab(let tab, let section):
      return RowContent(app: app, kind: .page(tab, section, isSubTab: tab.isSubTab, card: row.card))
    case .header(let section): return RowContent(app: app, kind: .sectionLabel(section, atTop: atTop))
    case .createPage(let section): return RowContent(app: app, kind: .createPage(section))
    case .emptyDropArea(let section): return RowContent(app: app, kind: .emptyDropArea(section))
    case .folder(let folder): return RowContent(app: app, kind: .folder(folder, card: row.card))
    case .divider(let divider, let folder): return RowContent(app: app, kind: .divider(divider, folder, card: row.card))
    case .folderDropArea(let folder): return RowContent(app: app, kind: .folderDropArea(folder, card: row.card ?? .init(top: true, bottom: true)))
    }
  }
}
