import Foundation

/// "Keep loaded" (`BrowserTab.keepLoaded`): a page Dew's automatic passes don't free (`SuspensionPolicy.KeepReason`), set
/// on purpose from the page's menu or the command bar, after a warning each time.
public extension BrowserActions {
  /// The warning's words (`setKeepLoaded`).
  enum KeepLoadedCopy {
    public static let title = "Keep this page loaded?"
    public static let message = "It stays ready in the background and keeps using memory and battery. If your Mac runs very "
      + "low on memory, Dew still unloads it."
    public static let icon = "infinity"
    public static let confirm = "Keep loaded"
    public static let cancel = "Cancel"
  }

  /// Where "Keep loaded" is offered: a web page in a workspace. Not a Favorite (never freed anyway), a New Page or one of
  /// Dew's own pages (nothing of the web to keep), nor the tour's practice pages.
  static func canKeepLoaded(_ tab: BrowserTab) -> Bool {
    !tab.isFavorite && tab.workspace != nil && !tab.liveState.pendingDeletion && !tab.isNativePage && !tab.liveState.isDewsOwn
      && !tab.isPlaygroundPractice
  }

  /// The person's alone, both ways (`AgentInput`): an agent's click, key or `dew run` neither opens the warning nor takes
  /// the mark off.
  static let agentRefusal = "Only the person keeps a page loaded, or lets it unload: tell them it's in the page's menu."

  /// Off: at once. On: only once the person has read what it costs and said "Keep loaded" in Dew (every time, and never
  /// from an agent: a page that never unloads is a choice about this Mac's memory). The answer is checked again: the
  /// page may have closed or become a Favorite while the warning showed. An unloaded page only takes the mark; it loads
  /// when it's next shown.
  func setKeepLoaded(_ on: Bool, for tab: BrowserTab) {
    guard !AgentInput.refuse(Self.agentRefusal) else { return }
    guard on else {
      tab.keepLoaded = false
      return
    }
    guard !tab.keepLoaded, Self.canKeepLoaded(tab) else { return }
    fx.present(confirmation: .init(
      title: KeepLoadedCopy.title, message: KeepLoadedCopy.message, icon: KeepLoadedCopy.icon,
      buttons: [
        .init(title: KeepLoadedCopy.confirm, style: .main) { [weak self, weak tab] in
          // An agent's click or Return leaves the warning open, unanswered.
          guard !AgentInput.refuse(Self.agentRefusal) else { return }
          if let tab, Self.canKeepLoaded(tab) { tab.keepLoaded = true }
          self?.fx.dismissModal()
        },
        .init(title: KeepLoadedCopy.cancel, style: .cancel) { [weak self] in self?.fx.dismissModal() },
      ],
      personOnly: true, buttonsShareRow: true))
  }
}
