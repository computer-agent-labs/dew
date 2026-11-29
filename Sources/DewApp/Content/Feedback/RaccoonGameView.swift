import AppKit
import DewCore
import SwiftUI
import WebKit

/// Find the Raccoon on its own page (`RaccoonGamePage`, opened from the "No internet!" card): the bundled page in macOS's
/// own `WKWebView`, never Dew's engine, made only when the person asks for the game and gone with its page.
/// - our own file, read from the app (`FindTheRaccoon.html`) and loaded as a string with no base address, so its origin
///   is shared with nothing;
/// - no network: an offline page's policy (`OfflinePagePolicy.contentSecurityPolicy`) first in its `<head>` and its rule
///   list (`OfflinePageRules`), which blocks every address; nothing loads without the rule list;
/// - a store of its own that's never written to disk; no navigation after Dew's own load, no windows, no panels;
/// - Lockdown Mode, as Dew Agent's views: the policy and the rule list alone let a peer connection's STUN packets out.
///   Without Web Audio there the game hides its sound switch;
/// - one message handler, for its best score and its sound switch (`RaccoonGame.message`), kept in `UserDefaults`; on a
///   private page it starts from nothing and keeps nothing (`RaccoonGame.keeps`).
struct RaccoonGameWebView: NSViewRepresentable {
  /// The game's page.
  let tabID: UUID
  let defaults: UserDefaults
  /// The page is private: no best score or sound switch read or kept.
  let isPrivate: Bool
  /// It took the keyboard (on load, or a click): the page's pane is the focused one.
  let tookKeyboard: () -> Void
  /// The page couldn't be read or loaded.
  let failed: () -> Void
  /// The names its tabs carry (the person's own pages, `RaccoonTabs`), nil for the made-up ones.
  var tabNames: [String]?
  /// Those tabs are rows in Dew's sidebar: the game draws none of its own (`RaccoonGame.bootstrapScript`).
  var rows = false
  /// Which of those tabs a raccoon has now (`RaccoonGame.Message.taken`); 0 when the view goes.
  var taken: (Int) -> Void = { _ in }
  /// Which of them a raccoon is out at the sidebar for now (`RaccoonGame.Message.raid`); 0 when the view goes.
  var raid: (Int) -> Void = { _ in }
  /// With `rows`: the page is in, with its sprites (nil: none to be had); and the view is gone, or failed.
  var began: (RaccoonSprites?) -> Void = { _ in }
  var ended: () -> Void = {}

  /// The game's web view now, for E2E (`evaluateJavaScript` on what's drawn).
  @MainActor static weak var live: LockedWebView?
  /// Each game page's game, for Dew's keyboard focus.
  @MainActor private static let games = NSMapTable<NSString, LockedWebView>.strongToWeakObjects()

  /// The game shown on page `tabID`, if any.
  @MainActor static func game(for tabID: UUID) -> LockedWebView? { games.object(forKey: tabID.uuidString as NSString) }

  /// The game whose web view is, or holds, `view`.
  @MainActor static func game(containing view: NSView) -> LockedWebView? {
    var current: NSView? = view
    while let v = current {
      if let web = v as? LockedWebView, web.gameTabID != nil { return web }
      current = v.superview
    }
    return nil
  }

  /// The bundled page with Dew's policy first in its `<head>`, or nil when the app doesn't carry it.
  static func document(bundle: Bundle = .main) -> String? {
    guard let url = bundle.url(forResource: RaccoonGame.resource, withExtension: "html"),
          let html = try? String(contentsOf: url, encoding: .utf8) else { return nil }
    let policy = #"<meta http-equiv="Content-Security-Policy" content="\#(OfflinePagePolicy.contentSecurityPolicy)">"#
    guard let head = html.range(of: "<head>", options: .caseInsensitive) else { return policy + html }
    var out = html
    out.insert(contentsOf: policy, at: head.upperBound)
    return out
  }

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> LockedWebView {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.preferences.javaScriptCanOpenWindowsAutomatically = false
    config.preferences.isFraudulentWebsiteWarningEnabled = false
    config.preferences.isElementFullscreenEnabled = false
    config.mediaTypesRequiringUserActionForPlayback = .all
    config.defaultWebpagePreferences.allowsContentJavaScript = true
    config.defaultWebpagePreferences.isLockdownModeEnabled = true
    let content = config.userContentController
    content.add(RaccoonMessageHandler(context.coordinator), name: RaccoonGame.handler)
    let keeps = RaccoonGame.keeps(isPrivate: isPrivate)
    let best = keeps ? defaults.integer(forKey: RaccoonGame.bestKey) : 0
    let sound = keeps ? defaults.bool(forKey: RaccoonGame.soundKey) : false
    content.addUserScript(WKUserScript(source: RaccoonGame.bootstrapScript(best: best, sound: sound, tabs: keeps ? tabNames : nil, rows: keeps && rows),
                                       injectionTime: .atDocumentStart, forMainFrameOnly: true))

    let web = LockedWebView(frame: .zero, configuration: config)
    web.takesKeys = true
    web.gameTabID = tabID
    web.tookKeyboard = { [weak coordinator = context.coordinator] in
      guard let coordinator, coordinator.attached else { return }
      coordinator.parent.tookKeyboard()
    }
    Self.games.setObject(web, forKey: tabID.uuidString as NSString)
    web.navigationDelegate = context.coordinator
    web.uiDelegate = context.coordinator
    web.allowsBackForwardNavigationGestures = false
    web.allowsMagnification = false
    web.allowsLinkPreview = false
    web.isInspectable = false
    web.setAccessibilityLabel("Find the Raccoon")
    // Hidden until its page is in (`didFinish`): a web view draws white before that.
    web.alphaValue = 0
    Self.live = web

    guard let html = Self.document() else {
      NSLog("Find the Raccoon: the app carries no FindTheRaccoon.html")
      DispatchQueue.main.async { failed() }
      return web
    }
    let fail = failed
    let coordinator = context.coordinator
    OfflinePageRules.withRuleList { [weak web, weak coordinator] list in
      guard let web, coordinator?.attached == true else { return }
      // No rule list, no page: it would load with nothing but its policy between it and the network.
      guard let list else { return fail() }
      web.configuration.userContentController.add(list)
      web.loadHTMLString(html, baseURL: nil)
    }
    return web
  }

  func updateNSView(_ web: LockedWebView, context: Context) { context.coordinator.parent = self }

  static func dismantleNSView(_ web: LockedWebView, coordinator: Coordinator) {
    // Gone from its page: no tab is a raccoon's any more, and a load, failure or focus callback still on its way does
    // nothing.
    coordinator.parent.raid(0)
    coordinator.parent.taken(0)
    coordinator.parent.ended()
    coordinator.attached = false
    web.tookKeyboard = nil
    web.navigationDelegate = nil
    web.uiDelegate = nil
    web.stopLoading()
    web.configuration.userContentController.removeAllScriptMessageHandlers()
    // The keyboard goes back to the window (Dew's own keys, then the page), not to a view that's gone.
    if let window = web.window, let responder = window.firstResponder as? NSView, responder === web || responder.isDescendant(of: web) {
      window.makeFirstResponder(nil)
    }
    if live === web { live = nil }
    if let tabID = web.gameTabID, games.object(forKey: tabID.uuidString as NSString) === web {
      games.removeObject(forKey: tabID.uuidString as NSString)
    }
  }

  final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    var parent: RaccoonGameWebView
    /// Still in the card (`dismantleNSView` clears it).
    var attached = true
    /// Dew's own first load has been let through; nothing after it navigates the view.
    private var loaded = false

    init(_ parent: RaccoonGameWebView) { self.parent = parent }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
      if !loaded, action.targetFrame?.isMainFrame == true, action.request.url?.absoluteString == "about:blank" {
        loaded = true
        return decisionHandler(.allow)
      }
      decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? { nil }

    /// The game listens for keys (Space starts it): it takes the keyboard once its page is in, as the person's click on
    /// Play asked for it. Before that the view isn't in its window yet. Otherwise Space would go on to Dew, which opens
    /// the command bar.
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
      guard attached else { return }
      webView.alphaValue = 1
      // Not from a field the person is typing in by now (the address bar, opened while the page came in): the bar's
      // closing gives the game the keyboard (`AppState.modalPresentationDidChange`).
      if !(webView.window?.firstResponder is NSText) { webView.window?.makeFirstResponder(webView) }
      // The sidebar's rows are the tabs: Dew draws the raccoons out there itself, with the page's own sprites.
      guard parent.rows else { return }
      webView.evaluateJavaScript(RaccoonSprites.script) { [weak self] value, _ in
        MainActor.assumeIsolated {
          guard let self, self.attached else { return }
          self.parent.began(RaccoonSprites(json: value))
        }
      }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { fail() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { fail() }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { fail() }
    private func fail() { if attached { parent.raid(0); parent.taken(0); parent.ended(); parent.failed() } }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor () -> Void) { completionHandler() }
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor (Bool) -> Void) { completionHandler(false) }
    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (String?) -> Void) {
      completionHandler(nil)
    }
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor ([URL]?) -> Void) { completionHandler(nil) }
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType, decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
      decisionHandler(.deny)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
      guard message.name == RaccoonGame.handler, message.frameInfo.isMainFrame, RaccoonGame.keeps(isPrivate: parent.isPrivate),
            let said = RaccoonGame.message(message.body) else { return }
      let defaults = parent.defaults
      switch said {
      case .best(let score):
        let stored = defaults.integer(forKey: RaccoonGame.bestKey)
        let kept = RaccoonGame.keptBest(stored: stored, reported: score)
        if kept != stored { defaults.set(kept, forKey: RaccoonGame.bestKey) }
      case .sound(let on):
        defaults.set(on, forKey: RaccoonGame.soundKey)
      case .taken(let mask):
        if attached { parent.taken(mask) }
      case .raid(let mask):
        if attached { parent.raid(mask) }
      }
    }
  }
}

/// Find the Raccoon's own page (`DewPage.findTheRaccoon`, `PaneContent.page`). In Main the game fills the whole page
/// area under the top bar (the bar stays Dew's: address, back, the page's menu). The page draws its 16:9 board on its own
/// night sky, so a pane of any shape is one piece. In the split screen's side pane it never plays: the pane is too
/// narrow, so it shows the offer, and the button brings the page to Main.
struct RaccoonGamePage: View {
  let tab: BrowserTab
  /// What makes a game its own (`PaneContent`).
  struct Identity: Hashable {
    let tab: UUID
    let isPrivate: Bool
  }

  @Environment(AppState.self) private var app
  /// The pages whose names this page's game uses for its tabs: dealt once, so the game's tabs and Dew's rows agree.
  @State private var tabs = RaccoonTabs()
  /// That deal, once it could be made (`RaccoonTabs.settle`): no game before it, only the night sky.
  @State private var dealt: RaccoonTabs.Deal?

  /// The page whose "No internet!" card opened the game has loaded again (the internet is back).
  private var offeringPageLoaded: Bool {
    guard let id = tab.liveState.raccoonOfferedBy, let page = app.library.tab(withID: id) else { return false }
    return page.liveState.loadPhase == .loaded(nil)
  }

  var body: some View {
    Group {
      if tab.displayInSideView {
        offer
      } else {
        // One container whatever is in it, so the theme and the task are the page's, not the game view's.
        ZStack {
          if let dealt {
            let pages = dealt.pages.map { $0.id }
            RaccoonGameWebView(tabID: tab.id, defaults: app.defaults, isPrivate: app.runtime.isPrivate(tab),
                               tookKeyboard: { app.gameTookKeyboard(tab) }, failed: {},
                               tabNames: dealt.pages.isEmpty ? nil : dealt.pages.map { $0.name }, rows: dealt.rows,
                               taken: { mask in tabs.taken = mask; app.raccoons(raid: tabs.raid, taken: mask, of: pages) },
                               raid: { mask in tabs.raid = mask; app.raccoons(raid: mask, taken: tabs.taken, of: pages) },
                               began: { app.raccoonGameBegan(tab, pages: pages, sprites: $0) },
                               ended: { app.raccoonLayer?.end() })
          }
          // Until the tabs are dealt: the night sky (`PaneContent`'s, behind).
        }
          // The game starts once its tabs are dealt: at once as a rule, a moment later when the sidebar's rows are not
          // laid out yet (back from another workspace, at launch). Only ever set, never cleared (a task that was
          // cancelled returns nothing).
          .task {
            guard dealt == nil, let deal = await tabs.settle(for: tab, app: app) else { return }
            dealt = deal
          }
          // The window is in the Dark theme while the game is on screen.
          .onAppear { app.setRaccoonNight(true) }
          .onDisappear { app.setRaccoonNight(false) }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .accessibilityIdentifier("content.raccoonGame")
          .e2eFrame("content.raccoonGame")
      }
    }
    // The internet is back and the page that offered the game loaded: that page is shown again and the game closes, with
    // every row back (its view going clears them).
    .onChange(of: offeringPageLoaded) { _, loaded in if loaded { app.raccoonGameIsOver(tab) } }
    // That page loaded while the game was not shown, and the person came back to the game: it is theirs to close now.
    .onAppear { if offeringPageLoaded { tab.liveState.raccoonOfferedBy = nil } }
  }

  /// The side pane's offer: the raccoon, the name, one line and the button.
  private var offer: some View {
    VStack(spacing: 10) {
      ContentIconPrime(icon: .icon("🦝"), font: .system(size: 30).bold(), size: 34)
      VStack(spacing: 4) {
        Text("Find the Raccoon")
          .font(.system(size: 18, weight: .bold))
          .multilineTextAlignment(.center)
        Text("Needs more room. It plays in Main.")
          .foregroundStyle(.secondary)
          .font(.callout)
          .multilineTextAlignment(.center)
          .lineLimit(3)
      }
      RaccoonPlayButton(prominent: true, title: "Play in Main")
    }
    .padding(10)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .environment(\.colorScheme, .dark)
    .accessibilityIdentifier("content.raccoonGame.offer")
    .e2eFrame("content.raccoonGame.offer")
  }
}

/// The person's own pages a game's tabs are named after (an experiment, 2026-11-20: the raccoons steal Dew's tabs,
/// not made-up ones). Up to five of the game's workspace's Main pages, in the sidebar's order: a page with a title of its
/// own (or the person's own name for it), never its address or its search; no private page, none of Dew's own pages (so
/// not the game's). A private game gets none. Only the names go into the game's page; which page each one is stays here.
@MainActor
final class RaccoonTabs {
  typealias Deal = (pages: [(id: UUID, name: String)], rows: Bool)
  private var dealt: Deal?
  /// The rows found on screen at the last look and where, and how many looks in a row found just that: the tabs are
  /// dealt from a sidebar at rest (`RaccoonGame.dealWaits`).
  private var lastLook: [UUID: NSRect] = [:]
  private var steadyLooks = 0
  /// What the game last said of them (`RaccoonGame.Message`).
  var raid = 0, taken = 0

  /// The pages, and whether they are in play as rows: when some of their rows are on screen in the sidebar now, only
  /// those, and the game draws no tabs of its own (its thieves go to the sidebar for them). With a hidden sidebar, the
  /// first five, shown in the game's own strip; with a shown one and no row of theirs in sight, none (made-up tabs).
  /// Nil: not yet, the sidebar's rows can't be read or are not at rest (`RaccoonGame.dealWaits`; `waited`: the seconds
  /// it has waited).
  func deal(for game: BrowserTab, app: AppState, waited: TimeInterval) -> Deal? {
    if let dealt { return dealt }
    var eligible: [(id: UUID, name: String)] = []
    if !app.runtime.isPrivate(game), let workspace = game.workspace {
      for page in workspace.primaryTabs {
        guard !page.isNativePage, !app.runtime.isPrivate(page), !page.isPrivatePage, SearchTerms.extract(from: page.url) == nil,
              let title = [page.overriddenTitle, page.title].compactMap({ $0 }).first(where: { !$0.isEmpty }),
              let name = RaccoonGame.tabNames([title]).first else { continue }
        eligible.append((page.id, name))
      }
    }
    var onScreen: [(id: UUID, name: String)] = []
    // (Not the rows of a sidebar that is on its way out: hidden is hidden.)
    var look: [UUID: NSRect] = [:]
    if let window = app.window, app.layout.sidebarVisible {
      for page in eligible {
        guard let frame = RaccoonRows.onScreen(page.id, in: window) else { continue }
        onScreen.append(page)
        look[page.id] = frame
      }
    }
    steadyLooks = look == lastLook ? steadyLooks + 1 : 1
    lastLook = look
    if RaccoonGame.dealWaits(eligible: eligible.count, onScreen: onScreen.count, steadyLooks: steadyLooks,
                             sidebarShown: app.layout.sidebarVisible, waited: waited) {
      return nil
    }
    // Rows only from a sidebar at rest. A shown sidebar with none of the pages' rows in sight, or one that never came
    // to rest: made-up tabs in the game's own strip, so no page that is out of sight is ever marked as taken. A hidden
    // sidebar: the first five pages by name, in the strip.
    let atRest = steadyLooks >= RaccoonGame.dealSteadyLooks
    let result: Deal
    if !onScreen.isEmpty, atRest {
      result = (pages: Array(onScreen.prefix(RaccoonGame.tabCount)), rows: true)
    } else if app.layout.sidebarVisible {
      result = (pages: [], rows: false)
    } else {
      result = (pages: Array(eligible.prefix(RaccoonGame.tabCount)), rows: false)
    }
    dealt = result
    return result
  }

  /// The deal, as soon as it can be made: looked at again every 50 ms while it waits. Nil: the view went meanwhile.
  func settle(for game: BrowserTab, app: AppState) async -> Deal? {
    let began = CACurrentMediaTime()
    while !Task.isCancelled {
      if let deal = deal(for: game, app: app, waited: CACurrentMediaTime() - began) { return deal }
      try? await Task.sleep(for: .milliseconds(50))
    }
    return nil
  }
}

/// The trash a raccoon leaves in the row of a page whose tab it took (`TabRowView`): a few bits, the same ones each time
/// for a page.
enum RaccoonTrash {
  private static let all = ["🍌", "🥫", "🐟", "🍕", "🧦", "🥡", "🍎", "🦴"]

  /// Four bits: the first stands where the page's icon was, the rest where its name was.
  static func bits(for id: UUID) -> [String] {
    let bytes = withUnsafeBytes(of: id.uuid) { Array($0) }
    return (0..<4).map { all[Int(bytes[$0 * 3]) % all.count] }
  }
}

/// "🦝 Play Find the Raccoon": on the "No internet!" card and on the game page's offer in the side pane. Either way the
/// game opens in Main (`AppState.playFindTheRaccoon`).
struct RaccoonPlayButton: View {
  /// The only button there (the side pane's offer): filled. Under the card's own button: quiet.
  var prominent = false
  /// The side pane's offer has the raccoon and the game's name right above it, so its button says where it plays.
  var title = "🦝 Play Find the Raccoon"
  /// As wide as what it's stacked with (the card's buttons, `ErrorPageView`), not its title.
  var fillSpace = false
  /// The page whose "No internet!" card the button is on: the game closes when it loads again.
  var offeredBy: BrowserTab?

  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    ContentNavigationButton(title: title, style: prominent ? .mainAlt : .cancelOn(palette.background),
                            fillSpace: fillSpace) { app.playFindTheRaccoon(offeredBy: offeredBy) }
      .accessibilityIdentifier(RaccoonGame.playButtonID)
      .e2eFrame(RaccoonGame.playButtonID)
  }
}

extension RaccoonGame {
  /// The game's night sky (`#0b0e22`, the page's background): behind the game while it loads, around its board, and the
  /// top bar's band over its page.
  static let nightRGBA = RGBA(r: 11 / 255, g: 14 / 255, b: 34 / 255)
  static let night = Color(red: 11 / 255, green: 14 / 255, blue: 34 / 255)
  /// The play button's identifier (the card's and the side offer's: one of them is on screen for a pane).
  static let playButtonID = "content.errorPage.raccoonGame.play"
}

/// The handler without the content controller holding the coordinator (it would never be freed).
private final class RaccoonMessageHandler: NSObject, WKScriptMessageHandler {
  weak var target: WKScriptMessageHandler?
  init(_ target: WKScriptMessageHandler) { self.target = target }
  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
    target?.userContentController(controller, didReceive: message)
  }
}
