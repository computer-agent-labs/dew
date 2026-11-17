import Foundation

/// Shelves: Save page (⌘S, page first; `b` as a single key), Save side page, Show shelves,
/// Search bookmarks.
extension Commands {
  static var shelves: [CommandDefinition] {
    [
      CommandDefinition(.savePage, row: { env in
        CommandRow(title: "Save page", subtitle: pageSubtitle(env, secondary: false), icon: .symbol("tray.and.arrow.down.fill"),
                   disabled: !canSave(env, .miniWindowAndPrimaryTab), category: .shelves,
                   keywords: "bookmark read later shelf star favorite keep", priority: .high)
      }) { inv in save(inv, .miniWindowAndPrimaryTab) },

      CommandDefinition(.saveSidePage, row: { env in
        CommandRow(title: "Save side page", subtitle: pageSubtitle(env, secondary: true), icon: .symbol("tray.and.arrow.down.fill"),
                   disabled: !canSave(env, .secondaryTab), shiftOption: true, category: .shelves,
                   keywords: "bookmark read later shelf star favorite keep", priority: .medium)
      }) { inv in save(inv, .secondaryTab) },

      CommandDefinition(.showShelves, row: { _ in
        CommandRow(title: "Show shelves", icon: .symbol("books.vertical.fill"), category: .shelves,
                   keywords: "bookmarks library favorites unsorted read later", priority: .medium)
      }) { inv in inv.modals.present(.shelves, keyboardShortcut: inv.keyboardShortcut) },

      // ★ in Lazy Search (also `*` there, to pick a shelf or folder).
      CommandDefinition(.searchShelves, row: { _ in
        CommandRow(title: "Search bookmarks", icon: .symbol("star.fill"), category: .shelves,
                   keywords: "shelves find star unsorted read later", priority: .medium)
      }) { inv in inv.modals.present(.lazySearch(LazySearchRequest(filter: .bookmarks(scopeID: nil, path: nil))), keyboardShortcut: inv.keyboardShortcut) },
    ]
  }

  /// The page a Save command keeps, with its address and title; nil when there's none Shelves can keep (`ShelfItem.canSave`).
  @MainActor
  /// `named`: the page a run names (`CommandInvocation.target`), in place of the window's.
  static func savablePage(_ context: any CommandContext, _ target: CommandTarget, named: UUID? = nil) -> (url: URL, title: String)? {
    let windowID: UUID? = switch target {
    case .activeTab: context.activeTabID
    case .miniWindowAndPrimaryTab: context.miniWindowOrPrimaryTabID
    case .primaryTab: context.primaryTabID
    case .secondaryTab: context.secondaryTabID
    }
    guard let id = named ?? windowID, let tab = context.tab(id), let url = tab.url, ShelfItem.canSave(url) else { return nil }
    return (url, tab.overriddenTitle ?? tab.title)
  }

  @MainActor
  private static func canSave(_ env: CommandEnvironment, _ target: CommandTarget) -> Bool {
    env.context.shelfLibrary != nil && savablePage(env.context, target) != nil
  }

  /// The first press keeps the page at the top of Unsorted; on a page already on Shelves it opens the shelf picker.
  @MainActor
  private static func save(_ inv: CommandInvocation, _ target: CommandTarget) {
    let named: UUID? = if case .page(let id)? = inv.target { id } else { nil }
    guard let library = inv.context.shelfLibrary, let page = savablePage(inv.context, target, named: named) else { return }
    if library.isShelved(page.url) {
      inv.modals.present(.shelfPicker(ShelfPickerRequest(url: page.url, title: page.title)), keyboardShortcut: inv.keyboardShortcut)
      return
    }
    library.saveToUnsorted(url: page.url, title: page.title)
    let command: CommandID = if case .secondaryTab = target { .saveSidePage } else { .savePage }
    let again = inv.env.shortcuts.commandKeyShortcut(for: command).map(inv.env.shortcuts.keycap)
    inv.context.showToast(ToastRequest(id: "shelves.saved", title: "Saved to Unsorted", icon: "tray.and.arrow.down.fill",
                                       shortcut: again, shortcutText: again == nil ? nil : "Pick a shelf"))
  }
}

extension ShortcutStore {
  /// The keys Shelves names for saving: a ⌘ one when the command has one (⌘S works with single keys off, and on any
  /// page that doesn't keep ⌘S), else its hint.
  public func commandKeyShortcut(for command: CommandID) -> Shortcut? {
    shortcuts(for: command).first { $0.modifiers.contains(.command) && !isDisabled($0) } ?? hintShortcut(for: command)
  }
}

extension ShelfItem {
  /// Pages Shelves keeps: web pages (not Dew's own, not a blank page).
  public static func canSave(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased() else { return false }
    return (scheme == "https" || scheme == "http") && url.host?.isEmpty == false
  }
}
