import Foundation

/// One row of the sidebar tab list (data source of the list view).
public struct SidebarRow: Identifiable, Equatable {
  public enum Kind: Equatable {
    /// Section divider ("Main", "Side").
    case header(TabListSection)
    /// A page row. `section` is where it is rendered (the dragged row may be projected into another section).
    case tab(BrowserTab, section: TabListSection)
    /// "New Page" / "New Side Page" button (also a drop target: append to the end). `nil` = empty workspace button.
    case createPage(TabListSection?)
    /// "Drop a page here …" area shown while dragging or when a section is empty.
    case emptyDropArea(TabListSection)
  }

  /// Cheap stable identity (no string building per rebuild). Tab rows are keyed by (tab id, section): moving
  /// between sections is a new identity, like the old `.id(EquatableTuple(tab.id, section))`.
  public struct RowID: Hashable, Sendable, CustomStringConvertible {
    public enum Kind: UInt8, Sendable { case header, tab, create, empty }
    public var kind: Kind
    public var tabID: UUID?
    public var section: TabListSection?
    public var description: String {
      switch kind {
      case .header: return "header.\(section?.rawValue ?? "")"
      case .tab: return "tab.\(tabID?.uuidString ?? "").\(section?.rawValue ?? "")"
      case .create: return "create.\(section?.rawValue ?? "empty")"
      case .empty: return "empty.\(section?.rawValue ?? "")"
      }
    }
  }

  public var kind: Kind
  public var id: RowID

  public init(kind: Kind) {
    self.kind = kind
    switch kind {
    case .header(let s): id = RowID(kind: .header, tabID: nil, section: s)
    case .tab(let t, let s): id = RowID(kind: .tab, tabID: t.id, section: s)
    case .createPage(let s): id = RowID(kind: .create, tabID: nil, section: s)
    case .emptyDropArea(let s): id = RowID(kind: .empty, tabID: nil, section: s)
    }
  }

  /// Readable identity for tests / logs ("header.main", "tab.<uuid>.side", "create.empty", "empty.side").
  public var debugID: String { id.description }

  public var tab: BrowserTab? { if case .tab(let t, _) = kind { return t } else { return nil } }

  public static func == (a: SidebarRow, b: SidebarRow) -> Bool { a.id == b.id }
}

/// Builds the visible rows for a workspace, applying the drag projection.
@MainActor
public enum SidebarRowsBuilder {
  /// Everything the rows depend on in the MODEL (the section lists with collapsed sub-pages removed). A drag never
  /// mutates the model, so the list keeps one `Base` for a whole drag and only re-projects it per move.
  public struct Base {
    public var primary: [BrowserTab] = []
    public var secondary: [BrowserTab] = []
    public var hasPrimaryTabs = false
    public var hasSecondaryTabs = false
  }

  public static func base(for workspace: Workspace) -> Base {
    var base = Base()
    func expanded(_ list: [BrowserTab]) -> [BrowserTab] { list.filter { $0.parent?.collapseChildren != true } }
    let primary = workspace.primaryTabs
    let secondary = workspace.secondaryTabs
    base.primary = expanded(primary)
    base.secondary = expanded(secondary)
    base.hasPrimaryTabs = !primary.isEmpty
    base.hasSecondaryTabs = !secondary.isEmpty
    return base
  }

  public static func rows(for workspace: Workspace, drag: TabDragSession?) -> [SidebarRow] {
    rows(from: base(for: workspace), drag: drag)
  }

  /// The rows of `base` with the drag projection applied (reads only the drag session).
  public static func rows(from base: Base, drag: TabDragSession?) -> [SidebarRow] {
    let dragging = drag != nil

    func project(_ list: [BrowserTab]) -> [BrowserTab] {
      guard let drag else { return list }
      var out: [BrowserTab] = []
      out.reserveCapacity(list.count + 1)
      let position = drag.draggedPosition
      for tab in list {
        let visible = !drag.isSelected(tab) || (position == nil && tab === drag.draggingTab)
        guard visible else { continue }
        if let pos = position, pos.tab === tab {
          if pos.above { out.append(drag.draggingTab); out.append(tab) } else { out.append(tab); out.append(drag.draggingTab) }
          continue
        }
        out.append(tab)
      }
      return out
    }

    var rows: [SidebarRow] = []

    let primary = project(base.primary)
    let secondary = project(base.secondary)

    if primary.isEmpty {
      rows.append(.init(kind: .createPage(nil)))
    }
    if (base.hasSecondaryTabs && base.hasPrimaryTabs) || dragging {
      rows.append(.init(kind: .header(.main)))
    }
    if primary.isEmpty && dragging { rows.append(.init(kind: .emptyDropArea(.main))) }
    rows += primary.map { .init(kind: .tab($0, section: .main)) }
    if !primary.isEmpty { rows.append(.init(kind: .createPage(.main))) }

    if !secondary.isEmpty || dragging {
      rows.append(.init(kind: .header(.side)))
      if secondary.isEmpty { rows.append(.init(kind: .emptyDropArea(.side))) }
      rows += secondary.map { .init(kind: .tab($0, section: .side)) }
      rows.append(.init(kind: .createPage(.side)))
    }
    return rows
  }
}
