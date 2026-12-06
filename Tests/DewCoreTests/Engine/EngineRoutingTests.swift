import XCTest
@testable import DewCore

/// Which engine a navigation runs in (`EngineRouter`) and the sign-in / payment lock
/// (`EngineSwitchLock`).
final class EngineRoutingTests: XCTestCase {
  private let netflix = URL(string: "https://www.netflix.com/watch/1")!

  private func decide(_ url: URL? = nil, method: String = "GET", hasBody: Bool = false, mainFrame: Bool = true,
                      current: PageEngine = .chromium, popup: Bool = false, locked: Bool = false, saved: PageEngine? = nil,
                      failed: Bool = false, listed: Bool = true, byDefault: PageEngine = .chromium, agent: Bool = false) -> EngineRouter.Decision {
    EngineRouter.decide(.init(url: url ?? netflix, isMainFrame: mainFrame, method: method, hasBody: hasBody, current: current,
                              isPopup: popup, lockHeld: locked, savedChoice: saved, savedWebKitFailure: failed, listMatched: listed,
                              defaultEngine: byDefault, agentPage: agent))
  }

  /// The order, step by step: each row is the first step that decides.
  func testTheOrder() {
    let rows: [(EngineRouter.Decision, PageEngine, EngineRouter.Reason, String)] = [
      (decide(URL(string: "otherapp://x")!), .chromium, .notWeb, "only http(s) routes"),
      (decide(URL(string: "file:///tmp/x.html")!), .chromium, .notWeb, "a file"),
      (decide(mainFrame: false), .chromium, .notReplayable, "a frame"),
      (decide(method: "POST", hasBody: true), .chromium, .notReplayable, "a form post"),
      (decide(method: "POST"), .chromium, .notReplayable, "a POST without a body"),
      (decide(method: "HEAD"), .chromium, .notReplayable, "HEAD stays"),
      (decide(method: "PUT", hasBody: true), .chromium, .notReplayable, "PUT with a body stays"),
      (decide(method: "OPTIONS"), .chromium, .notReplayable, "OPTIONS stays"),
      (decide(hasBody: true), .chromium, .notReplayable, "a 307/308 continuation keeping its body"),
      (decide(popup: true, saved: .webkit), .chromium, .popup, "a popup keeps its opener's engine, over a saved choice"),
      (decide(current: .webkit, popup: true), .webkit, .popup, "a WebKit page's popup stays WebKit off the list too"),
      (decide(locked: true, saved: .webkit), .chromium, .locked, "the lock wins over a saved choice"),
      (decide(locked: true), .chromium, .locked, "the lock wins over the list"),
      (decide(URL(string: "https://chromewebstore.google.com/detail/dashlane/fdjamakpfbbddfjaooikfcpapjohcfmg")!, current: .webkit,
              saved: .webkit, listed: false, byDefault: .webkit), .chromium, .extensionStore,
       "the Chrome Web Store is Chromium's, over a saved WebKit and WebKit for everything"),
      (decide(URL(string: "https://chrome.google.com/webstore/detail/x")!, current: .webkit, listed: false), .chromium, .extensionStore,
       "the old store's address too"),
      (decide(URL(string: "https://chrome.google.com/webstorefront")!, current: .webkit, listed: false), .webkit, .current,
       "another chrome.google.com page isn't the store"),
      (decide(locked: true, listed: false, byDefault: .webkit), .chromium, .locked, "the lock wins over WebKit for everything"),
      (decide(popup: true, listed: false, byDefault: .webkit), .chromium, .popup, "a popup keeps its opener's engine over it too"),
      (decide(current: .webkit, saved: .webkit, byDefault: .webkit, agent: true), .chromium, .agentPage,
       "an agent's page is Chromium's, over a saved WebKit, the list and WebKit for everything"),
      (decide(saved: .chromium), .chromium, .savedChoice, "a saved Chromium wins over the list"),
      (decide(saved: .chromium, failed: false, listed: false), .chromium, .savedChoice, "off the list too"),
      (decide(saved: .webkit, failed: true), .webkit, .savedChoice, "a saved WebKit wins over the saved failure"),
      (decide(saved: .webkit, listed: false), .webkit, .savedChoice, "a saved WebKit works off the list"),
      (decide(failed: true), .chromium, .savedWebKitFailure, "the saved failure sends a listed site to Chromium"),
      (decide(current: .webkit, failed: true), .chromium, .savedWebKitFailure, "also from a WebKit page"),
      (decide(), .webkit, .list, "the list"),
      (decide(method: "get"), .webkit, .list, "the method in any case"),
      (decide(listed: false), .chromium, .current, "else the current engine"),
      (decide(current: .webkit, listed: false), .webkit, .current, "a WebKit page stays WebKit off the list"),
      (decide(saved: .chromium, listed: false, byDefault: .webkit), .chromium, .savedChoice, "a site's Chromium wins over WebKit for everything"),
      (decide(failed: true, byDefault: .webkit), .chromium, .savedWebKitFailure, "so does a listed site's saved failure"),
      (decide(byDefault: .webkit), .webkit, .list, "a listed site is the list's, failures and all"),
      (decide(listed: false, byDefault: .webkit), .webkit, .defaultEngine, "WebKit for everything: a Chromium page goes to WebKit"),
      (decide(current: .webkit, listed: false, byDefault: .webkit), .webkit, .defaultEngine, "and a WebKit page stays"),
      (decide(URL(string: "dew://settings")!, byDefault: .webkit), .chromium, .notWeb, "Dew's own pages never route"),
      (decide(method: "POST", hasBody: true, listed: false, byDefault: .webkit), .chromium, .notReplayable, "nor a form post"),
    ]
    for (decision, engine, reason, why) in rows {
      XCTAssertEqual(decision.engine, engine, why)
      XCTAssertEqual(decision.reason, reason, why)
    }
    XCTAssertTrue(decide().switches(from: .chromium))
    XCTAssertFalse(decide(listed: false).switches(from: .chromium))
  }

  /// Websites › Default settings › Engine reads what an earlier build stored (Preferences' switch) and the default row's
  /// engine, and stores back what an older build reads.
  func testTheDefaultEngineChoiceAndItsStores() {
    let rows: [(Bool, PageEngine?, DefaultEngineChoice)] = [
      (false, nil, .chromium), (true, nil, .chromiumWithProtectedVideoInWebKit), (true, .webkit, .webkit),
      (false, .webkit, .webkit), (true, .chromium, .chromiumWithProtectedVideoInWebKit),
    ]
    for (video, engine, choice) in rows {
      XCTAssertEqual(DefaultEngineChoice(protectedVideoInWebKit: video, defaultRowEngine: engine), choice, "\(video) \(String(describing: engine))")
    }
    for choice in DefaultEngineChoice.allCases {
      XCTAssertEqual(DefaultEngineChoice(protectedVideoInWebKit: choice.protectedVideoInWebKit, defaultRowEngine: choice.defaultRowEngine), choice)
    }
  }

  // MARK: The lock

  func testTheLockStartsAtSignInsPaymentsAndPosts() {
    let starts = [
      "https://accounts.google.com/o/oauth2/v2/auth?client_id=x&redirect_uri=y&response_type=code",
      "https://www.netflix.com/login",
      "https://www.netflix.com/signup/planform",
      "https://example.com/callback?code=abc&state=xyz",
      "https://accounts.spotify.com/en/login",           // an account host of the list
      "https://account.formula1.com/",
      "https://www.netflix.com/simpleSetup/payment",
      "https://checkout.stripe.com/c/pay/cs_x",
      "https://www.disneyplus.com/subscribe",
      "https://www.amazon.com/gp/css/order-history",     // an account host off the playback rules
      "https://www.amazon.com/gp/video/settings/payment", // a payment page under a playback rule
    ]
    for url in starts {
      var lock = EngineSwitchLock()
      XCTAssertTrue(lock.navigationStarts(to: URL(string: url)!, method: "GET", hasBody: false, isRedirect: false), url)
    }
    // A playback rule on an account host (Prime Video on www.amazon.com, ITVX on www.itv.com) isn't a sign-in.
    for url in ["https://www.netflix.com/watch/81", "https://open.spotify.com/track/x", "https://www.primevideo.com/detail/X",
                "https://www.amazon.com/gp/video/detail/B0X", "https://www.itv.com/watch/show/10a1"] {
      var lock = EngineSwitchLock()
      XCTAssertFalse(lock.navigationStarts(to: URL(string: url)!, method: "GET", hasBody: false, isRedirect: false), url)
    }
    var post = EngineSwitchLock()
    XCTAssertTrue(post.navigationStarts(to: netflix, method: "POST", hasBody: true, isRedirect: false), "a form post")
  }

  /// Redirects and the landing inherit the lock; it ends once the chain lands on an ordinary page that finished loading.
  func testTheLockLastsThroughTheChainAndEndsOnTheLanding() {
    var lock = EngineSwitchLock()
    lock.navigationStarts(to: URL(string: "https://www.netflix.com/login")!, method: "GET", hasBody: false, isRedirect: false)
    lock.navigationStarts(to: URL(string: "https://www.netflix.com/login")!, method: "POST", hasBody: true, isRedirect: false)
    // POST + 303 to the landing: still held while it loads.
    XCTAssertTrue(lock.navigationStarts(to: URL(string: "https://www.netflix.com/browse")!, method: "GET", hasBody: false, isRedirect: true))
    lock.loadFinished(at: URL(string: "https://www.netflix.com/login")!)
    XCTAssertTrue(lock.isHeld, "a sign-in page finishing keeps it")
    lock.loadFinished(at: URL(string: "https://www.netflix.com/browse")!)
    XCTAssertFalse(lock.isHeld, "the landing finished: the next navigation may switch")
    XCTAssertFalse(lock.navigationStarts(to: netflix, method: "GET", hasBody: false, isRedirect: false))
  }
}
