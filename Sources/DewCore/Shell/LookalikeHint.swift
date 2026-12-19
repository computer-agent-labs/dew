import Foundation

/// Dew's hint for a page whose site only looks like a well-known one (`BrowserState.safetyTip`, where the engine would
/// show its safety tip): a sticky toast for that page, "Did you mean google.com?", with Open google.com (the engine's
/// leave: the real site replaces the page) and its ✕ (the engine's dismiss: no hint for that site until Dew quits). Its
/// host (a pane, a mini-window, a Peek, a pop-up) makes one per page it shows and `end()`s it when the page goes; it
/// shows while that page is shown in the window in use (`update`'s `shown`), and comes back when it is again, until the
/// page leaves the site or the hint is answered.
@MainActor
public final class LookalikeHint {
  private let toasts: ToastCenter
  /// The toast's id: one per page.
  public let id: Toast.ID
  private let answer: @MainActor (_ leave: Bool) -> Void
  /// The tip the toast is up for.
  private var posted: SafetyTip?
  /// The tip last answered here: not shown again while the engine's word that it's gone is on its way.
  private var answered: SafetyTip?

  /// - Parameter answer: the engine's answer for the page (`BrowserHandle.answerSafetyTip`): `true` leaves for the
  ///   suggested site.
  public init(toasts: ToastCenter, id: Toast.ID, answer: @escaping @MainActor (_ leave: Bool) -> Void) {
    self.toasts = toasts
    self.id = id
    self.answer = answer
  }

  /// The page's tip now (nil: none), whether the page shows in the window in use, and whether it's a Side Page (its
  /// toast takes the second accent, as other Side Page toasts do).
  public func update(_ tip: SafetyTip?, shown: Bool, sidePage: Bool = false) {
    if Self.key(tip) != Self.key(answered) { answered = nil }
    let wanted = shown && answered == nil ? tip : nil
    // The same site and suggestion: the same hint (the page's address moving within the site keeps it up).
    guard Self.key(wanted) != Self.key(posted) else { return }
    if posted != nil { toasts.dismiss(id: id) }
    posted = nil
    guard let wanted else { return }
    posted = wanted
    toasts.post(Toast(id: id, title: Self.title(wanted), text: Self.text(wanted), icon: "hand.raised.fill",
                      iconColorRole: sidePage ? .accentAlt : .accent, sticky: true, showsDismissButton: true,
                      action: Toast.Action(title: Self.actionTitle(wanted)) { [weak self] in self?.respond(wanted, leave: true) },
                      onDismiss: { [weak self] in self?.respond(wanted, leave: false) }))
  }

  /// The page no longer shows here: its toast goes, and the tip stays the page's.
  public func end() {
    if posted != nil { toasts.dismiss(id: id) }
    posted = nil
  }

  private func respond(_ tip: SafetyTip, leave: Bool) {
    guard Self.key(posted) == Self.key(tip) else { return }
    posted = nil
    answered = tip
    answer(leave)
  }

  private struct Key: Equatable { var host: String?; var suggested: URL }
  private static func key(_ tip: SafetyTip?) -> Key? { tip.map { Key(host: $0.url.host(), suggested: $0.suggestedURL) } }

  // MARK: Words

  /// A site's name as the hint says it: its host, without a leading "www.".
  public static func siteName(_ url: URL) -> String {
    let host = url.host() ?? url.absoluteString
    return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
  }

  public static func title(_ tip: SafetyTip) -> String { "Did you mean \(siteName(tip.suggestedURL))?" }
  public static func text(_ tip: SafetyTip) -> String {
    "You're on \(siteName(tip.url)), a different site with a similar name."
  }
  public static func actionTitle(_ tip: SafetyTip) -> String { "Open \(siteName(tip.suggestedURL))" }

  /// The line page reads (`dew text`, `dew snapshot`, `dew html`, `dew elements`) start with while the hint shows.
  public static func agentNote(_ tip: SafetyTip) -> String {
    let site = siteName(tip.suggestedURL)
    return "Note: \(siteName(tip.url)) has a name like \(site); dew navigate \(tip.suggestedURL.absoluteString) opens \(site)"
  }
}
