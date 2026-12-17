#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import ApplicationServices

/// macOS's Login Items alert about this app (BTMNotificationAgent: "… can run in the background", for the dock tile's
/// plug-in), which a new build raises the first time it runs on a Mac. It's alert style, so it stays in the screen's top
/// right corner until someone closes it, and the pointer there goes to Notification Center, not to Dew: a foreground
/// test whose hover or click lands under it can't run (`WindowInput.coveredSpots`, `UISuites.otherWindowTakingPointer`).
/// Before each foreground test it's closed with its own Close, found in Notification Center's accessibility tree; only an
/// alert that names this app and its background item, never another notification. Anything else over the pointer's spot
/// still makes the test ENV.
@MainActor
enum E2ELoginItemsAlert {
  /// What a check found and how long it took.
  struct Check {
    /// What it did: closed the alert, found one it couldn't close, or ran out of time; nil when there was none (or no
    /// accessibility access).
    var note: String?
    var ms: Double
  }

  /// How long one look through Notification Center may take, and each element's own reply: AX's timeout is per element
  /// (`AXUIElementSetMessagingTimeout`), so a child it hands back waits AX's 6 s default unless it's set on it too.
  private static let lookLimit: TimeInterval = 1
  private static let elementLimit: TimeInterval = 0.5
  /// When the look running now must end.
  private static var deadline = Date.distantFuture
  private static var timedOut = false

  /// Closes the alert when one is showing.
  static func close() async -> Check {
    let start = Date()
    func done(_ note: String?) -> Check { Check(note: note, ms: Date().timeIntervalSince(start) * 1000) }
    guard AXIsProcessTrusted(),
          let center = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first
    else { return done(nil) }
    let root = AXUIElementCreateApplication(center.processIdentifier)
    guard let alert = look({ find(in: root) }) else {
      return done(timedOut ? "Login Items alert: Notification Center didn't answer within \(Int(lookLimit)) s, not closed" : nil)
    }
    guard let how = look({ pressClose(alert) }) else {
      return done("Login Items alert about this app: no Close (actions \(look { actions(alert) } ?? []))")
    }
    // Gone once Notification Center has taken it away: looked for again for at most 2 s, each look bounded as above.
    let end = Date().addingTimeInterval(2)
    while Date() < end, look({ find(in: root) }) != nil { try? await Task.sleep(nanoseconds: 50_000_000) }
    return done("closed macOS's Login Items alert about this app (\(how))")
  }

  /// One look through Notification Center, ended at `lookLimit` (what it hadn't read by then reads as nothing).
  private static func look<T>(_ body: () -> T?) -> T? {
    deadline = Date().addingTimeInterval(lookLimit)
    timedOut = false
    defer { deadline = .distantFuture }
    return body()
  }

  /// Whether `element` may still be asked, its own timeout set to what's left of the look (at most `elementLimit`).
  private static func ask(_ element: AXUIElement) -> Bool {
    let left = deadline.timeIntervalSinceNow
    guard left > 0.01 else { timedOut = true; return false }
    AXUIElementSetMessagingTimeout(element, Float(min(elementLimit, left)))
    return true
  }

  /// The names this app goes by in the alert's text.
  private static let names: [String] = {
    let info = Bundle.main.infoDictionary ?? [:]
    let all = [NSRunningApplication.current.localizedName, info["CFBundleDisplayName"] as? String, info["CFBundleName"] as? String]
    return Array(Set(all.compactMap { $0 }.filter { !$0.isEmpty }))
  }()

  private static func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
    guard ask(element) else { return nil }
    var value: AnyObject?
    AXUIElementCopyAttributeValue(element, name as CFString, &value)
    return value
  }

  private static func label(_ element: AXUIElement) -> String {
    [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap { attribute(element, $0) as? String }
      .joined(separator: " ")
  }

  /// A notification's text, its own and its static texts'.
  private static func text(_ element: AXUIElement, depth: Int = 0) -> String {
    let own = label(element)
    guard depth < 4 else { return own }
    let children = (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    return ([own] + children.map { text($0, depth: depth + 1) }).filter { !$0.isEmpty }.joined(separator: " ")
  }

  /// The alert, under Notification Center's application element: not in its menu bar, which lists every app's recent
  /// items.
  private static func find(in center: AXUIElement) -> AXUIElement? {
    for child in (attribute(center, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    where (attribute(child, kAXRoleAttribute) as? String) != kAXMenuBarRole {
      if let alert = find(child, depth: 1) { return alert }
    }
    return nil
  }

  /// The alert: a notification (a group with actions) whose text names this app and its background item.
  private static func find(_ element: AXUIElement, depth: Int) -> AXUIElement? {
    if (attribute(element, kAXRoleAttribute) as? String) == kAXGroupRole, !actions(element).isEmpty {
      let words = text(element)
      let lower = words.lowercased()
      if names.contains(where: { words.contains($0) }), lower.contains("login item") || lower.contains("background") {
        return element
      }
    }
    guard depth < 14 else { return nil }
    for child in (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
      if let found = find(child, depth: depth + 1) { return found }
    }
    return nil
  }

  private static func actions(_ element: AXUIElement) -> [String] {
    guard ask(element) else { return [] }
    var names: CFArray?
    guard AXUIElementCopyActionNames(element, &names) == .success else { return [] }
    return names as? [String] ?? []
  }

  /// Its Close: the notification's own Close action, else a Close button in it. Never AXPress on the notification
  /// itself, which opens Login Items settings.
  private static func pressClose(_ alert: AXUIElement) -> String? {
    for name in actions(alert) {
      guard ask(alert) else { return nil }
      var description: CFString?
      AXUIElementCopyActionDescription(alert, name as CFString, &description)
      let said = (description as String?) ?? name
      if isClose(said) || name.contains("Name:Close"), AXUIElementPerformAction(alert, name as CFString) == .success {
        return "action \(said)"
      }
    }
    for child in (attribute(alert, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    where (attribute(child, kAXRoleAttribute) as? String) == kAXButtonRole && isClose(label(child)) {
      guard ask(child) else { return nil }
      if AXUIElementPerformAction(child, kAXPressAction as CFString) == .success { return "button \(label(child))" }
    }
    return nil
  }

  private static func isClose(_ text: String) -> Bool {
    text.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare("Close") == .orderedSame
  }
}
