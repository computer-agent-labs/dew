import AppKit
import DewCore

/// WebKit routing's bar (`ProtectedVideoBarOverlay`, without a view): while its page shows here, the page's
/// `ProtectedVideoBar` is Dew's glass toast, as a slow page's is. "This video can't play in Dew" ("This video didn't
/// play" while another engine is there to try) with two buttons at
/// most, on one row: Report once both engines failed (Dew's report form, with the site and what failed in each engine
/// written in), else Try in WebKit or Try in Chromium as the funnel offers (`ProtectedVideoBar.firstButton`), then Open
/// in <the Mac's default browser, or Safari> (`WebKitRouting.outsideBrowser()`). Each bar its own toast; its buttons act
/// only while that bar is up. The pane and the mini-window make one per page shown and
/// `end()` it when the page stops showing there: its toast goes with it.
@MainActor
final class ProtectedVideoBarHost {
  private let app: AppState
  let tab: BrowserTab
  private var postedSerial: Int?
  private var observation: StateObservation?

  /// Each bar its own toast: a click on an older bar's toast never reaches a newer bar's actions.
  static func toastID(_ tab: UUID, serial: Int) -> String { "protectedVideo.\(tab.uuidString).\(serial)" }
  private var postedID: String? { postedSerial.map { Self.toastID(tab.id, serial: $0) } }

  // The bar's words, read by the E2E as `ProtectedVideoBarOverlay`'s statics.
  static let title = "This video can't play in Dew"
  static let text = "Its protection doesn't work here."
  /// A failed video with another engine to try: the engine that failed, the other one on the button.
  static let triedTitle = "This video didn't play"
  static func triedText(failedIn engine: PageEngine) -> String {
    "Its protection doesn't work in \(engine == .webkit ? "WebKit" : "Chromium")."
  }
  static let stalledTitle = "This video isn't playing"
  static let stalledText = "Its license hasn't come."
  static let bothFailedText = "It didn't play in Chromium or WebKit."
  static let report = "Report"
  static let tryWebKit = "Try in WebKit"
  static let tryChromium = "Try in Chromium"
  static func open(_ browser: ProtectedVideoBrowser) -> String { "Open in \(browser.name)" }
  static let routingOffTitle = "This page is still in WebKit"
  static let routingOffText = "Reloading it would lose what you typed or sent here."

  init(app: AppState, tab: BrowserTab) {
    self.app = app
    self.tab = tab
    // `.onChange(of: protectedVideoBar, initial: true)`.
    observation = StateObservation(value: { [weak tab] in tab?.liveState.protectedVideoBar }, changed: { [weak self] _ in
      guard let self else { return }
      self.sync(self.tab.liveState.protectedVideoBar)
    })
    // Its first look on the next turn: the pane makes it in its layout pass, where no toast is posted.
    RunLoop.main.perform { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.observation != nil else { return }
        self.sync(self.tab.liveState.protectedVideoBar)
      }
    }
  }

  /// The page no longer shows here: its toast goes.
  func end() {
    observation?.cancel()
    observation = nil
    if let postedID { app.toasts.dismiss(id: postedID) }
    postedSerial = nil
  }

  private func sync(_ bar: ProtectedVideoBar?) {
    guard let bar else {
      if let postedID { app.toasts.dismiss(id: postedID); postedSerial = nil }
      return
    }
    guard postedSerial != bar.serial else { return }
    let routing = app.runtime.webKitRouting
    let tab = self.tab, serial = bar.serial
    // Only while this bar is up: a later document's (or none) makes its buttons do nothing.
    func act(_ run: @escaping @MainActor @Sendable () -> Void) -> @MainActor @Sendable () -> Void {
      { if tab.liveState.protectedVideoBar?.serial == serial { run() } }
    }
    let title: String, text: String
    switch (bar.reason, bar.firstButton) {
    case (.failed, .tryIn(let other)?): (title, text) = (Self.triedTitle, Self.triedText(failedIn: other == .webkit ? .chromium : .webkit))
    case (.failed, _): (title, text) = (Self.title, Self.text)
    case (.stalled, _): (title, text) = (Self.stalledTitle, Self.stalledText)
    case (.routingOff, _): (title, text) = (Self.routingOffTitle, Self.routingOffText)
    case (.bothFailed, _): (title, text) = (Self.title, Self.bothFailedText)
    }
    let outside = bar.outsideBrowser
    let open = Toast.Action(title: Self.open(outside), perform: act { _ = routing.openOutside(tab, bundleID: outside.bundleID) })
    let first: Toast.Action?
    switch bar.firstButton {
    case .report?:
      let app = self.app, words = bar.reportText
      first = Toast.Action(title: Self.report, plain: true, perform: act {
        app.commandSystem?.env.modals.present(.report(ReportRequest(kind: .problem, text: words)))
      })
    case .tryIn(let engine)?:
      first = Toast.Action(title: engine == .webkit ? Self.tryWebKit : Self.tryChromium, plain: true, perform: act { routing.tryIn(tab, engine) })
    case nil:
      first = nil
    }
    // Two at most: the first, then Open in (its own, the toast's quieter second); Open in alone without one.
    let toast = Toast(id: Self.toastID(tab.id, serial: serial), title: title, text: text, icon: "play.slash", iconColorRole: .failure, sticky: true,
                      showsDismissButton: true, action: first ?? open, secondaryAction: first == nil ? nil : open)
    if let postedID { app.toasts.dismiss(id: postedID) }
    app.toasts.post(toast)
    postedSerial = bar.serial
  }
}
