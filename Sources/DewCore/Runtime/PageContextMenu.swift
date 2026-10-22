import Foundation

/// Items a feature adds to a page's context menu (the engine's `BrowserHandleDelegate.browser(_:contextMenuActionsFor:)`
/// hook, forwarded by `TabRuntime`). Items are shown at the top of the menu, providers in key order with a separator
/// between them. `items` must give the same list for the same context: the engine asks again when an item is picked and
/// maps it by position.
public struct PageContextMenuProvider {
  public var items: @MainActor (BrowserTab, ContextMenuContext) -> [ContextMenuAction]
  public var perform: @MainActor (_ id: String, BrowserTab, ContextMenuContext) -> Void

  public init(items: @escaping @MainActor (BrowserTab, ContextMenuContext) -> [ContextMenuAction],
              perform: @escaping @MainActor (_ id: String, BrowserTab, ContextMenuContext) -> Void) {
    self.items = items
    self.perform = perform
  }
}

extension TabRuntime {
  /// Every provider's items for a right-click in `tab`, a separator between providers.
  public func contextMenuActions(for tab: BrowserTab, context: ContextMenuContext) -> [ContextMenuAction] {
    let groups = contextMenuProviders.keys.sorted().compactMap { contextMenuProviders[$0]?.items(tab, context) }.filter { !$0.isEmpty }
    return Array(groups.joined(separator: [ContextMenuAction.separator]))
  }

  /// Runs the picked item's provider.
  public func performContextMenuAction(_ id: String, tab: BrowserTab, context: ContextMenuContext) {
    for key in contextMenuProviders.keys.sorted() {
      guard let provider = contextMenuProviders[key], provider.items(tab, context).contains(where: { $0.id == id }) else { continue }
      provider.perform(id, tab, context)
      return
    }
  }
}
