import AppKit
import DewCore
import UserNotifications

/// The pages a rule tweak says need the person ("when it says Changes requested, tell me"): a card at the top right, or a
/// notification when no card can show.
extension NeedsYou {
  static func pageNeedID(_ need: PageNeed) -> String { "pageRule.\(need.id.uuidString)" }

  /// A rule told of a page now. Weighed once: a card they saw doesn't notify them again as they leave Dew.
  func pageNeedsYou(_ need: PageNeed) {
    refresh()
    let id = Self.pageNeedID(need)
    guard let tab = need.tab, notifies(id) else { return }
    PageNeedNotification.post(id: id, title: Self.pageNews(need, tab), page: tab.titleForTabRow, tabID: tab.id) { [weak self] in
      self?.entries.contains { $0.id == id } == true
    }
  }

  /// "“Changes requested” on github.com": its card's title, and its notification's.
  static func pageNews(_ need: PageNeed, _ tab: BrowserTab) -> String {
    TweakWords.news(need.trigger, site: tab.url.map(PromptCopy.host) ?? "a page")
  }

  /// Its notification was clicked: the page, which ends its card.
  func goToPage(id: UUID) {
    guard let tab = services?.library.tab(withID: id) else { return }
    showPage(tab)
  }
}

/// A page's notification while Dew is behind another app.
@MainActor
enum PageNeedNotification {
  nonisolated static let key = "dewPageNeed"
  private static let prefix = "dew.page-need."
  /// Those up or on their way, by card.
  private static var posted: Set<String> = []

  /// Tests: what macOS says, without asking it.
  static var offForTesting: Bool?

  /// The person turned Dew's notifications off, or their banners, in System Settings.
  static func areOff() async -> Bool {
    if let offForTesting { return offForTesting }
    guard KeyRequestNotification.mayAskMacOS else { return false }
    let settings = await UNUserNotificationCenter.current().notificationSettings()
    return settings.authorizationStatus == .denied || (settings.authorizationStatus == .authorized && settings.alertStyle == .none)
  }

  /// Asks macOS once whether Dew may notify, as a tweak that would is kept: they're here to answer. Off, now or before: a
  /// message says so, with the way to turn them on.
  static func askMacOS(_ effects: any ActionEffects) {
    guard offForTesting != nil || KeyRequestNotification.mayAskMacOS else { return }
    Task {
      if offForTesting == nil { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
      guard await areOff() else { return }
      effects.present(toast: ActionToast(title: "Notifications are off for Dew", subtitle: "This tweak can only tell you while you're in Dew.",
                                         icon: "bell.slash.fill", sticky: true, actionTitle: "Open System Settings", action: {
        let id = Bundle.main.bundleIdentifier ?? ""
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") { NSWorkspace.shared.open(url) }
      }, id: "dew.page-need.off"))
    }
  }

  static func post(id: String, title: String, page: String, tabID: UUID, stillOpen: @escaping @MainActor () -> Bool) {
    guard Bundle.main.bundleIdentifier != nil else { return }
    posted.insert(id)
    AgentNotifications.shared.install()
    let mayAsk = KeyRequestNotification.mayAskMacOS
    Task {
      let center = UNUserNotificationCenter.current()
      let allowed: Bool
      if mayAsk {
        allowed = (try? await center.requestAuthorization(options: [.alert, .sound])) == true
      } else {
        let status = await center.notificationSettings().authorizationStatus
        allowed = status == .authorized || status == .provisional
      }
      guard allowed, stillOpen(), posted.contains(id) else { return }
      let content = UNMutableNotificationContent()
      content.title = title
      content.body = page
      content.sound = .default
      content.userInfo = [key: tabID.uuidString]
      try? await center.add(UNNotificationRequest(identifier: prefix + id, content: content, trigger: nil))
      // Seen while it went up: it comes down.
      if !posted.contains(id) { takeDown([id]) }
    }
  }

  static func remove(except open: Set<String>) {
    let gone = posted.subtracting(open)
    guard !gone.isEmpty else { return }
    posted.subtract(gone)
    takeDown(gone)
  }

  private static func takeDown(_ ids: Set<String>) {
    let center = UNUserNotificationCenter.current(), names = ids.map { prefix + $0 }
    center.removeDeliveredNotifications(withIdentifiers: names)
    center.removePendingNotificationRequests(withIdentifiers: names)
  }
}
