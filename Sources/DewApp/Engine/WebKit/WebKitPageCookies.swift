import DewCore
import WebKit

/// How Dew hears a WebKit page change cookies before macOS 27. There, a profile's store stops reporting changes
/// (`WKHTTPCookieStoreObserver`) for the rest of the run at the first read of its cookies, by Dew or by a page's script,
/// and an observer added again hears nothing (macOS 27 reports every change). WebKit tells no one of a response's
/// cookies either without a call for every request, which slows loading. So a page only says when it asked for something,
/// and of which hosts, and Dew looks whether their cookies changed (`WebKitCookieFollow.webKitPageSaid`):
/// - each frame has a listener for its requests' timings, in Dew's own world, which the page can't silence. Its first
///   word waits for its answer, the page's site, until the page's load is over (`loadWait` at most), or `gather` on a
///   loaded page; only then does it name the origins of that site it asked meanwhile, in one word. From then on it says
///   nothing of a request to another site, which can't set the page's cookies (an ad's frame goes quiet);
/// - a script's cookie: the Cookie Store API's `change` event, told the same way;
/// - a load of the page itself, with the addresses it was redirected through, other sites' too; and the site the page
///   left for another while a frame's first word waited.
///
/// Not heard: a request that never got a whole answer, one a worker makes, and the hosts between the first and the last
/// that a request was redirected through (a page's own load names them all); past `PageCookieWord.cap` origins in a word,
/// the rest; and a page run without Dew, whose scripts all stay out. The checks at the site's next load and every few
/// minutes bring those.
@MainActor
final class WebKitPageCookies: NSObject, WKScriptMessageHandlerWithReply {
  static let handler = "dewCookies"
  static let loadWait: Duration = .seconds(5), gather: Duration = .milliseconds(250)

  /// The store's own observer says nothing of a page's changes on this macOS.
  static var areNeeded: Bool {
    if #available(macOS 27, *) { false } else { true }
  }

  static let script = """
  (() => {
    const h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(handler);
    if (!h) return;
    const origin = u => { const end = u.indexOf('/', 8); return end < 0 ? u : u.slice(0, end); };
    let site = null, asked = new Set(), waiting = false, shown = 0;
    const ours = o => {
      try { const host = new URL(o).hostname; return host === site || host.endsWith('.' + site); } catch (e) { return false; }
    };
    const ask = o => {
      if (asked.has(o) || (site && !ours(o))) return;
      asked.add(o);
      say();
    };
    const say = async () => {
      if (waiting) return;
      waiting = true;
      const mine = shown;
      let answer = site;
      try { answer = await h.postMessage(null); } catch (e) {}
      if (mine !== shown) return;
      site = answer;
      waiting = false;
      const named = [...asked].filter(ours).slice(0, \(PageCookieWord.cap));
      asked = new Set();
      h.postMessage(named).catch(() => {});
    };
    new PerformanceObserver(list => {
      for (const entry of list.getEntries()) ask(origin(entry.name));
    }).observe({ type: 'resource' });
    // Back from the back-forward cache: an answer given as the page left may be lost, or the next page's. It says nothing
    // here, where Dew may not know yet that the page is back: its load has Dew look.
    addEventListener('pageshow', e => {
      if (!e.persisted) return;
      shown++;
      site = null;
      asked = new Set();
      waiting = false;
    });
    if (window.cookieStore) window.cookieStore.addEventListener('change', () => ask(location.origin));
  })();
  """

  weak var page: WebKitBrowserHandle?
  /// Where the page's loads went since the last word of one.
  private var loads: Set<URL> = []
  /// The document's frames' first words, unanswered until the load is over, and the page's address as each came.
  private var held: [Int: (mainFrame: Bool, address: URL?, reply: @MainActor @Sendable (Any?, String?) -> Void)] = [:]
  private var lastHeld = 0

  func wentTo(_ url: URL?) {
    if let url { loads.insert(url) }
  }

  /// The old document went: its frames say nothing more. Where the new one is another site's, no word of it covers the
  /// old one's, so what a waiting frame asked there is looked for with this load.
  func documentChanged() {
    for left in held.values.map(\.address) where Self.site(left) != Self.site(page?.committedURL) { wentTo(left) }
    answerAll()
  }

  /// The page's load is over, whichever way. The page's own frame, where it waits for this, now says what it asked, and
  /// the load goes with that word: one look for both.
  func loadEnded() {
    if !held.values.contains(where: \.mainFrame) { say() }
    answerAll()
  }

  /// Before that word came: the load is told now.
  func closed() {
    say(closing: true)
  }

  /// A load still on its way isn't told with the old document's words: its answers, and their cookies, aren't in yet.
  private func say(_ origins: [String] = [], closing: Bool = false) {
    guard let page else { return }
    let told = page.provisional && !closing ? [] : loads
    guard !(origins.isEmpty && told.isEmpty), let url = page.committedURL ?? told.first else { return }
    page.engine?.pageMayHaveChangedCookies(PageCookieWord(page: url, loads: Array(told), origins: origins), profile: page.profile)
    loads.subtract(told)
  }

  private static func site(_ url: URL?) -> String? { SiteMatching.host(of: url).map(SiteMatching.site(of:)) }
  /// With the site of the page that asked: by now another's document may be here.
  private func answer(_ id: Int) {
    guard let asked = held.removeValue(forKey: id) else { return }
    asked.reply(Self.site(asked.address), nil)
  }
  private func answerAll() { for id in held.keys.sorted() { answer(id) } }

  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                             replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
    if let named = message.body as? [Any] {
      say(named.prefix(PageCookieWord.cap).compactMap { $0 as? String })
      return replyHandler(nil, nil)
    }
    lastHeld += 1
    let id = lastHeld, wait = page?.webView.isLoading == true ? Self.loadWait : Self.gather
    held[id] = (message.frameInfo.isMainFrame, page?.committedURL, replyHandler)
    Task {
      try? await Task.sleep(for: wait)
      answer(id)
    }
  }
}
