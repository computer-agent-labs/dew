import AppKit
import DewCore
import SwiftUI

/// WebKit routing's bar (`ProtectedVideoBar`, the funnel's last step: protected video failed in Chromium, or in a WebKit
/// page that stays): Dew's glass toast, as a slow page's (`SlowPageOverlay`), so nothing new is drawn. "This video can't
/// play in Dew" with Open in Safari, Open in <another browser that plays protected video> (when one is installed:
/// `WebKitRouting.otherBrowser()`), and Try in WebKit or Load in Chromium as the funnel offers, on a row of its own. Up
/// while its page shows here; gone when the page goes to another site, switches engine, or another page shows.
/// Self-contained: the pane and the mini-window only place it.
struct ProtectedVideoBarOverlay: View {
  let tab: BrowserTab
  @Environment(AppState.self) private var app
  @State private var postedSerial: Int?

  /// Each bar its own toast: a click on an older bar's toast never reaches a newer bar's actions.
  static func toastID(_ tab: UUID, serial: Int) -> String { "protectedVideo.\(tab.uuidString).\(serial)" }
  private var postedID: String? { postedSerial.map { Self.toastID(tab.id, serial: $0) } }

  var body: some View {
    Color.clear
      .allowsHitTesting(false)
      .onChange(of: tab.liveState.protectedVideoBar, initial: true) { _, bar in sync(bar) }
      .onDisappear { if let postedID { app.toasts.dismiss(id: postedID); postedSerial = nil } }
  }

  static let title = "This video can't play in Dew"
  static let text = "Its protection doesn't work here. Open it in another browser."
  /// A stall: no key came and no error said why (a Chromium page, or a WebKit page that stays: typed input, a sign-in,
  /// a form post's document). The text names the engine button only when the bar has it.
  static let stalledTitle = "This video isn't playing"
  static func stalledText(_ offer: ProtectedVideoFunnel.BarOffer) -> String {
    let other = offer.tryChromium ? "Load it in Chromium, or open" : offer.tryWebKit ? "Try it in WebKit, or open" : "Open"
    return "Its licence hasn't come. \(other) it in another browser."
  }
  /// The switch went off while this WebKit page held something a reload would lose.
  static let routingOffTitle = "This page is still in WebKit"
  static let routingOffText = "Loading it in Chromium would lose what you typed or sent here."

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
    switch bar.reason {
    case .failed: (title, text) = (Self.title, Self.text)
    case .stalled: (title, text) = (Self.stalledTitle, Self.stalledText(bar.offer))
    case .routingOff: (title, text) = (Self.routingOffTitle, Self.routingOffText)
    }
    var toast = Toast(id: Self.toastID(tab.id, serial: serial), title: title, text: text, icon: "play.slash", iconColorRole: .failure, sticky: true,
                      showsDismissButton: true,
                      action: Toast.Action(title: "Open in Safari", perform: act { _ = routing.openOutside(tab, bundleID: WebKitRouting.safariBundleID) }),
                      secondaryAction: bar.otherBrowser.map { other in
                        Toast.Action(title: "Open in \(other.name)", plain: true, perform: act { _ = routing.openOutside(tab, bundleID: other.bundleID) })
                      })
    if bar.offer.tryWebKit { toast.moreActions.append(Toast.Action(title: "Try in WebKit", plain: true, perform: act { routing.tryIn(tab, .webkit) })) }
    if bar.offer.tryChromium {
      toast.moreActions.append(Toast.Action(title: "Load in Chromium", plain: true, perform: act { routing.tryIn(tab, .chromium) }))
    }
    if let postedID { app.toasts.dismiss(id: postedID) }
    app.toasts.post(toast)
    postedSerial = bar.serial
  }
}
