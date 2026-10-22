import Foundation

/// A link's items in a page's context menu (these three). The engine leaves out Chrome's own "Open link in new tab /
/// window…" (`kRemovedMenuIds`), so without them a link could only be opened by a click. Shown under Dew Agent's items:
/// the key sorts after `dewAgent.chat`.
extension TabRuntime {
  static let linkContextMenuKey = "links"

  enum LinkMenuItem: String, CaseIterable {
    case subpage = "link.subpage"
    case splitScreen = "link.splitScreen"
    case separatePage = "link.separatePage"

    var title: String {
      switch self {
      case .subpage: return "Open Link as Subpage"
      case .splitScreen: return "Open Link in Split Screen"
      case .separatePage: return "Open Link in Separate Page"
      }
    }
  }

  /// Links a page can open in a page of its own: not mail, phone or `javascript:` ones (Chrome's "Open link in new tab"
  /// is disabled on those too).
  static func opensAsPage(_ url: URL?) -> Bool {
    ["http", "https", "file"].contains(url?.scheme?.lowercased() ?? "")
  }

  func installLinkContextMenu() {
    contextMenuProviders[Self.linkContextMenuKey] = PageContextMenuProvider(
      items: { _, context in
        guard TabRuntime.opensAsPage(context.linkURL) else { return [] }
        return LinkMenuItem.allCases.map { ContextMenuAction(id: $0.rawValue, title: $0.title) }
      },
      perform: { [weak self] id, tab, context in
        guard let self, let item = LinkMenuItem(rawValue: id), let url = context.linkURL else { return }
        self.openLink(url, from: tab, as: item)
      })
  }

  /// Opens a link as a subpage, in the split screen or as a page, in the workspace `source`'s links open in
  /// (`destination(forPagesOf:)`: an applet's as top-level pages of its links' workspace). Only a split screen opened
  /// from a main page is switched to.
  func openLink(_ url: URL, from source: BrowserTab, as item: LinkMenuItem) {
    guard let workspace = destination(forPagesOf: source) else { return }
    // `source` as the new page's parent or neighbour: only a page of that workspace.
    let page = source.workspace === workspace && !source.isApplet ? source : nil
    let fromSide = page?.displayInSideView ?? false
    let tab: BrowserTab?
    switch item {
    case .subpage:
      // A child of the page, in its pane, in the background (as a ⌘-click).
      tab = actions.createTab(in: workspace, url: url, displayInSideView: fromSide, parent: page)
    case .splitScreen:
      // A side page; from a side page it stays in the background.
      tab = actions.createTab(in: workspace, url: url, switchToTab: !fromSide, displayInSideView: true)
    case .separatePage:
      // A main page, below this one when it's a main page too, in the background.
      tab = actions.createTab(in: workspace, url: url, belowTab: fromSide ? nil : page)
    }
    if let tab { didOpenPage(tab, from: source, foreground: item == .splitScreen && !fromSide) }
  }
}
