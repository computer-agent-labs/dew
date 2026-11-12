import AppKit
import DewCore

// The twin's side of TabListTable+SwiftUI.swift: the sidebar list's rows as AppKit views. The table, its controller and
// its drag and scroll logic are today's (TabListTable.swift). Native rows are an M1 surface; until they're
// built, a row is an empty view (`TwinStub`).

/// A row's view as the list makes it.
typealias RowContent = NSView

/// The view a pinned row's copy is drawn in (`TabListContainerView.Part`).
final class RowHost: NSView {
  /// Before it's added: sized by the list, not by its content.
  func prepare() {}

  /// Shows `content` afresh (a copy never starts out hovered).
  func setFresh(_ content: RowContent) {
    subviews.forEach { $0.removeFromSuperview() }
    content.frame = bounds
    content.autoresizingMask = [.width, .height]
    addSubview(content)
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

  func set(_ view: RowContent) {
    SidebarCellCounters.configures += 1
    content?.removeFromSuperview()
    content = view
    view.frame = bounds
    addSubview(view)
  }

  override func layout() {
    super.layout()
    content?.frame = bounds
  }
}

extension TabListController {
  func makeCreatePageRow(_ section: TabListSection) -> RowContent {
    TwinStub.notBuilt("sidebar New Page row")
    return NSView()
  }

  func makeSectionLabelRow(_ section: TabListSection, atTop: Bool) -> RowContent {
    TwinStub.notBuilt("sidebar section label")
    return NSView()
  }

  func makeRowContent(for row: SidebarRow, atTop: Bool) -> RowContent {
    TwinStub.notBuilt("sidebar rows")
    return NSView()
  }
}
